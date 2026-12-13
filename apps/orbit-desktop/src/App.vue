<script setup lang="ts">
import { ref, computed, watch, onMounted, onBeforeUnmount, nextTick } from 'vue'
import {
  IconLayoutSidebar,
  IconLayoutSidebarRight,
  IconTerminal2,
  IconBrandWindowsFilled,
  IconBrandAppleFilled,
  IconDevices,
  IconSearch,
  IconEdit,
  IconChevronDown,
  IconPlus,
  IconMessageCircle,
  IconFolder,
  IconSettings,
  IconMoon,
  IconSun,
  IconRefresh,
  IconX,
  IconDots,
} from '@tabler/icons-vue'
import { getCurrent, onOpenUrl } from '@tauri-apps/plugin-deep-link'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { confirmAction, question } from './confirm'
import { followClosed } from './activity'
import { subscribe } from './preferences'
import { flush } from './store'
import { backgroundSync } from './space'
import FolderPicker from './FolderPicker.vue'
import Chat from './Chat.vue'
import Inspector from './Inspector.vue'
import Modal from './Modal.vue'
import DevicesDialog from './DevicesDialog.vue'
import mark from './assets/orbit.png'
import linux from './assets/linux.svg'
import {
  hosts,
  restoreLibrary,
  cacheLibrary,
  recentProjects,
  recentChats,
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
  relative,
  active,
  tabs,
  selection,
  openChat,
  newChat,
  closeChat,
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
const groups = ref([true, true, true])
const sections = ['我的设备', '最近对话', '最近项目']
const modal = ref<'' | 'devices' | 'pair' | 'library' | 'new' | 'search' | 'project' | 'actions' | 'add'>('')
const target = ref<Host>(),
  provider = ref<Agent>(),
  place = ref<Place>(),
  projectAdded = ref(false),
  query = ref(''),
  issue = ref(''),
  progress = ref('')
const busy = computed(() => !!progress.value)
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
function browse(kind: 'library' | 'new' | 'search', h?: Host, a?: Agent) {
  if (!hosts.value.length) {
    device(undefined, true)
    return
  }
  target.value = h
  provider.value = a
  query.value = ''
  place.value = undefined
  issue.value = ''
  modal.value = kind
}
function showProject(p: Place, added = false) {
  visit(p)
  place.value = p
  projectAdded.value = added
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
function closeSelectedChat(key: string) {
  closeChat(key)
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
function choose(t: Tab) {
  openChat(t)
  modal.value = ''
  if (compact.matches) fold.value = true
  if (innerWidth <= 1050) panel.value = ''
  void nextTick(() =>
    document.querySelector('#tabs .active')?.scrollIntoView({ block: 'nearest', inline: 'nearest' }),
  )
}
async function create(p: Place) {
  if (busy.value) return
  progress.value = '正在新建对话…'
  issue.value = ''
  try {
    await newChat(p)
    modal.value = ''
    if (compact.matches) fold.value = true
    if (innerWidth <= 1050) panel.value = ''
  } catch (e) {
    issue.value = e instanceof Error ? e.message : String(e)
  } finally {
    progress.value = ''
  }
}
function adding() {
  target.value ??= hosts.value[0]
  provider.value ??= 'Codex'
  modal.value = 'add'
  query.value = ''
  issue.value = ''
}
async function addProject(startChat: boolean) {
  const h = target.value
  if (!h || !query.value.trim() || busy.value) return
  progress.value = '正在添加项目…'
  issue.value = ''
  let saved: Place
  try {
    const project = await api<Project>(h, 'projects', { agent: provider.value, path: query.value.trim() })
    if (!h.projects.some((p) => p.id === project.id)) h.projects = [project, ...h.projects]
    cacheLibrary(h)
    saved = { host: h, project }
    showProject(saved, true)
  } catch (e) {
    issue.value = e instanceof Error ? e.message : String(e)
    return
  } finally {
    progress.value = ''
  }
  if (startChat) await create(saved)
  void refresh(h)
}
async function removeItem(p: Place, chat?: Tab) {
  const h = p.host
  if (
    busy.value ||
    !(await confirmAction(
      chat ? '归档 Codex 对话？' : '从项目列表移除？',
      chat
        ? '将归档 ' + h.name + ' 上的「' + chat.session.title + '」，并关闭对应标签。'
        : h.name +
            ' · ' +
            p.project.path +
            '。所有客户端都会隐藏该项目。文件和历史保留，重新添加相同目录即可恢复。',
      chat ? '归档' : '移除',
    ))
  )
    return
  progress.value = chat ? '正在归档对话…' : '正在移除项目…'
  issue.value = ''
  try {
    await api(
      h,
      chat ? 'sessions/' + chat.session.id + '/archive' : 'projects/' + p.project.id + '/remove',
      {},
    )
    for (const t of [...tabs.value])
      if (chat ? chat.key === t.key : t.host.id === h.id && t.project.id === p.project.id) closeChat(t.key)
    if (chat) delete indicators[chat.key]
    else for (const s of h.sessions) if (s.projectId === p.project.id) delete indicators[h.id + '/' + s.id]
    if (!chat) h.projects = h.projects.filter((v) => v.id !== p.project.id)
    h.sessions = h.sessions.filter((s) => (chat ? s.id !== chat.session.id : s.projectId !== p.project.id))
    cacheLibrary(h)
    modal.value = ''
    void refresh(h)
  } catch (e) {
    issue.value = String(e)
  } finally {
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
  if (key === 'w' && active.value) closeChat(selection.value)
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
      try {
        await flush()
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
  window.addEventListener('online', sync)
  document.addEventListener('visibilitychange', sync)
})
onBeforeUnmount(() => {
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
</script>
<template>
  <div id="workspace" :class="{ fold }">
    <header data-tauri-drag-region>
      <div class="row" id="titleLeft" data-tauri-drag-region>
        <div id="brand"><img :src="mark" alt="" />Orbit</div>
        <div class="grow" data-tauri-drag-region></div>
        <button class="icon" title="切换侧边栏" @click="fold = !fold"><IconLayoutSidebar /></button>
      </div>
      <div id="top" class="row grow" data-tauri-drag-region>
        <template v-if="active">
          <button class="crumb row" @click="showProject(active)">
            <IconFolder /><span class="cut">{{ folder(active.project) }}</span
            ><span class="sep">/</span>
          </button>
          <h1 class="cut" data-tauri-drag-region>{{ active.session.title }}</h1>
          <button class="icon" title="对话操作" @click="actions(active)"><IconDots /></button>
        </template>
        <div class="grow" data-tauri-drag-region></div>
        <button class="icon term" title="打开本地终端" @click="shell()">
          <IconTerminal2 /><span>本地终端</span>
        </button>
        <button class="icon" :class="{ active: panel }" title="切换右侧面板" @click="togglePanel">
          <IconLayoutSidebarRight />
        </button>
      </div>
    </header>
    <aside>
      <div id="nav">
        <button class="navbutton" @click="browse('new')">
          <IconEdit /><span class="grow cut">新建对话</span><kbd>{{ mac ? '⌘' : 'Ctrl' }} N</kbd>
        </button>
        <button class="navbutton" @click="browse('search')">
          <IconSearch /><span class="grow cut">搜索</span><kbd>{{ mac ? '⌘' : 'Ctrl' }} K</kbd>
        </button>
        <section class="group" v-for="(title, i) in sections" :key="title" :class="{ closed: !groups[i] }">
          <div class="row groupTitle">
            <button @click="groups[i] = !groups[i]">{{ title }}<IconChevronDown /></button>
            <button v-if="i === 0" class="icon" title="添加电脑" @click="device(undefined, true)">
              <IconPlus />
            </button>
            <button v-else class="icon" title="查看全部" @click="browse(i === 1 ? 'search' : 'new')">
              <IconDots />
            </button>
          </div>
          <template v-if="i === 0">
            <div class="device" v-for="h in hosts" :key="h.id">
              <div class="row">
                <button class="grow device-name" :title="h.name + ' · 项目'" @click="browse('library', h)">
                  <IconBrandWindowsFilled v-if="h.os === 'windows'" class="os windows" />
                  <IconBrandAppleFilled v-else-if="h.os === 'darwin'" class="os" />
                  <img v-else-if="h.os === 'linux'" :src="linux" class="os" alt="Linux" />
                  <IconDevices v-else class="os" />
                  <span class="cut"
                    ><strong class="cut">{{ h.name }}</strong
                    ><small
                      ><i class="dot" :class="{ offline: !h.route }"></i
                      >{{
                        h.workspaceLabel?.pending !== undefined
                          ? '名称待同步'
                          : h.route || (h.loading ? '连接中' : '离线')
                      }}</small
                    ></span
                  >
                </button>
                <button
                  v-for="a in agents(h)"
                  :key="a"
                  class="agent"
                  :title="h.name + ' · ' + a"
                  @click="browse('library', h, a)"
                >
                  <img :src="icons[a]" :alt="a" />
                </button>
                <button
                  v-if="!h.local"
                  class="agent ssh-entry"
                  :aria-label="h.name + '，SSH 终端'"
                  :title="'通过 SSH 连接到 ' + h.name"
                  @click="shell(h)"
                >
                  <!-- Match the wide, filled terminal glyph in the iOS device card. -->
                  <svg viewBox="0 0 22 17" aria-hidden="true">
                    <rect width="22" height="17" rx="3.5" fill="currentColor" />
                    <path
                      d="M4.5 4.5 8 8l-3.5 3.5M10 12h5"
                      fill="none"
                      stroke="var(--bg)"
                      stroke-linecap="round"
                      stroke-linejoin="round"
                    />
                  </svg>
                </button>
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
            <button v-if="!hosts.length" class="item" @click="device(undefined, true)">
              <IconPlus />添加第一台电脑
            </button>
          </template>
          <template v-else-if="i === 1">
            <button
              v-for="t in recentChats"
              :key="t.key"
              class="item"
              :title="[t.host.name, agent(t.project), folder(t.project), t.session.title].join(' · ')"
              :class="{ selected: t.key === selection }"
              @click="choose(t)"
              @contextmenu.prevent="actions(t)"
            >
              <img class="mini-agent" :src="icons[agent(t.project)]" :alt="agent(t.project)" /><span
                class="grow cut"
                >{{ t.session.title }}</span
              ><small>{{
                indicators[t.key] === 'busy'
                  ? '进行中'
                  : indicators[t.key] === 'pending'
                    ? '待确认'
                    : indicators[t.key] === 'unread'
                      ? '● 未读'
                      : relative(t.session.updatedAt)
              }}</small>
            </button>
            <small v-if="!recentChats.length" class="muted">暂无对话</small>
          </template>
          <template v-else>
            <button
              v-for="p in recentProjects"
              :key="p.host.id + p.project.id"
              class="item project"
              :title="[p.host.name, agent(p.project), p.project.path].join(' · ')"
              @click="showProject(p)"
            >
              <img class="mini-agent" :src="icons[agent(p.project)]" :alt="agent(p.project)" /><span
                class="grow cut"
                >{{ folder(p.project) }}</span
              ><small class="cut">{{ p.host.name }}</small>
            </button>
            <small v-if="!recentProjects.length" class="muted">暂无项目</small>
          </template>
        </section>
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
        <div id="tabs" class="row" v-if="tabs.length > 1">
          <div v-for="t in tabs" :key="t.key" :class="{ active: t.key === selection }" class="row">
            <button class="grow" @click="choose(t)" :title="t.host.name + ' · ' + t.session.title">
              <span class="cut"
                >{{
                  indicators[t.key] === 'busy'
                    ? '◌ '
                    : indicators[t.key] === 'unread'
                      ? '● '
                      : indicators[t.key] === 'pending'
                        ? '! '
                        : ''
                }}{{ t.session.title }}</span
              >
            </button>
            <button class="icon" title="关闭标签" @click="closeChat(t.key)"><IconX /></button>
          </div>
          <button class="icon" title="新建对话" @click="browse('new')"><IconPlus /></button>
        </div>
        <Chat v-for="t in tabs" :key="t.key" :tab="t" :visible="selection === t.key" />
        <div class="empty start" v-if="!active">
          <img :src="mark" class="mark" alt="Orbit" />
          <h2>{{ hosts.length ? '打开一条对话' : '连接你的电脑' }}</h2>
          <p>
            {{
              hosts.length
                ? '从侧边栏继续对话，或选择一个项目开始。'
                : '配对 Orbit Core，访问电脑上的 Codex 和 Antigravity。'
            }}
          </p>
          <button class="primary" @click="browse('new')">{{ hosts.length ? '新建对话' : '添加电脑' }}</button>
          <button v-if="!hosts.length" @click="acceptLink()">接受邀请</button>
          <button v-if="hosts.length" @click="browse('search')">搜索对话</button>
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
  <Modal v-else-if="modal" :title="heading" :busy="busy" @close="modal = ''">
    <template v-if="modal === 'actions' && selected">
      <p>{{ selected.host.name }} · {{ agent(selected.project) }} · {{ selected.project.path }}</p>
      <button class="item" @click="choose(selected)">打开对话</button>
      <button class="item" :disabled="busy" @click="create(selected)">在此项目新建对话</button>
      <button class="item" @click="showProject(selected)">查看项目</button>
      <button
        v-if="agent(selected.project) === 'Codex' && selected.host.info.archiveCodexSession === '1'"
        class="item danger"
        @click="removeItem(selected, selected)"
      >
        归档对话
      </button>
      <button class="item" v-if="selected.key === selection" @click="closeSelectedChat(selected.key)">
        关闭对话
      </button>
    </template>
    <form v-else-if="modal === 'add'" @submit.prevent="addProject(true)">
      <fieldset class="project-fields" :disabled="busy">
        <label
          >目标电脑
          <select v-model="target" @change="provider = 'Codex'">
            <option v-for="h in hosts" :key="h.id" :value="h">{{ h.name }}</option>
          </select>
        </label>
        <label v-if="target"
          >助手
          <select v-model="provider">
            <option v-for="a in agents(target)" :key="a" :value="a">{{ a }}</option>
          </select>
        </label>
        <FolderPicker v-if="target" :host="target" v-model="query" />
        <div class="row">
          <span class="grow"></span>
          <button type="button" :disabled="!query.trim()" @click="addProject(false)">仅添加项目</button>
          <button type="submit" class="primary" :disabled="!query.trim()">添加并新建对话</button>
        </div>
      </fieldset>
    </form>
    <template v-else>
      <template v-if="place">
        <p class="project-location">
          <strong v-if="projectAdded" role="status">已添加到最近项目 · </strong>
          {{ place.host.name }} · {{ agent(place.project) }}<br />{{ place.project.path }}
        </p>
        <button class="primary" :disabled="busy" @click="create(place)"><IconEdit />在此项目新建对话</button>
        <div v-if="issue" class="alert" role="alert">{{ issue }}</div>
        <input v-if="query || showChats.length" v-model="query" placeholder="搜索此项目的对话…" />
      </template>
      <template v-else>
        <input autofocus v-model="query" placeholder="搜索名称或路径…" />
        <button class="item" :disabled="busy" @click="adding"><IconPlus />添加项目</button>
      </template>
      <p v-if="target?.loading && !issue && !busy">正在读取项目…</p>
      <p v-else-if="target && (target.error || unavailable) && !issue && !busy">
        {{ target.error || unavailable + ' 的对话列表暂时无法读取，已添加的项目仍会保留。' }}
        <button v-if="!target.revoked" @click="refresh(target)">重新读取</button>
      </p>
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
        <button
          v-for="t in showChats"
          :key="t.key"
          class="item"
          :disabled="busy"
          @contextmenu.prevent="actions(t)"
          @click="choose(t)"
        >
          <IconMessageCircle /><span class="cut grow">{{ t.session.title }}</span
          ><small>{{ t.host.name }} · {{ agent(t.project) }}</small>
        </button>
        <p v-if="!showChats.length && !target?.loading && !target?.error && !busy && !issue && !unavailable">
          {{ place && !query.trim() ? '此项目还没有对话。' : '没有匹配的对话' }}
        </p>
      </template>
      <button
        v-if="place && place.host.info.removeProject === '1'"
        class="item danger"
        :disabled="busy"
        @click="removeItem(place)"
      >
        从项目列表移除
      </button>
      <button class="item" v-if="target" :disabled="busy" @click="device(target)">
        <IconSettings />电脑设置
      </button>
    </template>
    <p v-if="busy" role="status">{{ progress }}</p>
    <div v-if="issue && modal !== 'project'" class="alert" role="alert">{{ issue }}</div>
  </Modal>
  <Modal v-if="question" :title="question.title" @close="question?.answer(false)"
    ><p>{{ question.detail }}</p>
    <div class="row">
      <span class="grow"></span><button @click="question.answer(false)">取消</button
      ><button class="primary" @click="question.answer(true)">{{ question.button }}</button>
    </div></Modal
  >
  <div id="toast" v-if="notice" role="status">{{ notice }}</div>
</template>
