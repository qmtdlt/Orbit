<script setup lang="ts">
import { ref, watch } from 'vue'
import {
  IconArrowsMinimize,
  IconBulb,
  IconGitPullRequest,
  IconInfoCircle,
  IconMessageQuestion,
  IconTargetArrow,
} from '@tabler/icons-vue'
import type { CommandName } from './slashCommands'

const labels = {
  compact: { icon: IconArrowsMinimize, text: '压缩上下文' },
  btw: { icon: IconMessageQuestion, text: '旁问，可独立追问' },
  goal: { icon: IconTargetArrow, text: '设置持续目标' },
  plan: { icon: IconBulb, text: '切换计划模式，或附上任务' },
  review: { icon: IconGitPullRequest, text: '审查代码' },
  status: { icon: IconInfoCircle, text: '查看会话状态' },
}
const props = defineProps<{ names: CommandName[]; query: string }>()
const emit = defineEmits<{ select: [name: CommandName]; dismiss: [] }>()
const selected = ref(0)
const menu = ref<HTMLElement>()
watch(
  () => props.names.join(' '),
  () => {
    selected.value = 0
  },
)
watch(
  selected,
  () => {
    menu.value?.querySelector('[aria-selected="true"]')?.scrollIntoView({ block: 'nearest' })
  },
  { flush: 'post' },
)

function keyDown(event: KeyboardEvent) {
  if (
    event.isComposing ||
    event.keyCode === 229 ||
    event.metaKey ||
    event.ctrlKey ||
    event.altKey ||
    event.shiftKey
  )
    return false
  const key = event.key
  const current = props.names[selected.value]
  if (key === 'Escape') emit('dismiss')
  else if (key === 'ArrowDown' || key === 'ArrowUp') {
    const count = props.names.length
    selected.value = (selected.value + (key === 'ArrowDown' ? 1 : -1) + count) % count
  } else if (key === 'Tab' || (key === 'Enter' && current !== props.query)) emit('select', current)
  else return false
  event.preventDefault()
  return true
}
defineExpose({ keyDown })
</script>

<template>
  <div ref="menu" class="picker-panel command-menu" role="listbox" aria-label="会话命令" @mousedown.prevent>
    <button
      v-for="(name, i) in names"
      :key="name"
      role="option"
      tabindex="-1"
      :aria-selected="selected === i"
      @mousemove="selected = i"
      @click="emit('select', name)"
    >
      <component :is="labels[name].icon" />
      <code>/{{ name }}</code>
      <span class="grow cut">{{ labels[name].text }}</span>
      <kbd v-if="selected === i">Tab</kbd>
    </button>
  </div>
</template>

<style scoped>
.command-menu {
  width: min(370px, 100%);
  max-height: min(32vh, 270px);
  overflow: auto;
  overscroll-behavior: contain;
  padding: 6px;
  left: 0;
}
.command-menu button {
  display: flex;
  padding: 7px 9px;
  width: 100%;
  font-size: 13px;
  color: var(--second);
}
.command-menu button[aria-selected='true'] {
  color: var(--on-text);
  background: var(--on);
}
.command-menu code {
  width: 72px;
  text-align: left;
}
.command-menu svg {
  width: 17px;
  height: 17px;
}
</style>
