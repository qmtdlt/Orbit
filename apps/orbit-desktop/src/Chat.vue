<script setup lang="ts">
import { computed, ref, watch, nextTick, onMounted, onBeforeUnmount } from 'vue'
import {
  IconArrowDown,
  IconClipboard,
  IconFile,
  IconPhoto,
  IconTypography,
  IconX,
  IconMicrophone,
  IconArrowUp,
  IconPlayerStopFilled,
  IconFileDiff,
  IconFileCode,
} from '@tabler/icons-vue'
import { agent, api, artifacts, folder, newChat, notify, panel, type Tab } from './workspace'
import { invoke } from '@tauri-apps/api/core'
import { base64, requiresIdle } from './drafts'
import { preferences, reading, silence } from './preferences'
import { localDictation } from './dictation'
import ChatPicker from './ChatPicker.vue'
import ChatCommandMenu from './ChatCommandMenu.vue'
import ChatCommandStatus from './ChatCommandStatus.vue'
import ChatSide from './ChatSide.vue'
import { useChatCommands } from './useChatCommands'
import ClipboardPanel from './ClipboardPanel.vue'
import {
  remoteItem,
  clipPreview,
  previewError,
  sourceName,
  clipProblem,
  clipBusy,
  progress as clipProgress,
  sizeText,
  itemTitle,
  claimClipSuggestion,
  previewLatest,
  receiveClip,
  attachmentProblem,
  saveLatest,
  cancelClip,
} from './clipboard'
import ChatProgress from './ChatProgress.vue'
import CodexMotion, { type MotionID } from './CodexMotion.vue'
import ChatQueue from './ChatQueue.vue'
import Modal from './Modal.vue'
import Preferences from './Preferences.vue'
import DraftAttachment from './DraftAttachment.vue'
import ModelPicker from './ModelPicker.vue'
import ApprovalPicker from './ApprovalPicker.vue'
import { useSession, type QueueEntry, type SessionOption } from './session'
import MessageBody from './MessageBody.vue'
import mark from './assets/orbit.png'

const props = defineProps<{ tab: Tab; visible: boolean }>()
const emit = defineEmits<{ showProject: [] }>()
const tab = props.tab
const { host, project } = tab
const name = agent(project)
const chat = useSession(tab, () => props.visible)
const commands = useChatCommands(tab, chat, () => props.visible)
const { names, command, side, goalAction, pendingGoal, openSide, sideAction } = commands
const {
  path,
  preparing,
  externalBusy,
  prepareTools,
  editingId,
  delivery,
  suggestion,
  queueOnly,
  selectSetting,
  editQueue,
  nextSettings,
  loaded,
  cached,
  configuring,
  writer,
  live,
  running,
  messages,
  visibleQueue,
  approvals,
  draft,
  files,
  attach,
  action,
  hasDraft,
  sending,
  stopTurn,
  stoppingTurn,
  working,
  canSend,
  canSubmit,
  draftLocked,
  retrySend,
  editFailed,
  error,
  streamError,
  refresh,
} = chat
const history = ref<HTMLElement>(),
  input = ref<HTMLTextAreaElement>(),
  attachments = ref<HTMLDivElement>(),
  picker = ref<HTMLInputElement>()
const follow = ref(true)
// The final snapshot may also bring the first tools, or set the turn key.
// Keep the transition across that render, but never animate an initial idle snapshot.
const freshResult = ref(false)
watch([live, running], ([current], [previous, wasRunning]) => {
  if (!previous || current?.phase !== 'idle') freshResult.value = false
  else if (previous.phase !== 'idle' || previous.turnId !== current.turnId) freshResult.value = wasRunning
})
const planCompleted = computed(
  () => live.value?.plan?.filter((step) => step.status === 'completed').length ?? 0,
)
const planMotion = computed<MotionID>(() => {
  const count = planCompleted.value
  if (!count) return 'plan'
  if (count === live.value?.plan?.length) return 'planDone'
  return count === 1 ? 'planFirst' : 'planNext'
})
const planning = computed(
  () =>
    live.value?.planMode ||
    (name === 'Antigravity' &&
      live.value?.options?.some((o) => o.configId === 'mode' && o.currentValue === 'plan')),
)
onMounted(() => {
  if (tab.creation && props.visible) input.value?.focus({ preventScroll: true })
})
function retryCreation() {
  newChat(tab)
  input.value?.focus({ preventScroll: true })
}
let offset = 0
function remember() {
  const el = history.value
  if (!el?.clientHeight) return
  offset = el.scrollTop
  follow.value = el.scrollHeight - el.clientHeight - offset < 70
}
function bottom() {
  if (history.value && props.visible && follow.value) history.value.scrollTop = history.value.scrollHeight
}
watch(messages, bottom, { flush: 'post' })
watch(() => visibleQueue.value.length, bottom, { flush: 'post' })
watch(
  () => files.value.length,
  (count, previous) => {
    const strip = attachments.value
    if (strip && count > previous) strip.scrollLeft = strip.scrollWidth
    bottom()
  },
  { flush: 'post' },
)
watch(
  () => props.visible,
  (shown) => {
    if (shown && history.value) {
      history.value.scrollTop = offset
      bottom()
    }
    if (!shown) cancelRecording()
    else if (input.value) {
      if (!tab.session.id) input.value.focus({ preventScroll: true })
      input.value.style.height = '46px'
      input.value.style.height = Math.min(156, input.value.scrollHeight) + 'px'
    }
  },
  { flush: 'post' },
)
const showPrompts = ref(false)
function insert(text: string) {
  showPrompts.value = false
  if (draftLocked.value) return
  const el = input.value
  const start = el?.selectionStart ?? draft.value.length,
    end = el?.selectionEnd ?? start
  const before = draft.value.slice(0, start)
  const part = (before && !/\s$/.test(before) ? ' ' : '') + text + ' '
  draft.value = before + part + draft.value.slice(end)
  void nextTick(() => {
    el?.focus()
    el?.setSelectionRange(start + part.length, start + part.length)
  })
}
const clipPanel = ref(false)
const focused = ref(false)
const commandMenu = ref<InstanceType<typeof ChatCommandMenu>>()
const statusId = ref<string>()
watch([() => props.visible, () => writer.value.lease], () => {
  statusId.value = undefined
})
const commandDismissed = ref(false)
const query = computed(() => draft.value.trimStart().slice(1).toLowerCase())
const matching = computed(() => {
  if (
    !props.visible ||
    !focused.value ||
    commandDismissed.value ||
    draftLocked.value ||
    !/^\s*\/[a-z]*$/i.test(draft.value)
  )
    return []
  return names.value.filter((name) => name.startsWith(query.value))
})
const sideHint = computed(() => {
  if (side.open || (!side.conversation && !side.problem && !side.busy)) return ''
  if (side.problem) return '旁问同步失败'
  return side.conversation?.running ? '旁问正在回答…' : '查看旁问'
})
function collapseSide() {
  side.open = false
  input.value?.focus({ preventScroll: true })
}
const revealed = ref('')
const inserting = ref('')
let clipTimer: number | undefined
const cursor = ref({ start: 0, end: 0 })
function rememberCursor() {
  const el = input.value
  if (el) cursor.value = { start: el.selectionStart, end: el.selectionEnd }
}
const clipInlinePreview = computed(() => clipPreview.value.replace(/\s+/g, ' ').trim())
const clipShown = computed(
  () =>
    props.visible &&
    remoteItem.value &&
    (inserting.value === remoteItem.value.id || revealed.value === remoteItem.value.id),
)
const clipLimit = computed(() => {
  const item = remoteItem.value
  if (!item) return ''
  const { start, end } = cursor.value
  return (
    clipProblem.value ||
    attachmentProblem(item, host, files.value, draft.value.slice(0, start) + draft.value.slice(end))
  )
})
function revealClip() {
  const item = remoteItem.value
  if (
    !props.visible ||
    !item ||
    clipPanel.value ||
    clipBusy.value ||
    draftLocked.value ||
    clipLimit.value ||
    document.hidden ||
    !document.hasFocus()
  )
    return
  if (revealed.value !== item.id) {
    const remaining = claimClipSuggestion(item)
    if (!remaining) return
    revealed.value = item.id
    clipTimer = window.setTimeout(hideClip, remaining)
  }
  void previewLatest()
}
function focusClip() {
  focused.value = true
  rememberCursor()
  revealClip()
}
function hideClip() {
  window.clearTimeout(clipTimer)
  revealed.value = ''
}
function leaveClip(event: FocusEvent) {
  if (event.target === input.value) focused.value = false
  const next = event.relatedTarget
  if (next === input.value || (next instanceof Element && next.closest('.shared-paste-wrap'))) return
  hideClip()
}
function escapeClip(event: KeyboardEvent) {
  if (!clipShown.value || event.isComposing || clipBusy.value) return
  event.preventDefault()
  hideClip()
}
watch([() => remoteItem.value?.id, () => remoteItem.value?.session, draftLocked, clipBusy], () => {
  if (revealed.value !== remoteItem.value?.id) hideClip()
  if (focused.value) revealClip()
})
watch(() => props.visible, (visible) => {
  if (!visible) hideClip()
})
function openClipboard() {
  rememberCursor()
  clipPanel.value = true
}
let disposed = false
async function insertClip() {
  const item = remoteItem.value
  const el = input.value
  if (!item || !el || draftLocked.value || clipBusy.value || !props.visible) return
  rememberCursor()
  if (clipLimit.value) return notify(clipLimit.value)
  const { start, end } = cursor.value
  const previous = draft.value,
    originalTab = tab.key
  clipPanel.value = false
  inserting.value = item.id
  hideClip()
  try {
    const data = await receiveClip<{ text?: string; mime?: string; data?: string }>(item, 'attach')
    if (
      disposed ||
      !props.visible ||
      tab.key !== originalTab ||
      draftLocked.value ||
      draft.value !== previous ||
      el.selectionStart !== start ||
      el.selectionEnd !== end
    ) {
      return notify('草稿或光标已变化，请重新确认粘贴')
    }
    if (clipLimit.value) return notify(clipLimit.value)
    if (item.kind === 'text' && data.text !== undefined) {
      const value = data.text
      draft.value = previous.slice(0, start) + value + previous.slice(end)
      await nextTick()
      el.setSelectionRange(start + value.length, start + value.length)
      rememberCursor()
    } else if (data.data !== undefined && data.mime) {
      const decoded = atob(data.data)
      const bytes = new Uint8Array(decoded.length)
      for (let i = 0; i < bytes.length; i++) bytes[i] = decoded.charCodeAt(i)
      attach([new File([bytes], item.name || '附件', { type: data.mime })])
    } else throw Error('无法读取共享内容')
    el.focus({ preventScroll: true })
  } catch (e) {
    notify(e)
  } finally {
    inserting.value = ''
  }
}
function onAppFocus() {
  if (document.activeElement === input.value) focusClip()
}
onMounted(() => {
  window.addEventListener('focus', onAppFocus)
  window.addEventListener('blur', hideClip)
})
onBeforeUnmount(() => {
  disposed = true
  hideClip()
  window.removeEventListener('focus', onAppFocus)
  window.removeEventListener('blur', hideClip)
})
function acceptSuggestion(e: KeyboardEvent) {
  if (e.isComposing || e.keyCode === 229 || e.ctrlKey || e.altKey || e.metaKey || e.shiftKey) return
  if (suggestion.value) {
    e.preventDefault()
    fillDraft(suggestion.value)
  }
}
function goal() {
  if (!/^\/goal(?:\s|$)/.test(draft.value.trimStart())) fillDraft('/goal ' + draft.value)
  else input.value?.focus()
}
function togglePlan() {
  if (live.value?.planMode == null || running.value || working.value || writer.value.state !== 'ready') return
  void action('config', { configId: 'collaboration_mode', value: live.value.planMode ? 'default' : 'plan' })
}
function latest() {
  follow.value = true
  bottom()
}
function fillDraft(text: string) {
  if (draftLocked.value) return
  draft.value = text
  input.value?.focus()
}
watch(draft, async () => {
  commandDismissed.value = false
  await nextTick()
  if (input.value) {
    input.value.style.height = '46px'
    input.value.style.height = Math.min(156, input.value.scrollHeight) + 'px'
  }
})
const status = computed(
  () =>
    ({
      loading: tab.creation ? '' : '同步中…',
      readOnly: '只读',
      occupied: '其他设备正在使用，暂时无法发送',
      available: externalBusy.value ? '电脑上的其他应用正在使用，请稍后重试' : '',
      opening: '正在连接…',
      busy: '处理中',
      ready: '',
    })[writer.value.state] || '',
)
// Keep the picker in place while a config change refreshes the live snapshot.
const engineOptions = computed<SessionOption[]>((previous) => {
  if (!writer.value.lease) return []
  if (!live.value) return previous ?? []
  return live.value.options?.filter((o) => o.options?.length) ?? []
})
const approvalMode = computed(() => engineOptions.value.find((o) => o.configId === 'mode'))
const settingsLocked = computed(
  () =>
    !live.value ||
    !['ready', 'busy'].includes(writer.value.state) ||
    preparing.value ||
    working.value ||
    configuring.value,
)
const canLoadTools = computed(() => writer.value.state === 'available')
const loadingTools = computed(() => preparing.value || working.value || !!error.value)
const modelPicker = ref<InstanceType<typeof ModelPicker>>()
const approvalPicker = ref<InstanceType<typeof ApprovalPicker>>()
let requestedPicker: 'model' | 'approval' | undefined
function loadPicker(which: 'model' | 'approval') {
  requestedPicker = which
  prepareTools()
}
watch(
  [preparing, () => props.visible, error, streamError],
  ([pending, shown, failed, streamFailed]) => {
    if (!shown || failed || streamFailed) requestedPicker = undefined
    if (pending || !requestedPicker) return
    const picker = requestedPicker === 'model' ? modelPicker.value : approvalPicker.value
    requestedPicker = undefined
    if (!live.value) return
    if (picker) picker.open()
    else notify('当前助手不支持此设置')
  },
  { flush: 'post' },
)
const assistantText = computed(() => messages.value.filter((m) => m.role === 'assistant').at(-1)?.text || '')
const preview = computed(() => {
  const text = assistantText.value
  const code = (language: string) =>
    text.match(new RegExp('```' + language + '[ \\t]*\\r?\\n([\\s\\S]*?)\\n```', 'i'))?.[1] || ''
  return { diff: code('diff') || code('patch'), html: code('html') }
})
watch(
  [preview, () => tab.key],
  ([value, key]) => {
    if (tab.session.id) artifacts.set(key, value)
  },
  { immediate: true },
)
function choose(e: Event) {
  const el = e.target as HTMLInputElement
  attach(Array.from(el.files || []))
  el.value = ''
}
const dragDepth = ref(0)
function dragEnter() {
  dragDepth.value++
}
function dragLeave() {
  dragDepth.value = Math.max(0, dragDepth.value - 1)
}
function drop(e: DragEvent) {
  dragDepth.value = 0
  attach(Array.from(e.dataTransfer?.files || []))
}
function paste(e: ClipboardEvent) {
  if (e.clipboardData?.files.length) {
    e.preventDefault()
    attach(Array.from(e.clipboardData.files))
  }
}
function submit(alternate = false) {
  if (!sendEnabled.value) return
  if (command.value?.name !== 'btw' && !command.value?.control) follow.value = true
  commands.submit(alternate)
  if (side.open && command.value?.name === 'btw') return
  input.value?.focus({ preventScroll: true })
}
function inputKey(e: KeyboardEvent) {
  if (commandMenu.value?.keyDown(e)) return
  if (e.key === 'Escape') escapeClip(e)
  else if (e.key === ' ') acceptSuggestion(e)
  else if (e.key === 'Enter' && !e.shiftKey && !e.isComposing && e.keyCode !== 229) {
    e.preventDefault()
    submit(e.altKey)
  }
}

const recording = ref(false),
  converting = ref(false)
const sendEnabled = computed(
  () => canSend.value && !recording.value && !converting.value && draft.value.trim() !== '/',
)
const showStop = computed(() => !!stopTurn.value && !recording.value && !converting.value)
const sendHint = computed(() => {
  if (command.value?.name === 'btw') return '打开旁问'
  if (command.value?.control) return '管理目标'
  if (!running.value || !hasDraft.value) return ''
  return delivery.value === 'queue' ? '排队发送' : '补充当前任务'
})
const progress = computed(() => {
  if (sending.value) return '正在发送'
  if (configuring.value) return '正在恢复会话设置'
  if (preparing.value && !tab.creation?.error && !error.value && !streamError.value)
    return tab.session.id ? '正在加载会话设置…' : '正在新建对话…'
  if (stoppingTurn.value && !hasDraft.value && running.value) return '正在停止回复'
  return ''
})
const buttonLabel = computed(() => progress.value || (showStop.value ? '停止回复' : sendHint.value || '发送'))
const showAlternate = computed(() => !!sendHint.value && !queueOnly.value)
const canGuideQueue = computed(
  () => name === 'Codex' && host.info.outboxSendNow === '1' && !writer.value.serialDelivery,
)
function queueRetry(entry: QueueEntry) {
  if (entry.local) retrySend(entry.id)
  else void action('outbox', { id: entry.id, action: 'retry' })
}
async function queueEdit(entry: QueueEntry) {
  if (entry.local) await editFailed(entry.id)
  else if (entry.queue) await editQueue(entry.queue)
  input.value?.focus()
}
function queueRemove(entry: QueueEntry) {
  void action('outbox', { id: entry.id, action: 'remove' })
}
function queueSendNow(entry: QueueEntry) {
  void action('outbox', { id: entry.id, action: 'sendNow' })
}
let recorder: MediaRecorder | undefined
let generation = 0,
  limit = 0
let speech: ReturnType<typeof localDictation>
function cancelRecording() {
  speech?.abort()
  speech = undefined
  generation++
  clearTimeout(limit)
  recorder?.stream.getTracks().forEach((t) => t.stop())
  recorder = undefined
  recording.value = false
}
async function dictate() {
  if (recording.value) {
    if (speech) speech.stop()
    else if (recorder?.state === 'recording') recorder.stop()
    return
  }
  if (converting.value || draftLocked.value) return
  const local = preferences.dictation === 'local' || host.info.transcription !== '1'
  const mac = navigator.platform.startsWith('Mac')
  if ((local && !mac) || !window.MediaRecorder || !MediaRecorder.isTypeSupported('audio/mp4')) {
    input.value?.focus()
    const token = ++generation
    speech = localDictation(
      (text) => {
        if (generation === token) draft.value += text
      },
      () => {
        if (generation === token) {
          recording.value = false
          speech = undefined
          clearTimeout(limit)
        }
      },
    )
    if (speech) {
      recording.value = true
      limit = window.setTimeout(() => speech?.stop(), 180000)
    }
    return
  }
  const serial = ++generation
  let stream: MediaStream | undefined
  try {
    stream = await navigator.mediaDevices.getUserMedia({ audio: true })
    if (generation !== serial) {
      stream.getTracks().forEach((t) => t.stop())
      return
    }
    const rec = (recorder = new MediaRecorder(stream, { mimeType: 'audio/mp4' }))
    const chunks: Blob[] = []
    rec.ondataavailable = (e) => chunks.push(e.data)
    rec.onstop = async () => {
      rec.stream.getTracks().forEach((t) => t.stop())
      if (serial !== generation) return
      clearTimeout(limit)
      recording.value = false
      converting.value = true
      try {
        const audio = new Blob(chunks, { type: 'audio/mp4' })
        if (audio.size > 20 * 1024 * 1024) throw new Error('录音超过 20 MB')
        const data = await base64(audio)
        const recognize = () => invoke<string>('transcribe_local', { data })
        let text = ''
        if (local) text = await recognize()
        else {
          try {
            text = (await api<{ text: string }>(host, 'transcriptions', data)).text
          } catch (e) {
            if (!mac || host.revoked || serial !== generation) throw e
            text = await recognize()
          }
        }
        if (serial === generation) draft.value += text
      } catch (e) {
        notify(e)
      } finally {
        converting.value = false
      }
    }
    rec.start()
    recording.value = true
    limit = window.setTimeout(() => {
      if (rec.state === 'recording') rec.stop()
    }, 180000)
  } catch (e) {
    stream?.getTracks().forEach((t) => t.stop())
    notify(e)
  }
}
onBeforeUnmount(() => {
  cancelRecording()
  if (reading.value.startsWith(tab.key)) silence()
  artifacts.delete(tab.key)
})
</script>
<template>
  <section
    v-show="visible"
    class="thread"
    @dragenter.prevent="dragEnter"
    @dragleave="dragLeave"
    @dragover.prevent
    @drop.prevent="drop"
  >
    <ChatSide
      v-if="side.open && visible"
      v-model="side.draft"
      :host="host"
      :path="path"
      :antigravity="name === 'Antigravity'"
      :conversation="side.conversation"
      :busy="side.busy"
      :problem="side.problem"
      @action="sideAction"
      @collapse="collapseSide"
    />
    <div class="history" ref="history" @scroll="remember">
      <div class="messages" :class="{ welcome: !messages.length }">
        <div v-if="!messages.length" class="new-chat">
          <img :src="mark" class="mark" alt="Orbit" />
          <h2 v-if="error">暂时无法读取对话</h2>
          <h2 v-else-if="writer.state === 'loading' && !tab.creation">正在读取对话…</h2>
          <h2 v-else>
            你想让我们在
            <button class="cut" :title="project.path" @click="emit('showProject')">
              {{ folder(project) }}
            </button>
            中构建什么？
          </h2>
        </div>
        <p v-if="cached" class="muted">正在显示本机缓存，连接恢复后会自动同步。</p>
        <article
          v-for="m in messages"
          :key="m.id"
          :class="{ assistant: m.role === 'assistant', rejected: m.local?.failure || m.queue?.failed }"
          :aria-label="m.role === 'assistant' ? name : undefined"
        >
          <MessageBody :host="host" :path="path" :row="m" />
          <div v-if="m.local?.failure" class="message-actions" role="status">
            <span :title="m.local.failure">{{ m.local.uncertain ? '发送结果未确认' : '发送失败' }}</span>
            <button :disabled="!canSubmit" @click="retrySend(m.local.requestId)">重试</button>
            <button :disabled="working" @click="editFailed(m.local.requestId)">
              {{ m.local.uncertain ? '放弃重试并编辑' : '编辑' }}
            </button>
          </div>
          <div v-else-if="m.queue" class="message-actions">
            <span>{{ m.queue.settingsFailed ? '设置未生效' : m.queue.failed ? '发送失败' : '排队中' }}</span>
            <button
              v-if="m.queue.failed"
              :disabled="working"
              @click="action('outbox', { id: m.queue.id, action: 'retry' })"
            >
              重试
            </button>
            <button
              v-else-if="
                name === 'Codex' &&
                host.info.outboxSendNow === '1' &&
                m.queue.mode !== 'steer' &&
                !m.queue.settings &&
                !m.queue.sendNow &&
                !requiresIdle(m.queue.text)
              "
              :disabled="working"
              @click="action('outbox', { id: m.queue.id, action: 'sendNow' })"
            >
              插队
            </button>
            <button :disabled="working" @click="editQueue(m.queue)">编辑</button>
            <button :disabled="working" @click="action('outbox', { id: m.queue.id, action: 'remove' })">
              移除
            </button>
          </div>
        </article>
        <div class="row">
          <button class="changes" v-if="preview.diff" @click="panel = 'replyDiff'">
            <IconFileDiff />查看回复中的更改
          </button>
          <button class="changes" v-if="preview.html" @click="panel = 'preview'">
            <IconFileCode />预览 HTML
          </button>
        </div>
        <ChatProgress
          v-if="live"
          :key="live.turnId ?? live.activeTurn"
          :live="live"
          :running="running"
          :fresh-result="freshResult"
          :stopping="!!stoppingTurn"
          :antigravity="name === 'Antigravity'"
        >
          <div v-if="live?.plan?.length" class="steps">
            <strong :class="{ row: name === 'Antigravity' }">
              <CodexMotion
                v-if="name === 'Antigravity'"
                :motion="planMotion"
                :plan-completed="planCompleted"
                small
              />
              执行计划
            </strong>
            <div v-for="(step, i) in live.plan" :key="i">
              {{ step.status === 'completed' ? '✓' : step.status === 'in_progress' ? '◉' : '○' }}
              {{ step.content }}
            </div>
          </div>
        </ChatProgress>
      </div>
    </div>
    <div class="compose">
      <ClipboardPanel
        v-if="clipPanel && visible"
        insert
        :blocked="clipLimit || (draftLocked ? '草稿暂时不可编辑' : '')"
        @close="clipPanel = false"
        @insert="insertClip"
      />
      <button v-if="!follow" class="latest icon" title="回到最新消息" @click="latest">
        <IconArrowDown />
      </button>
      <Modal v-if="showPrompts && visible" title="快捷提示词" @close="showPrompts = false">
        <Preferences picker @insert="insert" />
      </Modal>
      <div class="feedback">
        <div v-if="tab.creation?.error" class="row alert" role="alert">
          <span class="grow">新建对话失败，{{ tab.creation.error }}</span>
          <button @click="retryCreation">重试</button>
        </div>
        <div v-else-if="error || streamError" class="row alert">
          <span class="grow">{{ error || streamError }}</span
          ><button @click="refresh">重新同步</button>
        </div>
        <div v-else-if="editingId && canLoadTools" class="row alert">
          <span class="grow">上次编辑未确认，请先核对排队消息。</span>
          <button :disabled="loadingTools" @click="prepareTools">核对队列</button>
        </div>
        <div v-for="p in approvals" :key="p.id" class="approval">
          <strong>{{ p.title }}</strong>
          <pre v-if="p.detail">{{ p.detail }}</pre>
          <button
            v-for="o in p.options"
            :key="o.optionId"
            :disabled="working"
            @click="action('permission', { id: p.id, optionId: o.optionId })"
          >
            {{ o.name }}
          </button>
        </div>
      </div>
      <div v-if="clipShown && remoteItem" class="shared-paste-wrap" @focusout="leaveClip">
        <div class="row shared-paste" :class="{ busy: clipBusy }">
          <button
            type="button"
            class="row shared-paste-main grow"
            :disabled="!!clipLimit || draftLocked || clipBusy"
            @mousedown.prevent
            @click="insertClip"
          >
            <img
              v-if="remoteItem.kind === 'image' && clipPreview"
              :src="clipPreview"
              class="shared-paste-thumb"
              alt="图片预览"
            />
            <span v-else class="shared-paste-icon">
              <IconPhoto v-if="remoteItem.kind === 'image'" />
              <IconFile v-else-if="remoteItem.kind === 'file'" />
              <IconTypography v-else />
            </span>
            <span class="shared-paste-copy grow">
              <span class="shared-paste-title cut" :title="remoteItem.kind === 'text' ? clipInlinePreview : remoteItem.name">
                {{
                  remoteItem.kind === 'text'
                    ? clipInlinePreview || (clipPreview || previewError ? '共享文字' : '正在获取预览…')
                    : itemTitle(remoteItem)
                }}
              </span>
              <small v-if="clipBusy" class="shared-paste-meta cut" role="status">
                正在接收 {{ sizeText(clipProgress) }} / {{ sizeText(remoteItem.size) }}
              </small>
              <small v-else-if="clipLimit || previewError" class="shared-paste-meta is-error cut">
                {{ clipLimit || previewError }}
              </small>
              <small v-else class="shared-paste-meta cut">
                来自 {{ sourceName }} · {{ sizeText(remoteItem.size) }}
              </small>
            </span>
            <span v-if="!clipBusy && !clipLimit" class="shared-paste-cta">
              {{ remoteItem.kind === 'text' ? '插入' : '添加' }}
            </span>
          </button>
          <button v-if="clipBusy" type="button" class="shared-paste-sub" @click="cancelClip">取消</button>
          <template v-else>
            <button v-if="clipLimit && !clipProblem" type="button" class="shared-paste-sub" @mousedown.prevent @click="saveLatest()">
              另存为…
            </button>
            <button
              type="button"
              class="icon shared-paste-close"
              title="收起提示（Esc）"
              aria-label="收起这次提示"
              @mousedown.prevent
              @click="hideClip"
            >
              <IconX />
            </button>
          </template>
        </div>
      </div>
      <ChatCommandStatus
        :live="live"
        :pending-goal="pendingGoal"
        :side="sideHint"
        @action="goalAction"
        @reopen="openSide()"
        @status="statusId = $event"
      />
      <Modal
        v-if="visible && live?.commandStatus && live.commandStatus.messageId === statusId"
        title="会话状态"
        badge="/status"
        @close="statusId = undefined"
      >
        <MessageBody
          :host="host"
          :path="path"
          :row="{ id: live.commandStatus.messageId, role: 'assistant', text: live.commandStatus.text }"
        />
      </Modal>
      <ChatQueue
        v-if="visibleQueue.length"
        :host="host"
        :path="path"
        :items="visibleQueue"
        :can-guide="canGuideQueue"
        :disabled="working"
        :can-retry-local="canSubmit"
        @send-now="queueSendNow"
        @retry="queueRetry"
        @edit="queueEdit"
        @remove="queueRemove"
      />
      <div class="composer" :class="{ drag: dragDepth > 0 }">
        <ChatCommandMenu
          v-if="matching.length"
          ref="commandMenu"
          :names="matching"
          :query="query"
          @dismiss="commandDismissed = true"
          @select="fillDraft('/' + $event + ' ')"
        />
        <div v-if="showAlternate || planning || Object.keys(nextSettings).length" class="row hints">
          <small v-if="planning">计划模式</small>
          <small v-if="Object.keys(nextSettings).length">新设置对下一轮生效</small>
          <span class="grow"></span>
          <button v-if="showAlternate" :disabled="!sendEnabled" @click="submit(true)" title="Alt + Enter">
            {{ delivery === 'queue' ? '改为补充当前任务' : '改为排队发送' }}
          </button>
        </div>
        <input ref="picker" type="file" multiple hidden @change="choose" />
        <div v-if="visible && files.length" ref="attachments" class="attach">
          <DraftAttachment
            v-for="(file, i) in files"
            :key="i"
            :file="file"
            :locked="draftLocked"
            @remove="files.splice(i, 1)"
          />
        </div>
        <textarea
          v-model="draft"
          ref="input"
          rows="1"
          :readonly="draftLocked"
          @keydown="inputKey"
          @focus="focusClip"
          @blur="leaveClip"
          @select="rememberCursor"
          @keyup="rememberCursor"
          @input="rememberCursor"
          @click="rememberCursor"
          :placeholder="
            suggestion
              ? suggestion + '  ·  按空格接受'
              : '给 ' + name + ' 发送消息…' + (names.length ? '  ·  / 查看命令' : '')
          "
          @paste="paste"
        ></textarea>
        <div class="row tools">
          <ChatPicker
            v-if="visible"
            :tab="tab"
            :lease="writer.lease"
            :can-list-plugins="live?.canListPlugins"
            :can-set-goal="live?.canSetGoal"
            :plan-mode="live?.planMode"
            :plan-locked="running || settingsLocked || writer.state !== 'ready'"
            :can-load-tools="name === 'Codex' && canLoadTools"
            :loading-tools="loadingTools"
            :disabled="draftLocked"
            @tools="prepareTools"
            @files="picker?.click()"
            @clipboard="openClipboard"
            @goal="goal"
            @plan="togglePlan"
            @prompts="showPrompts = true"
            @insert="insert"
          />
          <button
            v-if="remoteItem && !clipProblem && !clipShown && !draftLocked"
            type="button"
            class="icon clip-tool-btn"
            :title="'共享剪贴板 · 来自 ' + sourceName"
            aria-label="共享剪贴板"
            @mousedown.prevent
            @click="openClipboard"
          >
            <IconClipboard />
            <i class="clip-dot" aria-hidden="true"></i>
          </button>
          <ApprovalPicker
            v-if="visible && approvalMode"
            ref="approvalPicker"
            :agent="name"
            :mode="approvalMode"
            :current="nextSettings.mode || approvalMode.currentValue"
            :disabled="settingsLocked"
            @select="selectSetting('mode', $event)"
          />
          <button
            v-else-if="canLoadTools"
            class="picker-trigger"
            :disabled="loadingTools"
            @click="loadPicker('approval')"
          >
            操作批准
          </button>
          <div class="row send-tools">
            <button
              v-if="canLoadTools"
              class="picker-trigger"
              title="模型与思考程度"
              :disabled="loadingTools"
              @click="loadPicker('model')"
            >
              模型
            </button>
            <ModelPicker
              v-else-if="visible"
              ref="modelPicker"
              :options="engineOptions"
              :pending="nextSettings"
              :disabled="settingsLocked"
              @select="selectSetting"
            />
            <button
              v-if="loaded"
              class="icon"
              :class="{ active: recording }"
              :title="
                recording
                  ? '停止录音'
                  : host.info.transcription === '1' && preferences.dictation === 'auto'
                    ? '语音输入，完成后由 Core 转写'
                    : '本机语音输入'
              "
              :disabled="converting || draftLocked"
              @click="dictate"
            >
              <IconMicrophone />
            </button>
            <button
              :key="showStop ? stopTurn : 'send'"
              class="icon send"
              :title="buttonLabel"
              :aria-label="buttonLabel"
              :disabled="!showStop && !sendEnabled"
              @click="showStop ? action('stop') : submit()"
            >
              <span v-if="progress" class="send-progress" aria-hidden="true"></span>
              <IconPlayerStopFilled v-else-if="showStop" />
              <IconArrowUp v-else />
            </button>
          </div>
        </div>
      </div>
      <div class="row footline">
        <span class="dot" :class="{ offline: !!error }"></span
        ><span class="cut">{{ host.name }} · {{ host.route || '连接中' }}</span>
        <span class="grow cut" role="status">{{
          recording
            ? '录音中，再点一次转写'
            : converting
              ? '正在转写…'
              : sending
                ? ''
                : progress || sendHint || (running ? '处理中' : status)
        }}</span>
      </div>
    </div>
  </section>
</template>
