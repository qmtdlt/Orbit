<script setup lang="ts">
import { computed, nextTick, ref } from 'vue'
import { invoke } from '@tauri-apps/api/core'
import {
  IconCheck,
  IconEye,
  IconFilePencil,
  IconHandStop,
  IconListDetails,
  IconShield,
  IconShieldCheck,
  IconShieldExclamation,
} from '@tabler/icons-vue'
import { notify, type Agent } from './workspace'
import type { SessionOption } from './session'
import { useComposerPicker } from './useComposerPicker'

const props = defineProps<{ agent: Agent; mode: SessionOption; current: string; disabled: boolean }>()
const emit = defineEmits<{ select: [value: string] }>()
const open = ref(false)
const { root, trigger } = useComposerPicker(
  () => open.value,
  () => (open.value = false),
  close,
)

type Detail = { label: string; hint: string; icon: typeof IconShield }
const modes: Record<Agent, Record<string, Detail>> = {
  Codex: {
    'read-only': { label: '只读', hint: '修改文件或联网前询问你', icon: IconEye },
    'workspace-write': { label: '请求批准', hint: '修改工作区外的文件或联网前询问你', icon: IconHandStop },
    agent: { label: '帮我批准', hint: '由 Codex 审查请求，遇到风险时询问你', icon: IconShieldCheck },
    'agent-full-access': {
      label: '完全访问权限',
      hint: '可直接联网和修改电脑上的文件，无需批准',
      icon: IconShieldExclamation,
    },
  },
  Antigravity: {
    default: { label: '默认', hint: '编辑文件和运行命令前按电脑上的权限规则询问', icon: IconHandStop },
    'accept-edits': { label: '自动允许编辑', hint: '允许直接修改工作区内的文件', icon: IconFilePencil },
    auto: { label: '自动批准', hint: '允许编辑和安全命令，不可逆操作前询问你', icon: IconShieldCheck },
    plan: { label: '方案模式', hint: '执行任务前先制定方案', icon: IconListDetails },
  },
}
const choices = computed(() =>
  props.mode.options.map((choice) => {
    const detail = modes[props.agent][choice.value]
    return {
      value: choice.value,
      label: detail?.label || choice.name || choice.value,
      hint: detail?.hint || choice.description,
      icon: detail?.icon || IconShield,
      full: props.agent === 'Codex' && choice.value === 'agent-full-access',
    }
  }),
)
const selected = computed(() => choices.value.find((choice) => choice.value === props.current))
const caption = computed(() =>
  selected.value?.full ? '完全访问' : selected.value?.label || props.current || '操作批准',
)

async function toggle() {
  open.value = !open.value
  if (!open.value) return
  await nextTick()
  const active = root.value?.querySelector<HTMLButtonElement>('.mode-option[aria-pressed="true"]')
  const target = active ?? root.value?.querySelector<HTMLButtonElement>('.mode-option')
  target?.focus()
}
defineExpose({ open: toggle })
function close() {
  open.value = false
  trigger.value?.focus()
}
function select(value: string) {
  if (props.disabled) return
  close()
  if (value !== props.current && choices.value.some((o) => o.value === value)) emit('select', value)
}
function help() {
  close()
  void invoke('open_approval_help', { agent: props.agent }).catch(notify)
}
function move(step: number) {
  const rows = root.value?.querySelectorAll<HTMLButtonElement>('.mode-option:enabled')
  if (!rows?.length) return
  const current = Array.from(rows).findIndex((button) => button === document.activeElement)
  rows[(current + step + rows.length) % rows.length].focus()
}
</script>

<template>
  <div ref="root" class="composer-picker">
    <button
      ref="trigger"
      class="picker-trigger"
      :class="{ full: selected?.full }"
      :aria-label="'操作批准，' + caption"
      :aria-expanded="open"
      aria-haspopup="dialog"
      title="操作批准"
      :disabled="disabled"
      @click="toggle"
    >
      <span class="cut">{{ caption }}</span>
    </button>
    <div v-if="open" class="picker-panel" role="dialog" aria-label="操作批准">
      <div class="approval-heading">
        <span>应如何批准 {{ agent }} 操作？</span>
        <button @click="help">了解更多</button>
      </div>
      <div class="modes" @keydown.down.prevent="move(1)" @keydown.up.prevent="move(-1)">
        <button
          v-for="choice in choices"
          :key="choice.value"
          class="mode-option"
          :class="{ full: choice.full }"
          :aria-pressed="choice.value === current"
          :disabled="disabled"
          @click="select(choice.value)"
        >
          <component :is="choice.icon" />
          <span class="description">
            <strong>{{ choice.label }}</strong>
            <small v-if="choice.hint">{{ choice.hint }}</small>
          </span>
          <IconCheck v-if="choice.value === current" />
        </button>
      </div>
    </div>
  </div>
</template>

<style scoped>
.picker-trigger {
  max-width: 145px;
  padding-inline: 8px;
}
.picker-panel {
  left: 0;
  width: min(326px, calc(100vw - 40px));
  padding: 7px;
}
.approval-heading {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 2px 8px 4px;
  font-size: 12px;
  color: var(--dim);
}
.approval-heading button {
  text-decoration: underline;
  text-underline-offset: 2px;
  padding: 3px 0;
}
.approval-heading button:hover {
  background: transparent;
  color: var(--text);
}
.modes {
  max-height: min(300px, 48vh);
  overflow: auto;
  overscroll-behavior: contain;
}
.mode-option {
  display: flex;
  width: 100%;
  min-height: 42px;
  padding: 5px 9px;
  gap: 7px;
  text-align: left;
  white-space: normal;
  outline-offset: -2px;
}
.description {
  flex: 1;
  min-width: 0;
  overflow-wrap: anywhere;
  line-height: 17px;
}
.description small {
  display: block;
  line-height: 15px;
  color: var(--second);
}
.full,
.full small {
  color: #a34018;
}
.dark .full,
.dark .full small {
  color: #ffc0a4;
}
</style>
