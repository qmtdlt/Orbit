<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue'
import {
  IconBolt,
  IconBoltFilled,
  IconCheck,
  IconChevronLeft,
  IconChevronRight,
  IconRotate,
} from '@tabler/icons-vue'
import type { SessionOption } from './session'
import type { Settings } from './drafts'
import { useComposerPicker } from './useComposerPicker'

const props = defineProps<{ options: SessionOption[]; pending: Settings; disabled: boolean }>()
const emit = defineEmits<{ select: [id: string, value: string] }>()
const page = ref<'settings' | 'models'>()
const { root, trigger } = useComposerPicker(
  () => !!page.value,
  () => (page.value = undefined),
  back,
)
const dragging = ref<string>()
const originalEffort = ref('')
const model = computed(() => props.options.find((o) => o.configId === 'model'))
const effort = computed(() => props.options.find((o) => o.configId === 'reasoning_effort'))
const speed = computed(() => props.options.find((o) => o.configId === 'fast-mode'))
const hasSettings = computed(() => !!(effort.value || speed.value))

function current(option?: SessionOption) {
  return option ? props.pending[option.configId] || option.currentValue : ''
}
function label(option?: SessionOption) {
  const value = current(option)
  return option?.options.find((o) => o.value === value)?.name || value
}
const names: Record<string, string> = {
  none: '无',
  minimal: '最低',
  low: '低',
  medium: '中',
  high: '高',
  xhigh: '极高',
  max: '最高',
}
const levels = computed(() => {
  const choices = effort.value?.options ?? []
  const order = Object.keys(names)
  if (!choices.every((o) => order.includes(o.value))) return choices
  return [...choices].sort((a, b) => order.indexOf(a.value) - order.indexOf(b.value))
})
const level = computed(() => dragging.value ?? current(effort.value))
const levelName = computed(
  () => names[level.value] || levels.value.find((o) => o.value === level.value)?.name || level.value,
)
const index = computed(() =>
  Math.max(
    0,
    levels.value.findIndex((o) => o.value === level.value),
  ),
)
const fast = computed(() => current(speed.value) === 'on')
const fastChoice = computed(() => speed.value?.options.find((o) => o.value === 'on'))
const toggleSpeed = computed(
  () =>
    fastChoice.value &&
    speed.value?.options.length === 2 &&
    speed.value.options.some((o) => o.value === 'off'),
)
const canReset = computed(
  () => originalEffort.value !== level.value && levels.value.some((o) => o.value === originalEffort.value),
)

function choose(option: SessionOption | undefined, value: string) {
  if (option && !props.disabled && value !== current(option) && option.options.some((o) => o.value === value))
    emit('select', option.configId, value)
}
function selectModel(value: string) {
  choose(model.value, value)
  back()
}
function commitLevel(event: Event) {
  const choice = levels.value[(event.target as HTMLInputElement).valueAsNumber]
  if (choice) choose(effort.value, choice.value)
  // Hold the thumb in place until the refreshed snapshot arrives.
  nextTick(() => {
    if (!props.disabled) dragging.value = undefined
  })
}
watch(
  () => props.disabled,
  (locked) => {
    if (!locked) dragging.value = undefined
  },
)
function open() {
  if (!model.value && !hasSettings.value) return
  originalEffort.value = current(effort.value)
  page.value = hasSettings.value ? 'settings' : 'models'
}
defineExpose({ open })
function back() {
  if (page.value === 'models' && hasSettings.value) page.value = 'settings'
  else {
    page.value = undefined
    trigger.value?.focus()
  }
}
watch(page, (value) => {
  dragging.value = undefined
  if (!value) return
  nextTick(() => {
    const panel = root.value?.querySelector<HTMLElement>('.picker-panel')
    const target =
      panel?.querySelector<HTMLElement>('[aria-current="true"], input:enabled') ??
      panel?.querySelector<HTMLElement>('button:enabled') ??
      panel
    target?.focus({ preventScroll: true })
    if (value === 'models') target?.scrollIntoView({ block: 'nearest' })
  })
})
watch(
  () => current(model.value),
  () => {
    dragging.value = undefined
    originalEffort.value = current(effort.value)
  },
)
watch([model, hasSettings], ([m, settings]) => {
  if (!m && !settings) page.value = undefined
  else if (page.value && !m) page.value = 'settings'
  else if (page.value && !settings) page.value = 'models'
})
</script>

<template>
  <div v-if="model || hasSettings" class="composer-picker" ref="root">
    <button
      ref="trigger"
      class="picker-trigger"
      :aria-expanded="!!page"
      aria-haspopup="dialog"
      title="模型与思考程度"
      :disabled="disabled"
      @click="page ? (page = undefined) : open()"
    >
      <IconBoltFilled v-if="fast" />
      <span v-if="model" class="cut">{{ label(model) }}</span>
      <span v-if="effort" class="level">{{ levelName }}</span>
      <span v-if="!model && !effort">{{ toggleSpeed ? (fast ? '快速' : '普通') : label(speed) }}</span>
    </button>
    <div v-if="page" class="picker-panel" role="dialog" aria-label="模型与思考程度" tabindex="-1">
      <template v-if="page === 'models' && model">
        <button class="list-heading" @click="back"><IconChevronLeft />选择模型</button>
        <div class="model-list">
          <button
            v-for="choice in model.options"
            :key="choice.value"
            :aria-current="current(model) === choice.value"
            :disabled="disabled"
            :title="choice.description || choice.name"
            @click="selectModel(choice.value)"
          >
            <span class="grow cut">
              {{ choice.value === 'default' ? '默认' : choice.name || choice.value }}
              <small v-if="choice.value === 'default'" class="cut">{{
                choice.description || choice.name
              }}</small>
            </span>
            <IconCheck v-if="current(model) === choice.value" />
          </button>
        </div>
      </template>
      <div v-else class="settings">
        <div class="heading">
          <div v-if="speed && toggleSpeed" class="speed">
            <button
              :aria-pressed="fast"
              aria-label="快速模式"
              :disabled="disabled"
              @click="choose(speed, fast ? 'off' : 'on')"
            >
              <IconBoltFilled v-if="fast" /><IconBolt v-else />
            </button>
            <div role="tooltip">
              快速模式
              <small>{{ fastChoice?.description || (fast ? '点击关闭' : '点击开启') }}</small>
            </div>
          </div>
          <button v-if="model" class="summary" :disabled="disabled" @click="page = 'models'">
            <strong v-if="effort">{{ levelName }}</strong>
            <span class="model-name">
              <span class="cut">{{ label(model) }}</span><IconChevronRight />
            </span>
          </button>
          <div v-else class="summary">
            <strong v-if="effort">{{ levelName }}</strong>
            <span v-else>快速模式</span>
          </div>
          <button
            v-if="effort && levels.length > 1"
            class="reset"
            title="恢复打开面板时的思考程度"
            :disabled="disabled || !canReset"
            @click="choose(effort, originalEffort)"
          >
            <IconRotate />
          </button>
        </div>
        <div
          v-if="levels.length > 1"
          class="slider"
          :style="{ '--progress': (index / (levels.length - 1)) * 100 + '%' }"
        >
          <div class="track">
            <div class="fill"></div>
            <i v-for="(item, i) in levels" :key="item.value" :class="{ filled: i < index }"></i>
          </div>
          <input
            type="range"
            min="0"
            :max="levels.length - 1"
            step="1"
            :value="index"
            aria-label="思考程度"
            :aria-valuetext="levelName"
            :disabled="disabled"
            @input="dragging = levels[($event.target as HTMLInputElement).valueAsNumber]?.value"
            @change="commitLevel"
            @pointercancel="dragging = undefined"
          />
        </div>
        <select
          v-if="speed && !toggleSpeed"
          aria-label="速度"
          :value="current(speed)"
          :disabled="disabled"
          @change="choose(speed, ($event.target as HTMLSelectElement).value)"
        >
          <option v-for="o in speed.options" :key="o.value" :value="o.value">{{ o.name }}</option>
        </select>
      </div>
    </div>
  </div>
</template>

<style scoped>
.picker-trigger {
  max-width: min(228px, 100%);
}
.level {
  color: var(--dim);
}
.picker-panel {
  --mint: #5eaaa3;
  right: 0;
  width: min(256px, calc(100vw - 32px));
}
.dark .picker-panel {
  --mint: #81bdb6;
}
.settings {
  padding: 9px 12px 10px;
}
.heading {
  display: grid;
  grid-template-columns: 26px minmax(0, 1fr) 26px;
  align-items: start;
  margin: 0 -5px;
}
.summary {
  grid-column: 2;
  justify-self: center;
  max-width: 100%;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 0;
  padding: 5px 10px;
  margin-block: -3px -5px;
}
.summary strong {
  font-size: 14px;
  line-height: 20px;
}
.model-name {
  display: flex;
  align-items: center;
  font-size: 12px;
  color: var(--second);
  gap: 1px;
  max-width: 100%;
  min-height: 20px;
}
.model-name svg {
  width: 11px;
  height: 11px;
}
.speed,
.reset {
  width: 26px;
  height: 26px;
  color: var(--second);
}
.speed {
  position: relative;
}
.speed button {
  width: 100%;
  height: 100%;
}
.speed button[aria-pressed='true'] {
  color: #317464;
}
.dark .speed button[aria-pressed='true'] {
  color: #d2eac5;
}
.speed [role='tooltip'] {
  display: none;
  position: absolute;
  bottom: calc(100% + 5px);
  left: -12px;
  padding: 6px 12px;
  border-radius: 10px;
  border: 1px solid var(--line);
  background: var(--surface);
  box-shadow: 0 4px 14px #0002;
  width: max-content;
  max-width: 220px;
  pointer-events: none;
}
.speed:is(:hover, :focus-within) [role='tooltip'],
.speed small {
  display: block;
}
.slider {
  margin-top: 10px;
  height: 32px;
  position: relative;
}
.track {
  position: absolute;
  inset: 4px 0;
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 0 12px;
  border-radius: 14px;
  overflow: hidden;
  background: var(--hover);
  box-shadow: inset 0 0 0 1px var(--hover);
}
.fill {
  position: absolute;
  inset: 0 14px;
  background: linear-gradient(to right, var(--mint) var(--progress), transparent var(--progress));
}
.fill::before {
  content: '';
  position: absolute;
  inset: 0 100% 0 -14px;
  background: var(--mint);
}
.track i {
  position: relative;
  border-radius: 50%;
  width: 4px;
  height: 4px;
  background: var(--dim);
  opacity: 0.55;
}
.track .filled {
  background: white;
}
.slider input {
  position: absolute;
  inset: 0;
  appearance: none;
  width: 100%;
  height: 100%;
  background: transparent;
  border-radius: 16px;
  cursor: pointer;
}
.slider input::-webkit-slider-thumb {
  appearance: none;
  width: 28px;
  height: 28px;
  background: white;
  border-radius: 50%;
  box-shadow: 0 1px 4px #0002;
}
.slider input:focus-visible {
  outline: none;
}
.slider input:is(:focus-visible, :active)::-webkit-slider-thumb {
  box-shadow: 0 0 0 2px var(--mint);
}
.list-heading {
  justify-content: flex-start;
  color: var(--second);
  gap: 4px;
  padding: 7px 10px;
  margin: 4px;
}
.model-list {
  padding: 0 6px 6px;
  max-height: min(284px, 52vh);
  overflow-y: auto;
  overscroll-behavior: contain;
}
.model-list button {
  width: 100%;
  padding: 5px 9px;
  height: auto;
  min-height: 29px;
}
.model-list button:focus-visible {
  background: var(--hover);
  outline-offset: -1px;
}
</style>
