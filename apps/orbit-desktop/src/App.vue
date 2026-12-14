<script setup lang="ts">
import { ref, computed, watch, nextTick, onMounted, onBeforeUnmount } from 'vue'
import {
  IconLayoutSidebar,
  IconLayoutSidebarRight,
  IconTerminal2,
  IconClipboard,
  IconBrandWindowsFilled,
  IconBrandAppleFilled,
  IconDevices,
  IconHome,
  IconSearch,
  IconEdit,
  IconX,
  IconPlus,
  IconFolder,
  IconFolderPlus,
  IconFolderMinus,
  IconSettings,
  IconMoon,
  IconSun,
  IconRefresh,
  IconDots,
} from '@tabler/icons-vue'
import { getCurrent, onOpenUrl } from '@tauri-apps/plugin-deep-link'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { confirmAction, question } from './confirm'
import { followClosed } from './activity'
import { subscribe } from './preferences'
import { flush } from './store'
import { backgroundSync, reorderHosts } from './space'
import { startClipboard, remoteItem, clipProblem } from './clipboard'
import ClipboardPanel from './ClipboardPanel.vue'
import FolderPicker from './FolderPicker.vue'
import Chat from './Chat.vue'
import Inspector from './Inspector.vue'
import Modal from './Modal.vue'
import DevicesDialog from './DevicesDialog.vue'
import DeviceProjects from './DeviceProjects.vue'
import ConversationRow from './ConversationRow.vue'
import mark from './assets/orbit.png'
import linux from './assets/linux.svg'
import {
  hosts,
  restoreLibrary,
  quickResume,
  isPinned,
  setPinned,
  archiveBlockReason,
  supportsArchive,
  cacheLibrary,
  visit,
  indicators,
  notify,
  agent,
  agents,
  icons,
  folder,
  refresh,
  places,
  conversations,
  active,
  tabs,
  selection,
  openChat,
  newChat,
  closeChat,
  finishClosingChats,
  notice,
  panel,
  openShell,
  api,
  type Place,
  type Project,
  type Host,
  type Tab,
  type Agent,
} from './workspace'

const mac = document.documentElement.dataset.os === 'mac'
const clipboardOpen = ref(false)
const dark = ref(
  localStorage.theme ? localStorage.theme === 'dark' : matchMedia('(prefers-color-scheme:dark)').matches,
)
watch(dark, (value) => document.documentElement.classList.toggle('dark', value), { immediate: true })
function theme() {
  dark.value = !dark.value
  localStorage.theme = dark.value ? 'dark' : 'light'
}
const compact = matchMedia('(max-width: 800px)')
const fold = ref(compact.matches)
const sidebarQuery = ref('')
const selectedHostId = ref<string>(hosts.value[0]?.id || '')
const selectedHost = computed(() => hosts.value.find((h) => h.id === selectedHostId.value) ?? hosts.value[0])
const agentFilter = ref<Agent>('Codex')
const activeProvider = computed<Agent>(() => {
  const list = selectedHost.value ? agents(selectedHost.value) : []
  return list.includes(agentFilter.value) ? agentFilter.value : list[0] || 'Codex'
})
const addedProjectId = ref<string | undefined>(undefined)
const hasRemoteHost = computed(() => hosts.value.some((h) => !h.local))
const hasAntigravityHost = computed(() => hosts.value.some((h) => agents(h).includes('Antigravity')))
watch(
  () => hosts.value.map((h) => h.id),
  (ids) => {
    if (devicePress) cancelDevicePress()
    if (!ids.length) {
      selectedHostId.value = ''
    } else if (!ids.includes(selectedHostId.value)) {
      selectedHostId.value = ids[0]
    }
  },
)
function selectHost(h: Host) {
  if (selectedHostId.value !== h.id) {
    selectedHostId.value = h.id
    addedProjectId.value = undefined
    const list = agents(h)
    if (!list.includes(agentFilter.value)) {
      agentFilter.value = list[0] || 'Codex'
    }
  }
}
function selectDeviceAgent(h: Host, a: Agent) {
  if (selectedHostId.value !== h.id) {
    selectedHostId.value = h.id
    addedProjectId.value = undefined
  }
  agentFilter.value = a
}
const deviceListEl = ref<HTMLElement>()
const deviceDragThreshold = 4
const deviceDrag = ref<{ from: number; to: number; offset: number; step: number }>()
let devicePress: {
  pointerId: number
  handle: HTMLElement
  startY: number
  scrollTop: number
  index: number
  ids: string[]
  layout?: { tops: number[]; step: number }
} | undefined
let suppressDeviceClick = false

function startDevicePress(e: PointerEvent, index: number) {
  if (e.button !== 0 || !e.isPrimary || devicePress) return
  suppressDeviceClick = false
  const list = deviceListEl.value
  const target = e.target as Element
  if (!list || hosts.value.length < 2 || target.closest('.device-actions button')) return
  // Capture on the button itself so a press without movement still selects the device.
  const handle = target.closest<HTMLElement>('.device-main') ?? (e.currentTarget as HTMLElement)
  handle.setPointerCapture(e.pointerId)
  devicePress = {
    pointerId: e.pointerId,
    handle,
    startY: e.clientY,
    scrollTop: list.scrollTop,
    index,
    ids: hosts.value.map((h) => h.id),
  }
}

function onDevicePointerMove(e: PointerEvent) {
  const press = devicePress
  const list = deviceListEl.value
  if (!press || press.pointerId !== e.pointerId || !list) return
  const dy = e.clientY - press.startY
  if (!deviceDrag.value && Math.abs(dy) < deviceDragThreshold) return
  suppressDeviceClick = true

  const from = press.index
  if (!press.layout) {
    // Measure once, before the preview moves. A device's error message travels with its row.
    const rows = Array.from(list.querySelectorAll<HTMLElement>('.device-item'))
    if (rows.length !== press.ids.length || !rows[from]) return cancelDevicePress()
    const height = rows[from].offsetHeight
    const tops = rows.map((row, i) => row.offsetTop + (i > from ? row.offsetHeight - height : 0))
    press.layout = { tops, step: height + parseFloat(getComputedStyle(list).rowGap) }
  }
  const { tops, step } = press.layout
  const y = tops[from] + dy + list.scrollTop - press.scrollTop
  const top = Math.max(tops[0], Math.min(y, tops[tops.length - 1]))
  const to = tops.reduce(
    (best, slot, i) => (Math.abs(slot - top) < Math.abs(tops[best] - top) ? i : best),
    from,
  )
  deviceDrag.value = { from, to, offset: top - tops[from], step }
}

function devicePosition(index: number) {
  const drag = deviceDrag.value
  if (!drag) return
  let offset = 0
  if (index === drag.from) offset = drag.offset
  else if (index > drag.from && index <= drag.to) offset = -drag.step
  else if (index < drag.from && index >= drag.to) offset = drag.step
  if (offset) return { transform: `translateY(${offset}px)` }
}

function cancelDevicePress() {
  const press = devicePress
  devicePress = undefined
  deviceDrag.value = undefined
  if (press?.handle.hasPointerCapture(press.pointerId)) press.handle.releasePointerCapture(press.pointerId)
}

function interruptDevicePointer(e: PointerEvent) {
  if (devicePress?.pointerId === e.pointerId) cancelDevicePress()
}

function endDevicePointer(e: PointerEvent) {
  if (devicePress?.pointerId !== e.pointerId) return
  const { ids } = devicePress
  onDevicePointerMove(e)
  const drag = deviceDrag.value
  cancelDevicePress()
  if (!drag || drag.from === drag.to) return
  const [moved] = ids.splice(drag.from, 1)
  ids.splice(drag.to, 0, moved)
  reorderHosts(ids)
}

function blockDraggedClick(e: MouseEvent) {
  if (!suppressDeviceClick || e.detail === 0) return
  e.preventDefault()
  e.stopPropagation()
}

function openGlobalSearch(initial = '') {
  browse('search')
  if (initial) query.value = initial
}
const modal = ref<'' | 'devices' | 'pair' | 'new' | 'search' | 'project' | 'actions' | 'add'>('')
const fromDevice = ref(false)
const projectPath = ref('')
const target = ref<Host>(),
  provider = ref<Agent>(),
  place = ref<Place>(),
  query = ref(''),
  issue = ref(''),
  progress = ref('')
const busy = computed(() => !!progress.value)
const archivingKey = ref<string>()
const selected = ref<Tab>()
const incoming = ref(''),
  accept = ref(false)
function acceptLink(url = '') {
  if (busy.value) return notify('请在操作完成后粘贴邀请链接')
  device()
  incoming.value = url
  accept.value = true
}
function urls(list: string[]) {
  const url = list.find((s) => /^orbit:\/\/workspace\/(invite|join|accept)#/.test(s))
  if (url) acceptLink(url)
}
function device(h?: Host, add = false) {
  incoming.value = ''
  accept.value = false
  target.value = h
  modal.value = add ? 'pair' : 'devices'
}
function shell(h?: Host) {
  if (compact.matches) fold.value = true
  if (h && !h.user) device(h)
  else openShell(h)
}
function browse(kind: 'new' | 'search') {
  if (!hosts.value.length) {
    device(undefined, true)
    return
  }
  target.value = undefined
  provider.value = undefined
  query.value = ''
  place.value = undefined
  issue.value = ''
  modal.value = kind
}
function showProject(p: Place) {
  visit(p)
  place.value = p
  target.value = p.host
  provider.value = agent(p.project)
  query.value = ''
  issue.value = ''
  modal.value = 'project'
}
function actions(t: Tab) {
  selected.value = t
  issue.value = ''
  modal.value = 'actions'
}
function togglePin(t: Tab) {
  setPinned(t, !isPinned(t))
  modal.value = ''
}
function canClose(chats: Tab[]) {
  if (!chats.some((t) => !t.session.id && t.creation?.hasDraft)) return true
  return confirmAction('放弃未保存的草稿？', '新会话尚未创建成功，关闭后会丢失其中的文字和附件。', '放弃草稿')
}
async function closeSelectedChat(chat: Tab) {
  if (!(await canClose([chat]))) return
  closeChat(chat.key)
  modal.value = ''
}
const heading = computed(() => {
  switch (modal.value) {
    case 'search':
      return '搜索项目和对话'
    case 'new':
      return '新建对话 · 选择项目'
    case 'project':
      return place.value ? folder(place.value.project) : ''
    case 'add':
      return '添加项目'
    case 'actions':
      return selected.value?.session.title || '对话'
    default:
      return [target.value?.name, provider.value].filter(Boolean).join(' · ')
  }
})
const modalBadge = computed(() => {
  if (modal.value === 'add' && fromDevice.value) return target.value?.name
  return modal.value === 'project' && place.value
    ? `${place.value.host.name} · ${agent(place.value.project)}`
    : ''
})
function match(p: Place, title = '') {
  return (
    (!target.value || p.host.id === target.value.id) &&
    (!provider.value || provider.value === agent(p.project)) &&
    (!place.value || place.value.project.id === p.project.id) &&
    [title, p.host.name, p.project.path, folder(p.project), agent(p.project)]
      .join(' ')
      .toLowerCase()
      .includes(query.value.trim().toLowerCase())
  )
}
const showPlaces = computed(() => places.value.filter((p) => match(p)))
const showChats = computed(() => conversations.value.filter((t) => match(t, t.session.title)))
const unavailable = computed(() =>
  target.value?.unavailableAgents?.filter((a) => !provider.value || a === provider.value).join('、'),
)
function goHome() {
  selection.value = ''
  sidebarQuery.value = ''
  panel.value = ''
  if (compact.matches) fold.value = true
}
function showChat() {
  modal.value = ''
  if (compact.matches) fold.value = true
  if (innerWidth <= 1050) panel.value = ''
}
function choose(t: Tab) {
  selectedHostId.value = t.host.id
  agentFilter.value = agent(t.project)
  openChat(t)
  showChat()
}
function create(p: Place) {
  if (busy.value) return
  selectedHostId.value = p.host.id
  agentFilter.value = agent(p.project)
  sidebarQuery.value = ''
  issue.value = ''
  newChat(p)
  showChat()
}
function adding(h?: Host) {
  if (h) selectHost(h)
  fromDevice.value = !!h
  addedProjectId.value = undefined
  target.value = h ?? selectedHost.value
  provider.value = activeProvider.value
  projectPath.value = ''
  modal.value = 'add'
  issue.value = ''
}
function changeProjectHost() {
  provider.value = 'Codex'
  projectPath.value = ''
  issue.value = ''
}
watch([projectPath, provider], () => {
  if (modal.value === 'add') issue.value = ''
})
async function addProject(startChat: boolean) {
  const h = target.value
  if (!h || !projectPath.value || busy.value) return
  progress.value = '正在添加项目…'
  issue.value = ''
  let saved: Place
  try {
    const project = await api<Project>(h, 'projects', { agent: provider.value, path: projectPath.value })
    if (!h.projects.some((p) => p.id === project.id)) h.projects = [project, ...h.projects]
    cacheLibrary(h)
    saved = { host: h, project }
    visit(saved)
    selectedHostId.value = h.id
    agentFilter.value = agent(project)
    addedProjectId.value = project.id
    sidebarQuery.value = ''
    fold.value = false
    modal.value = ''
  } catch (e) {
    issue.value = e instanceof Error ? e.message : String(e)
    return
  } finally {
    progress.value = ''
  }
  if (startChat) create(saved)
  void refresh(h)
}
async function removeItem(p: Place, chat?: Tab) {
  if (busy.value) return
  const h = p.host
  if (!chat) {
    const confirmed = await confirmAction(
      '从项目列表移除？',
      h.name +
        ' · ' +
        p.project.path +
        '。所有客户端都会隐藏该项目。文件和历史保留，重新添加相同目录即可恢复。',
      '移除',
    )
    if (!confirmed) return
  }
  progress.value = chat ? '正在归档对话…' : '正在移除项目…'
  issue.value = ''
  try {
    if (chat) {
      const blocked = archiveBlockReason(chat)
      if (blocked) throw Error(blocked)
      archivingKey.value = chat.key
    }
    const result = await api(
      h,
      chat ? 'sessions/' + chat.session.id + '/archive' : 'projects/' + p.project.id + '/remove',
      {},
    )
    if (chat && result !== true) throw Error('电脑未确认归档，请刷新后重试。')
    for (const t of [...tabs.value])
      if (chat ? chat.key === t.key : t.host.id === h.id && t.project.id === p.project.id) closeChat(t.key)
    if (chat) {
      setPinned(chat, false)
      delete indicators[chat.key]
    } else {
      for (const s of h.sessions) if (s.projectId === p.project.id) delete indicators[h.id + '/' + s.id]
    }
    if (!chat) h.projects = h.projects.filter((v) => v.id !== p.project.id)
    h.sessions = h.sessions.filter((s) => (chat ? s.id !== chat.session.id : s.projectId !== p.project.id))
    cacheLibrary(h)
    modal.value = ''
    void refresh(h)
  } catch (e) {
    issue.value = String(e)
    if (!modal.value) notify(issue.value)
  } finally {
    archivingKey.value = undefined
    progress.value = ''
  }
}
const togglePanel = () => (panel.value = panel.value ? '' : 'diff')
function resize(start: PointerEvent, side: 'left' | 'right') {
  const grip = start.currentTarget as HTMLElement
  grip.setPointerCapture(start.pointerId)
  document.body.style.userSelect = 'none'
  grip.onpointermove = (e) => {
    const width =
      side === 'left'
        ? Math.min(390, innerWidth * 0.36, Math.max(254, e.clientX))
        : Math.max(320, Math.min(680, innerWidth - e.clientX))
    document.documentElement.style.setProperty('--' + side, width + 'px')
  }
  grip.onlostpointercapture = () => {
    grip.onpointermove = null
    document.body.style.userSelect = ''
  }
}
function shortcut(e: KeyboardEvent) {
  if (e.key === 'Escape' && devicePress) {
    e.preventDefault()
    suppressDeviceClick = true
    cancelDevicePress()
    return
  }
  if (e.isComposing || document.querySelector('dialog[open]')) return
  if (e.key === 'Escape' && !e.defaultPrevented && !(e.target as HTMLElement).closest('.xterm')) {
    panel.value = ''
    return
  }
  if (!(mac ? e.metaKey : e.ctrlKey) || e.altKey) return
  const key = e.key.toLowerCase()
  if (!['k', 'n', ',', '\\', 'w'].includes(key)) return
  e.preventDefault()
  if (key === 'k') browse('search')
  if (key === 'n') browse('new')
  if (key === ',') device()
  if (key === '\\') fold.value = !fold.value
  if (key === 'w' && active.value) void closeSelectedChat(active.value)
}
function sync() {
  if (!document.hidden) {
    backgroundSync()
    hosts.value.forEach((h) => void refresh(h))
  }
}
function fit() {
  fold.value = compact.matches
}
let timer: number, activityTimer: number
let unlisten: (() => void)[] = []
onMounted(() => {
  unlisten.push(startClipboard())
  subscribe()
  activityTimer = window.setInterval(followClosed, 6000)
  void restoreLibrary().then(sync)
  void onOpenUrl(urls)
    .then((f) => unlisten.push(f))
    .catch(notify)
  void getCurrent()
    .then((v) => urls(v || []))
    .catch(notify)
  void getCurrentWindow()
    .onCloseRequested(async (e) => {
      e.preventDefault()
      if (!(await canClose(tabs.value))) return
      try {
        await flush()
        await finishClosingChats()
        await getCurrentWindow().destroy()
      } catch (err) {
        notify(err)
      }
    })
    .then((f) => unlisten.push(f))
    .catch(notify)
  timer = window.setInterval(sync, 60000)
  compact.addEventListener('change', fit)
  window.addEventListener('keydown', shortcut)
  window.addEventListener('blur', cancelDevicePress)
  window.addEventListener('online', sync)
  document.addEventListener('visibilitychange', sync)
})
onBeforeUnmount(() => {
  window.removeEventListener('blur', cancelDevicePress)
  cancelDevicePress()
  unlisten.forEach((f) => f())
  clearInterval(timer)
  clearInterval(activityTimer)
  compact.removeEventListener('change', fit)
  window.removeEventListener('keydown', shortcut)
  window.removeEventListener('online', sync)
  document.removeEventListener('visibilitychange', sync)
})
watch(
  () => hosts.value.filter((h) => h.revoked),
  (revoked) => {
    for (const t of [...tabs.value]) if (revoked.includes(t.host)) closeChat(t.key)
  },
)
const toastEl = ref<HTMLElement>()
watch(
  notice,
  async (value) => {
    await nextTick()
    const el = toastEl.value as (HTMLElement & { showPopover?: () => void }) | undefined
    if (!el || !value) return
    try {
      el.showPopover?.()
    } catch {
      /* Ignore when popover is already open. */
    }
  },
  { immediate: true },
)
</script>
<template>
  <div id="workspace" :class="{ fold }">
    <header data-tauri-drag-region>
      <div class="row" id="titleLeft" data-tauri-drag-region>
        <button class="icon" title="切换侧边栏" @click="fold = !fold"><IconLayoutSidebar /></button>
      </div>
      <div id="top" class="row grow" data-tauri-drag-region>
        <template v-if="active">
          <button class="crumb row" @click="showProject(active)">
            <IconFolder /><span class="cut">{{ folder(active.project) }}</span
            ><span class="sep">/</span>
          </button>
          <h1 class="cut">{{ active.session.title }}</h1>
          <button class="icon" title="对话操作" @click="actions(active)"><IconDots /></button>
        </template>
        <div class="grow" data-tauri-drag-region></div>
        <button
          class="icon"
          :class="{ active: remoteItem && !clipProblem }"
          title="共享剪贴板"
          aria-label="共享剪贴板"
          @click="clipboardOpen = true"
        >
          <IconClipboard />
        </button>
        <button class="icon term" title="打开本地终端" @click="shell()">
          <IconTerminal2 /><span>本地终端</span>
        </button>
        <button
          class="icon"
          :class="{ active: panel }"
          :title="panel ? '隐藏右侧面板' : '打开右侧面板（Git 更改、预览和终端）'"
          :aria-expanded="!!panel"
          aria-controls="panel"
          @click="togglePanel"
        >
          <IconLayoutSidebarRight />
        </button>
      </div>
    </header>
    <ClipboardPanel v-if="clipboardOpen" @close="clipboardOpen = false" />
    <aside>
      <div class="sidebar-search row">
        <button
          type="button"
          class="icon"
          :class="{ active: !active }"
          :aria-current="!active ? 'page' : undefined"
          title="返回首页"
          aria-label="返回首页"
          @click="goHome"
        >
          <IconHome />
        </button>
        <div class="search-field grow">
          <IconSearch />
          <input
            type="search"
            v-model="sidebarQuery"
            aria-label="搜索项目和对话"
            placeholder="搜索项目和对话…"
          />
          <button
            v-if="sidebarQuery"
            type="button"
            class="clear-search"
            aria-label="清除搜索"
            @click="sidebarQuery = ''"
          >
            <IconX />
          </button>
          <button
            v-else
            type="button"
            class="kbd-btn"
            title="全局搜索"
            @click="openGlobalSearch()"
          >
            <kbd>{{ mac ? '⌘K' : 'Ctrl K' }}</kbd>
          </button>
        </div>
      </div>
      <div class="sidebar-top">
        <div class="row groupTitle">
          <span>我的设备</span>
          <button class="icon" title="添加电脑" aria-label="添加电脑" @click="device(undefined, true)">
            <IconPlus />
          </button>
        </div>
        <div
          ref="deviceListEl"
          class="device-list"
          :class="{ sortable: hosts.length > 1, reordering: deviceDrag }"
          @pointermove="onDevicePointerMove"
          @pointerup="endDevicePointer"
          @pointercancel="interruptDevicePointer"
          @lostpointercapture="interruptDevicePointer"
          @dragstart.prevent
        >
          <div
            v-for="(h, index) in hosts"
            :key="h.id"
            class="device-item"
            :class="{ dragging: deviceDrag?.from === index }"
            :style="devicePosition(index)"
          >
            <div
              class="nav-row device-row"
              :class="{ active: selectedHost?.id === h.id }"
              @pointerdown="startDevicePress($event, index)"
              @click.capture="blockDraggedClick"
            >
              <button
                class="grow device-main"
                :aria-current="selectedHost?.id === h.id ? 'page' : undefined"
                @click="selectHost(h)"
              >
                <IconBrandWindowsFilled v-if="h.os === 'windows'" class="os windows" />
                <IconBrandAppleFilled v-else-if="h.os === 'darwin'" class="os" />
                <img v-else-if="h.os === 'linux'" :src="linux" class="os" alt="Linux" draggable="false" />
                <IconDevices v-else class="os" />
                <span class="device-meta grow">
                  <span class="device-name-text cut">{{ h.name }}</span>
                  <small class="device-route">
                    <i class="dot" :class="{ offline: !h.route }"></i>
                    <span class="cut">{{
                      h.workspaceLabel?.pending !== undefined
                        ? '待同步'
                        : h.route || (h.loading ? '连接中' : '离线')
                    }}</span>
                  </small>
                </span>
              </button>
              <div class="device-actions">
                <button
                  v-for="a in agents(h)"
                  :key="a"
                  class="icon mini device-agent"
                  :class="{ on: selectedHost?.id === h.id && activeProvider === a }"
                  :title="h.name + ' · ' + a"
                  :aria-label="h.name + ' · ' + a"
                  :aria-pressed="selectedHost?.id === h.id && activeProvider === a"
                  @click="selectDeviceAgent(h, a)"
                >
                  <img :src="icons[a]" :alt="a" />
                </button>
                <span
                  v-if="hasAntigravityHost && !agents(h).includes('Antigravity')"
                  class="mini-slot"
                  aria-hidden="true"
                ></span>
                <button
                  class="icon mini"
                  :title="h.name + ' · 添加项目'"
                  :aria-label="h.name + ' · 添加项目'"
                  :disabled="busy"
                  @click="adding(h)"
                >
                  <IconFolderPlus />
                </button>
                <button
                  v-if="!h.local"
                  class="icon mini"
                  :aria-label="h.name + '，SSH 终端'"
                  :title="'SSH 连接到 ' + h.name"
                  @click="shell(h)"
                >
                  <IconTerminal2 />
                </button>
                <span v-else-if="hasRemoteHost" class="mini-slot" aria-hidden="true"></span>
                <button
                  class="icon mini device-gear"
                  :aria-label="h.name + '，电脑设置'"
                  title="电脑设置"
                  @click="device(h)"
                >
                  <IconSettings />
                </button>
              </div>
            </div>
            <button
              v-if="h.error"
              class="device-error"
              :title="h.error"
              @click="h.revoked ? device(h) : refresh(h)"
            >
              {{ h.error }}
            </button>
          </div>
          <button v-if="!hosts.length" class="nav-row add-first" @click="device(undefined, true)">
            <IconPlus class="nav-icon" /><span>添加第一台电脑</span>
          </button>
        </div>
      </div>
      <div class="sidebar-body">
        <DeviceProjects
          v-if="selectedHost"
          :key="selectedHost.id"
          :host="selectedHost"
          :provider="activeProvider"
          :query="sidebarQuery"
          :added-id="addedProjectId"
          :archiving-key="archivingKey"
          :busy="busy"
          @global-search="openGlobalSearch(sidebarQuery)"
          @details="showProject"
          @create="create"
          @open="choose"
          @actions="actions"
          @archive="removeItem($event, $event)"
        />
      </div>
      <div class="row footer">
        <button class="navbutton" @click="device()"><IconSettings />设置</button>
        <div class="grow"></div>
        <button class="icon" title="刷新设备" @click="sync"><IconRefresh /></button>
        <button class="icon" title="切换外观" @click="theme">
          <IconSun v-if="dark" /><IconMoon v-else />
        </button>
      </div>
      <div class="grip" id="leftGrip" @pointerdown="resize($event, 'left')"></div>
    </aside>
    <div id="scrim" @click="fold = true"></div>
    <div id="space" :class="{ split: panel }">
      <main>
        <Chat
          v-for="t in tabs"
          :key="t.creation?.editorId ?? t.key"
          :tab="t"
          :visible="selection === t.key"
          @show-project="showProject(t)"
        />
        <div class="empty start" v-if="!active">
          <div class="start-hero">
            <div class="start-title">
              <img :src="mark" class="mark" alt="Orbit" />
              <h2>{{ hosts.length ? '准备开始工作？' : '连接你的电脑' }}</h2>
            </div>
            <p>
              {{
                hosts.length
                  ? '选择一个项目开启新会话，或继续最近的对话'
                  : '配对 Orbit Core，访问电脑上的 Codex 和 Antigravity'
              }}
            </p>
            <div class="start-actions">
              <button class="start-btn start-primary" @click="browse('new')">
                <IconEdit v-if="hosts.length" /><IconPlus v-else />
                <span>{{ hosts.length ? '新建对话' : '添加电脑' }}</span>
                <kbd v-if="hosts.length">{{ mac ? '⌘N' : 'Ctrl N' }}</kbd>
              </button>
              <button v-if="hosts.length" class="start-btn" @click="browse('search')">
                <IconSearch />
                <span>搜索对话</span>
                <kbd>{{ mac ? '⌘K' : 'Ctrl K' }}</kbd>
              </button>
              <button v-else class="start-btn" @click="acceptLink()">
                <span>接受邀请</span>
              </button>
            </div>
          </div>
          <div v-if="hosts.length && quickResume.length" class="start-recent">
            <div class="start-recent-head">快速继续</div>
            <div class="start-recent-list">
              <ConversationRow
                v-for="t in quickResume"
                :key="t.key"
                :chat="t"
                layout="home"
                :busy="busy"
                :archiving-key="archivingKey"
                @open="choose"
                @actions="actions"
                @archive="removeItem($event, $event)"
              />
            </div>
          </div>
        </div>
      </main>
      <Inspector><div id="rightGrip" class="grip" @pointerdown="resize($event, 'right')"></div></Inspector>
    </div>
  </div>
  <DevicesDialog
    v-if="modal === 'devices' || modal === 'pair'"
    :initial="target"
    :accept="accept"
    :incoming="incoming"
    :key="target?.id || 'all'"
    :add="modal === 'pair'"
    @close="modal = ''"
  />
  <Modal
    v-else-if="modal"
    :class="{ 'project-dialog': modal === 'add' }"
    :title="heading"
    :badge="modalBadge"
    :busy="busy"
    @close="modal = ''"
  >
    <template v-if="modal === 'add' && target" #tools>
      <label v-if="!fromDevice" class="project-host">
        目标电脑
        <select v-model="target" :disabled="busy" @change="changeProjectHost">
          <option v-for="h in hosts" :key="h.id" :value="h">{{ h.name }}</option>
        </select>
      </label>
      <span class="agent-choices" role="group" aria-label="Agent">
        Agent
        <button
          v-for="a in agents(target)"
          :key="a"
          type="button"
          :disabled="busy"
          :aria-pressed="provider === a"
          @click="provider = a"
        >
          <img :src="icons[a]" alt="" />{{ a }}
        </button>
      </span>
    </template>
    <template v-if="modal === 'actions' && selected">
      <p>{{ selected.host.name }} · {{ agent(selected.project) }} · {{ selected.project.path }}</p>
      <button class="item" @click="choose(selected)">打开对话</button>
      <button v-if="selected.session.id" class="item" :disabled="busy" @click="togglePin(selected)">
        {{ isPinned(selected) ? '取消置顶' : '置顶对话' }}
      </button>
      <button class="item" :disabled="busy" @click="create(selected)">在此项目新建对话</button>
      <button class="item" @click="showProject(selected)">查看项目</button>
      <button
        v-if="supportsArchive(selected)"
        class="item danger"
        :title="archiveBlockReason(selected) || undefined"
        :disabled="busy || !!archiveBlockReason(selected)"
        @click="removeItem(selected, selected)"
      >
        归档对话
      </button>
      <button class="item" v-if="selected.key === selection" @click="closeSelectedChat(selected)">
        关闭对话
      </button>
    </template>
    <fieldset v-else-if="modal === 'add'" class="project-fields" :disabled="busy">
      <FolderPicker v-if="target" :key="target.id" :host="target" v-model="projectPath">
        <button type="button" :disabled="!projectPath" @click="addProject(false)">仅添加项目</button>
        <button type="button" class="primary" :disabled="!projectPath" @click="addProject(true)">
          {{ busy ? progress : '添加并新建对话' }}
        </button>
      </FolderPicker>
    </fieldset>
    <template v-else>
      <template v-if="place">
        <div class="project-meta">
          <code class="project-path cut" :title="place.project.path">{{ place.project.path }}</code>
        </div>
        <div class="project-toolbar row">
          <div v-if="query || showChats.length" class="search-field grow">
            <IconSearch />
            <input v-model="query" placeholder="搜索此项目的对话…" />
          </div>
          <button
            class="primary"
            :class="{ grow: !query && !showChats.length }"
            :disabled="busy"
            @click="create(place)"
          >
            <IconEdit />新建对话
          </button>
        </div>
        <div v-if="issue" class="alert" role="alert">{{ issue }}</div>
      </template>
      <template v-else>
        <div class="search-field">
          <IconSearch />
          <input autofocus v-model="query" placeholder="搜索名称或路径…" />
        </div>
        <button class="item" :disabled="busy" @click="adding()"><IconPlus />添加项目</button>
      </template>
      <p v-if="target?.loading && !issue && !busy">正在读取项目…</p>
      <p v-else-if="target && (target.error || unavailable) && !issue && !busy">
        {{ target.error || unavailable + ' 的对话列表暂时无法读取，已添加的项目仍会保留。' }}
        <button v-if="!target.revoked" @click="refresh(target)">重新读取</button>
      </p>
      <div v-if="place && (showChats.length || query.trim())" class="modal-section-head row">
        <span>{{ query.trim() ? '匹配对话' : '历史对话' }}</span>
        <span>{{ showChats.length }}</span>
      </div>
      <div class="modal-list">
        <button
          v-for="p in showPlaces"
          v-show="!place"
          :key="p.host.id + p.project.id"
          class="item"
          :title="p.project.path"
          :disabled="busy"
          @click="modal === 'new' ? create(p) : showProject(p)"
        >
          <IconFolder /><span class="cut grow">{{ folder(p.project) }}</span
          ><small>{{ p.host.name }} · {{ agent(p.project) }}</small>
        </button>
        <template v-if="modal === 'project' || modal === 'search'">
          <ConversationRow
            v-for="t in showChats"
            :key="t.key"
            :chat="t"
            :layout="place ? 'project' : 'search'"
            :busy="busy"
            :archiving-key="archivingKey"
            @open="choose"
            @actions="actions"
            @archive="removeItem($event, $event)"
          />
          <p
            v-if="!showChats.length && !target?.loading && !target?.error && !busy && !issue && !unavailable"
            class="modal-empty"
          >
            {{ place && !query.trim() ? '此项目还没有对话。' : '没有匹配的对话' }}
          </p>
        </template>
      </div>
      <footer v-if="target || (place && place.host.info.removeProject === '1')" class="modal-footer row">
        <button class="modal-foot-btn" v-if="target" :disabled="busy" @click="device(target)">
          <IconSettings />电脑设置
        </button>
        <span class="grow"></span>
        <button
          v-if="place && place.host.info.removeProject === '1'"
          class="modal-foot-btn danger"
          :disabled="busy"
          @click="removeItem(place)"
        >
          <IconFolderMinus />从项目列表移除
        </button>
      </footer>
    </template>
    <p v-if="busy && modal !== 'add'" role="status">{{ progress }}</p>
    <div v-if="issue && modal !== 'project'" class="alert" role="alert">{{ issue }}</div>
  </Modal>
  <Modal v-if="question" :title="question.title" @close="question?.answer(false)"
    ><p>{{ question.detail }}</p>
    <div class="row">
      <span class="grow"></span><button @click="question.answer(false)">取消</button
      ><button class="primary" @click="question.answer(true)">{{ question.button }}</button>
    </div></Modal
  >
  <div id="toast" ref="toastEl" popover="manual" v-if="notice" role="status">{{ notice }}</div>
</template>
