<script setup lang="ts">
import { computed, ref, watch, nextTick, onBeforeUnmount } from 'vue'
import {
  IconPlus,
  IconMicrophone,
  IconArrowUp,
  IconPlayerStopFilled,
  IconX,
  IconFileDiff,
  IconFileCode,
} from '@tabler/icons-vue'
import { agent, api, artifacts, folder, icons, notify, panel, type Tab } from './workspace'
import { invoke } from '@tauri-apps/api/core'
import { base64, requiresIdle } from './drafts'
import { preferences, reading, silence } from './preferences'
import { localDictation } from './dictation'
import ChatPicker from './ChatPicker.vue'
import { IconArrowDown, IconPuzzle, IconBolt, IconTarget, IconListCheck } from '@tabler/icons-vue'
import { useSession } from './session'
import MessageBody from './MessageBody.vue'
import mark from './assets/orbit.png'

const props = defineProps<{ tab: Tab; visible: boolean }>()
const tab = props.tab
const { host, project } = tab
const name = agent(project)
const {
  path,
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
  approvals,
  draft,
  files,
  attach,
  action,
  send,
  working,
  canSend,
  retry,
  discardRetry,
  error,
  streamError,
  refresh,
} = useSession(tab, () => props.visible)
const history = ref<HTMLElement>(),
  input = ref<HTMLTextAreaElement>(),
  picker = ref<HTMLInputElement>()
const follow = ref(true)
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
watch(
  () => props.visible,
  (shown) => {
    if (shown && history.value) {
      history.value.scrollTop = offset
      bottom()
    }
    if (!shown) cancelRecording()
    else if (input.value) {
      input.value.style.height = '46px'
      input.value.style.height = Math.min(156, input.value.scrollHeight) + 'px'
    }
  },
  { flush: 'post' },
)
const popup = ref<'plugins' | 'prompts'>()
function insert(text: string) {
  popup.value = undefined
  if (!loaded.value || working.value || retry.value) return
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
function acceptSuggestion(e: KeyboardEvent) {
  if (!e.isComposing && e.keyCode !== 229 && suggestion.value) {
    e.preventDefault()
    fillDraft(suggestion.value)
  }
}
function goal() {
  if (!/^\/goal(?:\s|$)/.test(draft.value.trimStart())) fillDraft('/goal ' + draft.value)
}
function latest() {
  follow.value = true
  bottom()
}
function fillDraft(text: string) {
  if (!loaded.value || working.value || retry.value) return
  draft.value = text
  input.value?.focus()
}
watch(draft, async () => {
  await nextTick()
  if (input.value) {
    input.value.style.height = '46px'
    input.value.style.height = Math.min(156, input.value.scrollHeight) + 'px'
  }
})
const status = computed(
  () =>
    ({
      loading: '同步中…',
      readOnly: '只读',
      occupied: '其他设备正在使用',
      available: '发送时自动接手',
      opening: '正在接手…',
      busy: '处理中',
      ready: '',
    })[writer.value.state] || '',
)
const activity = computed(() => live.value?.activity?.filter((x) => x.status === 'in_progress').at(-1)?.title)
const engineOptions = computed(() =>
  live.value?.options?.filter(
    (o) => ['model', 'reasoning_effort', 'mode', 'fast-mode'].includes(o.configId) && o.options?.length,
  ),
)
const labels: Record<string, string> = {
  model: '模型',
  reasoning_effort: '思考程度',
  mode: '操作批准',
  'fast-mode': '快速模式',
}
const options: Record<string, string> = { low: '低', medium: '中', high: '高', xhigh: '极高', max: '最高' }
const assistantText = computed(() => messages.value.filter((m) => m.role === 'assistant').at(-1)?.text || '')
const preview = computed(() => {
  const text = assistantText.value
  const code = (language: string) =>
    text.match(new RegExp('```' + language + '[ \\t]*\\r?\\n([\\s\\S]*?)\\n```', 'i'))?.[1] || ''
  return { diff: code('diff') || code('patch'), html: code('html') }
})
watch(preview, (value) => artifacts.set(tab.key, value), { immediate: true })
function choose(e: Event) {
  const el = e.target as HTMLInputElement
  attach(Array.from(el.files || []))
  el.value = ''
}
function drop(e: DragEvent) {
  attach(Array.from(e.dataTransfer?.files || []))
}
function paste(e: ClipboardEvent) {
  if (e.clipboardData?.files.length) {
    e.preventDefault()
    attach(Array.from(e.clipboardData.files))
  }
}
function submit(alternate = false) {
  if (!canSend.value || recording.value || converting.value) return
  follow.value = true
  void send(alternate).then(() => {
    if (props.visible) input.value?.focus()
  })
}
function enter(e: KeyboardEvent) {
  if (!e.shiftKey && !e.isComposing && e.keyCode !== 229) {
    e.preventDefault()
    submit(e.altKey)
  }
}

const recording = ref(false),
  converting = ref(false)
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
  if (converting.value || working.value || retry.value) return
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
  <section v-show="visible" class="thread" @dragover.prevent @drop.prevent="drop">
    <div class="history" ref="history" @scroll="remember">
      <div class="messages">
        <div v-if="!messages.length" class="empty">
          <img :src="mark" class="mark" alt="Orbit" />
          <h2>
            {{ error ? '暂时无法读取对话' : writer.state === 'loading' ? '正在读取对话…' : '今天想做什么？' }}
          </h2>
          <p>{{ host.name }} · {{ folder(project) }} · {{ name }}</p>
          <button v-if="!retry" @click="fillDraft('帮我梳理一下项目结构')">梳理项目结构</button>
          <button v-if="!retry" @click="fillDraft('查看最近的代码改动')">查看最近改动</button>
        </div>
        <p v-if="cached" class="muted">正在显示本机缓存，连接恢复后会自动同步。</p>
        <article v-for="m in messages" :key="m.id">
          <div v-if="m.role === 'assistant'" class="row assistant">
            <img :src="icons[name]" alt="" /><b>{{ name }}</b>
          </div>
          <MessageBody :host="host" :path="path" :row="m" />
        </article>
        <div class="row">
          <button class="changes" v-if="preview.diff" @click="panel = 'diff'">
            <IconFileDiff />查看代码更改
          </button>
          <button class="changes" v-if="preview.html" @click="panel = 'preview'">
            <IconFileCode />预览 HTML
          </button>
        </div>
        <div v-if="live?.plan?.length" class="steps">
          <strong>执行计划</strong>
          <div v-for="(step, i) in live.plan" :key="i">
            {{ step.status === 'completed' ? '✓' : step.status === 'in_progress' ? '◉' : '○' }}
            {{ step.content }}
          </div>
        </div>
        <details v-if="live?.activity?.length" class="steps">
          <summary>
            {{ running ? activity || '处理中' : '活动记录' }} · {{ live.activity.length }} 项
            {{ live.elapsedMs ? ' · ' + Math.round(live.elapsedMs / 1000) + ' 秒' : '' }}
          </summary>
          <div v-for="a in live.activity" :key="a.id">
            {{ a.status === 'completed' ? '✓' : a.status === 'failed' ? '×' : '·' }} {{ a.title }}
          </div>
        </details>
        <small v-else-if="running">正在回复…</small>
      </div>
    </div>
    <div class="compose">
      <button v-if="!follow" class="latest icon" title="回到最新消息" @click="latest">
        <IconArrowDown />
      </button>
      <ChatPicker
        v-if="popup && visible"
        :kind="popup"
        :tab="tab"
        :lease="writer.lease"
        @insert="insert"
        @close="popup = undefined"
      />
      <div class="feedback">
        <div v-if="error || streamError" class="row alert">
          <span class="grow">{{ error || streamError }}</span
          ><button @click="refresh">重新同步</button>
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
        <div v-for="m in writer.outbox" :key="m.id" class="row queue">
          <span>{{
            m.settingsFailed
              ? '设置未生效'
              : m.failed
                ? '投递待确认'
                : m.id === writer.delivering
                  ? '正在投递'
                  : m.sendNow || m.mode === 'steer'
                    ? '补充当前任务'
                    : '排队中'
          }}</span
          ><span class="grow cut" :title="m.text">{{ m.text || m.files?.[0]?.name || '图片' }}</span>
          <small v-if="m.files?.length || m.image || m.images?.length"
            >{{ (m.files?.length || 0) + (m.images?.length || (m.image ? 1 : 0)) }} 个附件</small
          >
          <button v-if="m.failed" @click="action('outbox', { id: m.id, action: 'retry' })">重试</button>
          <button
            v-else-if="
              name === 'Codex' &&
              host.info.outboxSendNow === '1' &&
              m.mode !== 'steer' &&
              !m.settings &&
              !m.sendNow &&
              !requiresIdle(m.text) &&
              m.id !== writer.delivering
            "
            @click="action('outbox', { id: m.id, action: 'sendNow' })"
          >
            插队
          </button>
          <button v-if="m.id !== writer.delivering" :disabled="working || retry" @click="editQueue(m)">
            编辑
          </button>
          <button v-if="m.id !== writer.delivering" @click="action('outbox', { id: m.id, action: 'remove' })">
            移除
          </button>
        </div>
        <div v-if="retry" class="row alert">
          回执待确认，请先核对记录。<button @click="submit()">重试同一条</button
          ><button :disabled="working" @click="discardRetry">放弃重试并编辑</button>
        </div>
      </div>
      <div class="composer">
        <div v-if="running || live?.planMode || Object.keys(nextSettings).length" class="row hints">
          <small v-if="live?.planMode">计划模式</small>
          <small v-if="Object.keys(nextSettings).length">新设置对下一轮生效</small>
          <span class="grow"></span>
          <button
            v-if="running && !retry && !queueOnly"
            :disabled="!canSend"
            @click="submit(true)"
            title="Alt + Enter"
          >
            {{ delivery === 'queue' ? '改为补充当前任务' : '改为排队发送' }}
          </button>
        </div>
        <input ref="picker" type="file" multiple hidden @change="choose" />
        <div class="attach">
          <button
            v-for="(file, i) in files"
            :key="i"
            :disabled="working || retry"
            @click="files.splice(i, 1)"
          >
            <span class="cut">{{ file.name }}</span
            ><IconX />
          </button>
        </div>
        <textarea
          v-model="draft"
          ref="input"
          rows="1"
          :readonly="!loaded || working || retry"
          @keydown.space="acceptSuggestion"
          :placeholder="suggestion ? suggestion + '  ·  按空格接受' : '给 ' + name + ' 发送消息…'"
          @keydown.enter="enter"
          @paste="paste"
        ></textarea>
        <div class="row tools">
          <button
            class="icon plus"
            title="添加文件或图片"
            :disabled="working || retry"
            @click="picker?.click()"
          >
            <IconPlus />
          </button>
          <button
            class="icon"
            title="快捷提示词"
            :disabled="working || retry || !loaded"
            @click="popup = 'prompts'"
          >
            <IconBolt />
          </button>
          <button
            class="icon"
            v-if="live?.canListPlugins"
            title="插件与技能"
            :disabled="working || retry"
            @click="popup = 'plugins'"
          >
            <IconPuzzle />
          </button>
          <button
            class="icon"
            v-if="live?.canSetGoal"
            title="追求目标"
            :disabled="working || retry"
            @click="goal"
          >
            <IconTarget />
          </button>
          <button
            class="icon"
            v-if="live?.planMode != null"
            :class="{ active: live.planMode }"
            :title="live.planMode ? '退出计划模式' : '计划模式'"
            :disabled="running || working || writer.state !== 'ready'"
            @click="
              action('config', { configId: 'collaboration_mode', value: live.planMode ? 'default' : 'plan' })
            "
          >
            <IconListCheck />
          </button>
          <button
            v-if="writer.state === 'available'"
            class="inline"
            @click="action('takeover')"
            :disabled="working"
          >
            接手会话
          </button>
          <select
            v-for="opt in engineOptions"
            :key="opt.configId"
            :title="labels[opt.configId]"
            :aria-label="labels[opt.configId]"
            :value="nextSettings[opt.configId] || opt.currentValue"
            :disabled="!['ready', 'busy'].includes(writer.state) || working || retry || configuring"
            @change="selectSetting(opt.configId, ($event.target as HTMLSelectElement).value)"
          >
            <option v-for="o in opt.options" :key="o.value" :value="o.value">
              {{ options[o.value] || o.name }}
            </option>
          </select>
          <div class="grow"></div>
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
            :disabled="converting || retry || working"
            @click="dictate"
          >
            <IconMicrophone />
          </button>
          <button
            v-if="running && live?.activeTurn"
            class="icon"
            title="停止回复"
            :disabled="working"
            @click="action('stop', { turn: live.activeTurn })"
          >
            <IconPlayerStopFilled />
          </button>
          <button
            class="icon send"
            :title="running ? (delivery === 'queue' ? '排队发送' : '补充当前任务') : '发送'"
            :disabled="!canSend || recording || converting"
            @click="submit()"
          >
            <IconArrowUp />
          </button>
        </div>
      </div>
      <div class="row footline">
        <span class="dot" :class="{ offline: !!error }"></span
        ><span class="cut">{{ host.name }} · {{ host.route || '连接中' }}</span>
        <span class="grow cut">{{
          recording
            ? '录音中，再点一次转写'
            : converting
              ? '正在转写…'
              : running
                ? delivery === 'queue'
                  ? '排队发送'
                  : '补充当前任务'
                : status
        }}</span>
        <button v-if="writer.state === 'ready' && !running" :disabled="working" @click="action('release')">
          交还电脑
        </button>
      </div>
    </div>
  </section>
</template>
