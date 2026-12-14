<script setup lang="ts">
import { computed, onBeforeUnmount, shallowRef, watch } from 'vue'
import CodexMotion from './CodexMotion.vue'
import { CodexProgressTiming, type Progress } from './codexProgress'
import type { Activity, Live } from './session'

const props = defineProps<{
  live: Live
  running: boolean
  freshResult: boolean
  stopping: boolean
  antigravity: boolean
}>()

const finished = computed(() => props.live.phase === 'idle')
const steps = computed(() => props.live.activity ?? [])
const active = computed(() => steps.value.filter((step) => step.status === 'in_progress'))
const timing = new CodexProgressTiming()
const paced = shallowRef<Progress>()
let scheduled: number | undefined
let timer: number | undefined

function updateHeadline() {
  paced.value = timing.shown
  if (scheduled === timing.deadline) return
  window.clearTimeout(timer)
  scheduled = timing.deadline
  if (scheduled == null) return
  timer = window.setTimeout(
    () => {
      scheduled = undefined
      timing.advance(performance.now())
      updateHeadline()
    },
    Math.ceil(scheduled - performance.now()),
  )
}
watch(
  () =>
    !props.antigravity && props.running && !props.stopping && !props.live.permissions?.length
      ? props.live
      : undefined,
  (live) => {
    timing.receive(live, performance.now())
    updateHeadline()
  },
  { immediate: true },
)
onBeforeUnmount(() => window.clearTimeout(timer))

const waiting = computed<Progress | undefined>(() => {
  if (!props.running) return
  if (props.stopping) return { label: '正在停止…', motion: 'stopping' }
  if (props.live.permissions?.length) return { label: '等待批准', motion: 'approval' }
  if (!props.antigravity) {
    if (paced.value?.motion === 'paused' || paced.value?.motion === 'pending') return paced.value
    return
  }
  if (active.value.length || props.live.phase !== 'working') return
  const last = steps.value.at(-1)
  if (last?.status === 'paused') return { label: '已暂停', motion: 'paused' }
  if (last?.status === 'pending') return { label: '等待执行', motion: 'pending' }
})
const sweeping = computed(() => props.running && !waiting.value)

function action(step: Activity): Progress {
  const line = step.title.trim().split(/\r?\n/, 1)[0]
  if (step.kind === 'read' || step.kind === 'edit') {
    const file = line
      .replace(/^(Read|Edit|Reading|Editing)\s+/i, '')
      .split(/[\\/]/)
      .at(-1)
    return step.kind === 'read'
      ? { label: '正在读取 ' + (file || '文件'), motion: 'reading' }
      : { label: '正在编辑 ' + (file || '文件'), motion: 'editing' }
  }
  if (step.kind === 'search') {
    // Codex's WebSearchReporter uses the same kind for opening a specific page.
    const openPage = line === 'Open page' || line.startsWith('Open page: ')
    return { label: '正在搜索…', motion: openPage ? 'fetch' : 'search' }
  }
  if (step.kind === 'fetch') return { label: '正在获取网页内容', motion: 'fetch' }
  if (step.kind === 'execute') {
    const [command, arg] = line.split(/\s+/, 2)
    if (command === 'rg' || command === 'grep') return { label: '正在搜索…', motion: 'search' }
    if (command === 'git' && /^[a-z][a-z-]*$/i.test(arg || ''))
      return { label: '正在运行 git ' + arg, motion: 'tools' }
    const tool = command
      .split(/[\\/]/)
      .at(-1)
      ?.replace(/\.exe$/i, '')
    return {
      label: '正在运行 ' + (command || '命令'),
      motion: tool === 'rg' || tool === 'grep' ? 'search' : tool === 'cat' ? 'reading' : 'tools',
    }
  }
  return { label: line || '处理中', motion: step.kind === 'think' ? 'thinking' : 'tools' }
}

function result({ outcome, elapsedMs }: Live): Progress {
  let status: Progress
  if (outcome === 'completed') status = { label: '已完成', motion: 'done' }
  else if (outcome === 'failed') status = { label: '执行失败', motion: 'failed' }
  else if (outcome === 'stopped') status = { label: '已停止', motion: 'stopped' }
  else status = { label: '本轮已结束', motion: 'ended' }
  if (elapsedMs != null && Number.isFinite(elapsedMs) && elapsedMs >= 0)
    status.label += elapsedMs < 1000 ? ' · 用时不足 1 秒' : ' · 用时 ' + Math.floor(elapsedMs / 1000) + ' 秒'
  return status
}

const progress = computed<Progress>(() => {
  if (finished.value) return result(props.live)
  if (waiting.value) return waiting.value
  if (paced.value) return paced.value
  if (active.value.length > 1)
    return { label: '正在执行 ' + active.value.length + ' 项操作', motion: 'parallel' }
  if (active.value.length) return action(active.value[0])
  if (props.live.phase === 'thinking') return { label: '正在思考…', motion: 'thinking' }
  if (props.live.phase === 'answering') return { label: '正在回复…', motion: 'reply' }
  return { label: '处理中', motion: 'working' }
})
const label = computed(() => progress.value.label)
const motion = computed(() =>
  sweeping.value && props.live.compaction === 'in_progress' ? 'compact' : progress.value.motion,
)
const summary = computed(() => {
  if (finished.value) return label.value
  const parts = [label.value]
  if (
    steps.value.length &&
    (props.antigravity ? !sweeping.value || active.value.length < 2 : progress.value.motion !== 'parallel')
  )
    parts.push(steps.value.length + ' 项')
  if (props.antigravity && props.live.elapsedMs) parts.push(Math.round(props.live.elapsedMs / 1000) + ' 秒')
  return parts.join(' · ')
})

// Keep the preview local to the live turn. The full tool titles stay in the disclosure.
const previewing = computed(
  () =>
    props.antigravity &&
    props.running &&
    !props.stopping &&
    !props.live.permissions?.length &&
    props.live.phase !== 'answering',
)
const thought = computed(() =>
  previewing.value || (finished.value && props.antigravity) ? props.live.thought?.trim() : '',
)
const hasDetails = computed(
  () =>
    !!(
      steps.value.length ||
      thought.value ||
      ((!props.antigravity || finished.value) && props.live.plan?.length)
    ),
)
const snippet = computed(() => {
  if (!previewing.value) return ''
  const parts = thought.value?.split(/\r?\n\s*\r?\n/) ?? []
  const heading = parts.at(-2)?.match(/^\*\*(.+)\*\*$/)?.[1]
  const last = parts.at(-1)?.replace(/^\*\*(.+?)\*\*/m, '$1') ?? ''
  return heading ? heading + '\n' + last : last
})
const recent = computed(() => {
  if (!previewing.value) return []
  const repeated =
    active.value.length === 1 && active.value[0].title === label.value ? active.value[0] : undefined
  return steps.value.filter((step) => !step.beforeMessageId && step !== repeated).slice(-3)
})
const marks: Record<string, string> = {
  completed: '✓',
  failed: '×',
  cancelled: '已取消',
  paused: '已暂停',
  pending: '等待',
  in_progress: '进行中',
}
</script>

<template>
  <slot v-if="antigravity && !finished" />
  <details
    v-if="(running || finished) && hasDetails"
    :key="finished ? 'result' : 'live'"
    class="steps"
    :class="{ 'codex-steps': !antigravity }"
  >
    <summary>
      <span class="progress-summary">
        <CodexMotion :motion="motion" :small="antigravity" :still="finished && !freshResult" />
        <span class="progress-label" :class="{ sweeping }">{{ summary }}</span>
      </span>
      <span v-if="snippet || recent.length" class="activity-preview">
        <span v-if="snippet" class="thought-snippet">{{ snippet }}</span>
        <span v-for="step in recent" :key="step.id" class="cut">
          {{ marks[step.status] || '·' }} {{ step.title }}
        </span>
      </span>
    </summary>
    <slot v-if="finished || !antigravity" />
    <div v-if="thought" class="thought">{{ thought }}</div>
    <div v-for="step in steps" :key="step.id" class="activity-step">
      {{ marks[step.status] || '·' }} {{ step.title }}
    </div>
  </details>
  <small
    v-else-if="running || (finished && freshResult)"
    class="progress-summary"
    :class="{ 'codex-steps': !antigravity }"
  >
    <CodexMotion :motion="motion" :small="antigravity" />
    <span class="progress-label" :class="{ sweeping }">{{ label }}</span>
  </small>
</template>

<style scoped>
.codex-steps > summary,
small.codex-steps.progress-summary {
  display: flex;
  align-items: center;
  min-height: 44px;
  padding-block: 0;
  white-space: nowrap;
}
small.codex-steps.progress-summary {
  margin: 12px 0;
  color: var(--second);
  font-size: 13px;
  line-height: 1.8;
}
.codex-steps > summary::-webkit-details-marker {
  display: none;
}
.codex-steps > summary::after {
  content: '›';
  margin-left: 7px;
}
.codex-steps[open] > summary::after {
  transform: rotate(90deg);
}
.progress-label {
  display: inline-block;
  width: fit-content;
  max-width: calc(100% - 1.5em);
  vertical-align: bottom;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.progress-summary {
  display: inline-flex;
  gap: 8px;
  align-items: center;
  vertical-align: middle;
  max-width: calc(100% - 1.5em);
}
.progress-summary .progress-label {
  min-width: 0;
  max-width: none;
}
.activity-preview {
  display: block;
  margin: 4px 0 0 5px;
  padding-left: 14px;
  border-left: 1px solid var(--stroke);
  color: var(--dim);
  line-height: 1.65;
}
details[open] .activity-preview {
  display: none;
}
.thought-snippet {
  display: -webkit-box;
  -webkit-box-orient: vertical;
  -webkit-line-clamp: 3;
  overflow: hidden;
  white-space: pre-line;
  color: var(--second);
}
.activity-step,
.thought {
  white-space: pre-wrap;
}
.thought {
  max-height: 14em;
  overflow: auto;
}
@media (prefers-reduced-motion: no-preference) {
  .sweeping {
    --peak: #101118;
    background: linear-gradient(
        105deg,
        var(--dim) 37%,
        var(--on-text) 45%,
        var(--peak) 48% 52%,
        var(--on-text) 55%,
        var(--dim) 63%
      )
      100% 50% / 250% 100% no-repeat;
    -webkit-background-clip: text;
    background-clip: text;
    color: transparent;
    animation: sweep 1.35s linear infinite;
  }
  .dark .sweeping {
    --peak: #fff;
  }
}
@media (forced-colors: active) {
  .sweeping {
    background: none;
    color: CanvasText;
    animation: none;
  }
}
@keyframes sweep {
  to {
    background-position: 0% 50%;
  }
}
</style>
