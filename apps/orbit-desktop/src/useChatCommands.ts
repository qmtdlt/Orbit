import { computed, onBeforeUnmount, reactive, ref, watch } from 'vue'
import { confirmAction } from './confirm'
import { agent, notify, type Tab } from './workspace'
import type { useSession } from './session'
import { availableCommands, commandIssue, parseCommand, type GoalAction } from './slashCommands'

export interface SideConversation {
  messages: { role: 'user' | 'assistant'; text: string }[]
  running: boolean
  requestId?: string
  error?: string
}
export type SideAction = 'ask' | 'read' | 'cancel' | 'clear'

export function useChatCommands(tab: Tab, chat: ReturnType<typeof useSession>, visible: () => boolean) {
  const { draft, files, writer, live, commandRequest, clearCommand } = chat
  const agentName = agent(tab.project)
  const enabled = computed(() => tab.host.info.slashCommands === '1')
  const names = computed(() => {
    if (!enabled.value || ['occupied', 'readOnly'].includes(writer.value.state)) return []
    return availableCommands(agentName, writer.value.lease ? (live.value?.commands ?? []) : undefined)
  })
  const command = computed(() => parseCommand(draft.value))
  const pendingGoal = ref(false)
  const side = reactive({
    open: false,
    draft: '',
    busy: false,
    problem: '',
    conversation: undefined as SideConversation | undefined,
  })
  let disposed = false
  let serial = 0
  let timer = 0
  let retry: { requestId: string; text: string } | undefined
  onBeforeUnmount(() => {
    disposed = true
    serial++
    clearTimeout(timer)
  })
  watch(
    () => writer.value.lease,
    (_, previous) => {
      if (!previous) return
      // Forks belong to a writer, never reuse a stale ID after reconnecting.
      serial++
      clearTimeout(timer)
      retry = undefined
      side.open = false
      side.busy = false
      side.conversation = undefined
      side.problem = ''
    },
    { flush: 'sync' },
  )

  async function goalAction(action: GoalAction, original?: string) {
    if (pendingGoal.value) return
    const lease = writer.value.lease
    const objective = live.value?.goal?.objective
    pendingGoal.value = true
    try {
      if (
        action === 'clear' &&
        !(await confirmAction('清除当前目标？', '保留聊天记录，助手将不再自动追求这个目标。', '清除'))
      )
        return
      if (disposed || lease !== writer.value.lease || !visible()) return
      if (objective && live.value?.goal?.objective !== objective) return notify('目标已变化，请重新核对')
      if (!(await commandRequest<boolean>('goal', { action }))) throw Error('电脑未确认目标操作')
      if (original !== undefined) clearCommand(original)
    } catch (e) {
      if (!disposed && visible()) notify(e)
    } finally {
      pendingGoal.value = false
    }
  }

  // Read requests may finish after a cancel or a new question. Only the most
  // recent request can replace the panel or schedule another poll.
  async function sideAction(action: SideAction, original?: string) {
    if (side.busy || disposed) return
    const previous = side.conversation
    if (action === 'ask' && previous?.running) return notify('请等旁问回答完毕，或先停止旁问')
    let requestId: string | undefined
    let text: string | undefined
    if (action === 'ask') {
      text = original !== undefined ? parseCommand(original)?.text : side.draft.trim()
      if (!text) return
      if (new TextEncoder().encode(text).length > 32768) return notify('旁问不能超过 32 KB')
      requestId = retry && retry.text === text ? retry.requestId : crypto.randomUUID()
      retry = { requestId, text }
    } else if (action !== 'read') {
      requestId = previous?.requestId
      if (!requestId) return
    }
    const id = ++serial
    clearTimeout(timer)
    side.busy = action !== 'read' || !writer.value.lease
    try {
      const response = await commandRequest<SideConversation>('side', { action, requestId, text })
      if (id !== serial) return
      side.conversation = response
      side.problem = ''
      if (action === 'ask' || action === 'clear') retry = undefined
      if (original !== undefined) clearCommand(original)
      else if (action === 'ask' && side.draft.trim() === text) side.draft = ''
    } catch (e) {
      if (id === serial) side.problem = String(e)
    } finally {
      if (id === serial) {
        side.busy = false
        if (side.conversation?.running && visible() && !side.problem)
          timer = window.setTimeout(() => void sideAction('read'), 850)
      }
    }
  }
  watch(visible, (shown) => {
    if (!shown) clearTimeout(timer)
    else if (side.conversation?.running || side.open) void sideAction('read')
  })
  function openSide(original?: string) {
    side.open = true
    void sideAction(original && parseCommand(original)?.text ? 'ask' : 'read', original)
  }

  function submit(alternate: boolean) {
    if (draft.value.trim() === '/') return
    const parsed = command.value
    if (!parsed) return chat.send(alternate)
    const { name, text, control } = parsed
    if (!enabled.value) {
      if (name === 'btw' || control) return notify('请先更新电脑上的 Orbit Core，再使用此命令')
      if (name === 'goal' && !text) return notify('请在 /goal 后填写你想实现的目标')
      return chat.send(alternate)
    }
    if (!names.value.includes(name)) return notify('当前会话暂不支持 /' + name)
    const issue = commandIssue(parsed, agentName, !!files.value.length)
    if (issue) return notify(issue)
    if (name === 'btw') return openSide(draft.value)
    if (control) return void goalAction(control, draft.value)
    if (name === 'goal' && !text) {
      if (live.value?.goal) notify(live.value.goal.objective)
      else notify('请在 /goal 后填写你想实现的目标')
      return
    }
    chat.send(alternate)
  }
  return { names, command, pendingGoal, goalAction, side, sideAction, openSide, submit }
}
