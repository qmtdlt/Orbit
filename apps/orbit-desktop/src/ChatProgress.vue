<script setup lang="ts">
import { computed } from 'vue'
import type { Activity, Live } from './session'

const props = defineProps<{
  live: Live
  running: boolean
  stopping: boolean
  antigravity: boolean
}>()

const steps = computed(() => props.live.activity ?? [])
const active = computed(() => steps.value.filter((step) => step.status === 'in_progress'))
const waiting = computed(() => {
  if (!props.running) return ''
  if (props.stopping) return '正在停止…'
  if (props.live.permissions?.length) return '等待批准'
  if (active.value.length || props.live.phase !== 'working') return ''
  const last = steps.value.at(-1)
  if (last?.status === 'paused') return '已暂停'
  if (last?.status === 'pending') return '等待执行'
  return ''
})
const sweeping = computed(() => props.running && !waiting.value)

function actionTitle(step: Activity) {
  const line = step.title.trim().split(/\r?\n/, 1)[0]
  if (step.kind === 'read' || step.kind === 'edit') {
    const file = line
      .replace(/^(Read|Edit|Reading|Editing)\s+/i, '')
      .split(/[\\/]/)
      .at(-1)
    return (step.kind === 'read' ? '正在读取 ' : '正在编辑 ') + (file || '文件')
  }
  if (step.kind === 'search') return '正在搜索…'
  if (step.kind === 'fetch') return '正在获取网页内容'
  if (step.kind === 'execute') {
    const [command, arg] = line.split(/\s+/, 2)
    if (command === 'rg' || command === 'grep') return '正在搜索…'
    if (command === 'git' && /^[a-z][a-z-]*$/i.test(arg || '')) return '正在运行 git ' + arg
    return '正在运行 ' + (command || '命令')
  }
  return line || '处理中'
}

const label = computed(() => {
  if (!props.running) return '活动记录'
  if (waiting.value) return waiting.value
  if (active.value.length > 1) return '正在执行 ' + active.value.length + ' 项操作'
  if (active.value.length) return actionTitle(active.value[0])
  if (props.live.phase === 'thinking') return '正在思考…'
  if (props.live.phase === 'answering') return '正在回复…'
  return '处理中'
})
const summary = computed(() => {
  const parts = [label.value]
  if (steps.value.length && (!sweeping.value || active.value.length < 2))
    parts.push(steps.value.length + ' 项')
  if (props.live.elapsedMs) parts.push(Math.round(props.live.elapsedMs / 1000) + ' 秒')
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
const thought = computed(() => (previewing.value ? props.live.thought?.trim() : ''))
const snippet = computed(() => {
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
  <details v-if="steps.length || thought" class="steps">
    <summary>
      <span class="progress-label" :class="{ sweeping }">{{ summary }}</span>
      <span v-if="snippet || recent.length" class="activity-preview">
        <span v-if="snippet" class="thought-snippet">{{ snippet }}</span>
        <span v-for="step in recent" :key="step.id" class="cut">
          {{ marks[step.status] || '·' }} {{ step.title }}
        </span>
      </span>
    </summary>
    <div v-if="thought" class="thought">{{ thought }}</div>
    <div v-for="step in steps" :key="step.id">{{ marks[step.status] || '·' }} {{ step.title }}</div>
  </details>
  <small v-else class="progress-label" :class="{ sweeping }">{{ label }}</small>
</template>

<style scoped>
.progress-label {
  display: inline-block;
  width: fit-content;
  max-width: calc(100% - 1.5em);
  vertical-align: bottom;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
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
.thought {
  white-space: pre-wrap;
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
