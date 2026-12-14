<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import {
  IconBolt,
  IconBulb,
  IconCheck,
  IconClipboard,
  IconPaperclip,
  IconPlus,
  IconPuzzle,
  IconRefresh,
  IconSearch,
  IconSparkles,
  IconTargetArrow,
} from '@tabler/icons-vue'
import { api, type Tab } from './workspace'
import { useComposerPicker } from './useComposerPicker'

interface Entry {
  name: string
  description?: string
}
interface Catalog {
  plugins?: (Entry & { id: string; title: string })[]
  skills?: Entry[]
  pluginsUnavailable?: boolean
}

const props = defineProps<{
  tab: Tab
  lease?: string
  canListPlugins?: boolean
  canSetGoal?: boolean
  planMode?: boolean
  planLocked: boolean
  canLoadTools: boolean
  loadingTools: boolean
  disabled: boolean
}>()
type Action = 'files' | 'goal' | 'plan' | 'prompts' | 'clipboard'
const emit = defineEmits<{
  (event: Action | 'tools'): void
  (event: 'insert', text: string): void
}>()
const open = ref(false)
const { root, trigger } = useComposerPicker(
  () => open.value,
  () => (open.value = false),
  close,
)
const menu = ref<HTMLElement>()
const catalog = ref<Catalog>()
const query = ref('')
const issue = ref('')
const loading = ref(false)
const pluginLease = computed(() => (props.canListPlugins ? props.lease : undefined))

function close() {
  open.value = false
  trigger.value?.focus()
}
function run(action: Action) {
  close()
  emit(action)
}
function insert(reference: string) {
  close()
  emit('insert', reference)
}
function move(event: KeyboardEvent) {
  if (event.isComposing || event.keyCode === 229) return
  const step = event.key === 'ArrowDown' ? 1 : -1
  const rows = menu.value?.querySelectorAll<HTMLButtonElement>('button:enabled')
  if (!rows?.length) return
  event.preventDefault()
  const index = Array.from(rows).findIndex((button) => button === document.activeElement)
  const start = step > 0 ? 0 : rows.length - 1
  rows[index < 0 ? start : (index + step + rows.length) % rows.length].focus()
}

watch(
  menu,
  (panel, _, cleanup) => {
    if (!panel) return
    const composer = panel.offsetParent
    if (!composer) return
    const resize = () => {
      const room = composer.getBoundingClientRect().top - 16
      panel.style.maxHeight = Math.max(80, Math.min(320, room)) + 'px'
    }
    resize()
    const observer = new ResizeObserver(resize)
    observer.observe(composer)
    window.addEventListener('resize', resize)
    cleanup(() => {
      observer.disconnect()
      window.removeEventListener('resize', resize)
    })
    panel.querySelector('button')?.focus({ preventScroll: true })
  },
  { flush: 'post' },
)
watch(
  () => props.disabled,
  (disabled) => {
    if (disabled) open.value = false
  },
)

let requestId = 0
let lastRead = 0
async function fetchPlugins() {
  const lease = pluginLease.value
  if (!lease || loading.value) return
  const id = ++requestId
  loading.value = true
  issue.value = ''
  try {
    const result = await api<Catalog>(props.tab.host, 'sessions/' + props.tab.session.id + '/plugins', {
      lease,
    })
    if (id !== requestId) return
    catalog.value = result
    lastRead = Date.now()
  } catch (e) {
    if (id !== requestId) return
    catalog.value = undefined
    issue.value = String(e)
  } finally {
    if (id === requestId) loading.value = false
  }
}
watch(pluginLease, () => {
  requestId++
  query.value = ''
  catalog.value = undefined
  issue.value = ''
  loading.value = false
})
watch([open, pluginLease], ([shown, lease]) => {
  if (!shown) query.value = ''
  // Core starts a Codex process to list plugins. Reuse recent results for repeated opens.
  if (shown && lease && (!catalog.value || Date.now() - lastRead > 30000)) void fetchPlugins()
})

const filter = computed(() => query.value.trim().toLowerCase())
const groups = computed(() => {
  const plugins = (catalog.value?.plugins || []).map((p) => ({
    ...p,
    label: p.title || p.name,
    reference: '[$' + p.name + '](plugin://' + p.id + ')',
  }))
  const skills = (catalog.value?.skills || []).map((s) => ({
    ...s,
    label: s.name,
    reference: '$' + s.name,
  }))
  return [
    { title: '插件', icon: IconPuzzle, rows: plugins },
    { title: '技能', icon: IconSparkles, rows: skills },
  ]
    .map((group) => ({
      ...group,
      rows: group.rows.filter((row) =>
        [row.label, row.name, row.description].join(' ').toLowerCase().includes(filter.value),
      ),
    }))
    .filter((group) => group.rows.length)
})
</script>

<template>
  <div ref="root" class="add-picker">
    <button
      ref="trigger"
      class="icon plus"
      title="添加"
      aria-label="添加"
      aria-haspopup="dialog"
      :aria-expanded="open"
      :disabled="disabled"
      @click="open = !open"
    >
      <IconPlus />
    </button>
    <div
      v-if="open"
      ref="menu"
      class="picker-panel"
      role="dialog"
      aria-label="添加"
      @keydown.down="move"
      @keydown.up="move"
    >
      <div class="menu-heading">
        <span>添加</span>
        <label v-if="pluginLease" class="search">
          <IconSearch />
          <input v-model="query" type="search" placeholder="搜索插件和技能" aria-label="搜索插件和技能" />
        </label>
      </div>
      <template v-if="!filter">
        <button @click="run('files')"><IconPaperclip />文件和图片</button>
        <button @click="run('clipboard')"><IconClipboard />共享剪贴板</button>
        <button v-if="canSetGoal" @click="run('goal')">
          <IconTargetArrow />目标<small class="cut">设置要持续追求的目标</small>
        </button>
        <button v-if="planMode != null" :disabled="planLocked" :aria-pressed="planMode" @click="run('plan')">
          <IconBulb />计划模式<small class="grow cut">{{ planMode ? '退出计划模式' : '开启计划模式' }}</small>
          <IconCheck v-if="planMode" />
        </button>
        <button @click="run('prompts')">
          <IconBolt />快捷提示词<small class="cut">插入或管理常用提示词</small>
        </button>
        <button v-if="canLoadTools" :disabled="loadingTools" @click="emit('tools')">
          <IconPuzzle />更多工具<small class="cut">插件、技能、目标和计划模式</small>
        </button>
      </template>
      <template v-if="pluginLease">
        <small v-if="loading && !catalog" class="status">正在读取插件和技能…</small>
        <button v-else-if="issue || catalog?.pluginsUnavailable" :disabled="loading" @click="fetchPlugins">
          <IconRefresh /><span class="cut" :title="issue">{{ issue || '插件暂不可用' }}</span
          >重试
        </button>
        <small v-else-if="!groups.length" class="status">{{
          filter ? '没有匹配项' : '暂无可用插件和技能'
        }}</small>
        <div v-for="group in groups" :key="group.title" class="group-list">
          <div class="menu-heading">{{ group.title }}</div>
          <button
            v-for="row in group.rows"
            :key="row.reference"
            :title="row.description || row.label"
            @click="insert(row.reference)"
          >
            <component :is="group.icon" />
            <span class="cut entry-name">{{ row.label }}</span>
            <small v-if="row.description" class="cut">{{ row.description }}</small>
          </button>
        </div>
      </template>
    </div>
  </div>
</template>

<style scoped>
.add-picker {
  position: relative;
  display: flex;
  flex: none;
  font-size: 13px;
}
.picker-panel {
  left: -1px;
  right: auto;
  width: min(340px, calc(100vw - 32px));
  bottom: calc(100% + 7px);
  max-height: 320px;
  overflow-y: auto;
  overscroll-behavior: contain;
  padding: 6px 7px 8px;
  user-select: none;
}
.menu-heading {
  display: flex;
  justify-content: space-between;
  align-items: center;
  padding-inline: 8px;
  height: 28px;
  color: var(--dim);
  font-weight: 500;
}
.group-list {
  margin-top: 5px;
}
.picker-panel button {
  display: flex;
  width: 100%;
  height: 30px;
  border-radius: 9px;
  padding: 0 8px;
  justify-content: flex-start;
  outline-offset: -2px;
  gap: 6px;
}
.picker-panel button:focus-visible {
  background: var(--hover);
}
.picker-panel svg {
  width: 15px;
  height: 15px;
  color: var(--second);
}
.picker-panel button[aria-pressed='true'] svg {
  color: var(--purple);
}
.entry-name {
  flex: none;
  max-width: 65%;
}
.picker-panel small {
  font-size: 12.5px;
}
.status {
  display: block;
  padding: 9px 8px;
}
.search {
  display: flex;
  align-items: center;
  gap: 4px;
  border-radius: 9px;
  padding: 2px 6px;
}
.search:focus-within,
.search:hover {
  background: var(--hover);
}
.search input {
  width: 125px;
  font-size: 12px;
  outline: none;
}
.search input::placeholder {
  color: var(--dim);
}
</style>
