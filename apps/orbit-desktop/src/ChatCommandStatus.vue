<script setup lang="ts">
import { computed } from 'vue'
import { IconArrowsMinimize, IconInfoCircle, IconMessageQuestion, IconTargetArrow } from '@tabler/icons-vue'
import type { Live } from './session'
import type { GoalAction } from './slashCommands'

const props = defineProps<{
  live?: Live
  pendingGoal: boolean
  side?: string
}>()
defineEmits<{ reopen: []; action: [action: GoalAction]; status: [id: string] }>()

const statuses: Record<string, string> = {
  active: '目标进行中',
  paused: '目标已暂停',
  complete: '目标已完成',
  blocked: '目标受阻',
  limited: '目标受限',
}
const actions: Record<GoalAction, string> = { pause: '暂停', resume: '继续', clear: '清除' }
const compact = {
  in_progress: '正在压缩上下文…',
  completed: '已压缩上下文',
  failed: '压缩上下文失败',
  cancelled: '已取消压缩',
}
const controls = computed(() => {
  const status = props.live?.goal?.status
  return props.live?.goalActions?.filter(
    (action) =>
      action === 'clear' ||
      (action === 'pause' && status === 'active') ||
      (action === 'resume' && ['paused', 'limited', 'blocked'].includes(status || '')),
  )
})
</script>

<template>
  <div v-if="side || live?.goal || live?.compaction || live?.commandStatus" class="command-status">
    <div v-if="live?.goal" class="row goal">
      <IconTargetArrow />
      <details class="grow">
        <summary class="row" :title="live.goal.objective">
          <span>{{ statuses[live.goal.status] || '目标' }}</span>
          <span class="cut grow">{{ live.goal.objective }}</span>
        </summary>
        <div class="objective">{{ live.goal.objective }}</div>
        <small v-if="live.goal.tokensUsed != null">{{ live.goal.tokensUsed.toLocaleString() }} tokens</small>
        <small v-if="live.goal.timeUsedSeconds != null"> {{ live.goal.timeUsedSeconds }} 秒</small>
      </details>
      <button
        v-for="action in controls"
        :key="action"
        :disabled="pendingGoal"
        @click="$emit('action', action)"
      >
        {{ actions[action] }}
      </button>
    </div>
    <div v-if="live?.compaction || live?.commandStatus || side" class="row command-tools">
      <span v-if="live?.compaction" class="row" role="status">
        <IconArrowsMinimize />{{ compact[live.compaction] }}
      </span>
      <button
        v-if="live?.commandStatus"
        aria-haspopup="dialog"
        title="查看上次 /status 的结果"
        @click="$emit('status', live.commandStatus.messageId)"
      >
        <IconInfoCircle />查看会话状态
      </button>
      <button v-if="side" @click="$emit('reopen')"><IconMessageQuestion />{{ side }}</button>
    </div>
  </div>
</template>

<style scoped>
.command-status {
  max-width: 766px;
  margin: 0 auto 6px;
  color: var(--second);
  font-size: 13px;
}
.command-status svg {
  width: 16px;
  height: 16px;
  color: var(--purple);
}
.command-status button {
  padding: 4px 6px;
  color: var(--on-text);
}
.goal {
  gap: 4px;
  align-items: baseline;
}
.goal > svg {
  align-self: flex-start;
  margin-top: 6px;
}
summary {
  cursor: pointer;
  padding: 4px 6px;
  border-radius: 6px;
}
summary::-webkit-details-marker {
  display: none;
}
summary .cut {
  color: var(--dim);
}
.objective {
  max-height: 12vh;
  padding: 3px 6px;
  white-space: pre-wrap;
  overflow: auto;
  overflow-wrap: anywhere;
}
.command-tools {
  flex-wrap: wrap;
  gap: 14px;
}
</style>
