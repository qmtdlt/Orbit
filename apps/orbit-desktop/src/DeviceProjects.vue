<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue'
import {
  IconArchive,
  IconChevronRight,
  IconEdit,
  IconFolder,
  IconFolderFilled,
  IconLoader2,
} from '@tabler/icons-vue'
import {
  active,
  activityLabel,
  agent,
  archiveBlockReason,
  folder,
  indicators,
  orderedChats,
  orderedProjects,
  projectVisitOrder,
  refresh,
  selection,
  supportsArchive,
  visit,
  type Agent,
  type Host,
  type Place,
  type Tab,
} from './workspace'

const props = defineProps<{
  host: Host
  provider: Agent
  query: string
  addedId?: string
  archivingKey?: string
  busy: boolean
}>()
const emit = defineEmits<{
  globalSearch: []
  details: [place: Place]
  create: [place: Place]
  open: [chat: Tab]
  actions: [chat: Tab]
  archive: [chat: Tab]
}>()

const tree = ref<HTMLElement>()
const expanded = ref(new Set<string>())
const userToggled = ref(false)
const collapsedMatches = ref(new Set<string>())
watch(
  () => props.query,
  () => collapsedMatches.value.clear(),
)
watch(
  () => props.provider,
  () => {
    userToggled.value = false
  },
)

// Keep rows in place while browsing, even when a visit updates the history.
const order = ref(projectVisitOrder())
const projects = computed(() =>
  orderedProjects(order.value).filter(
    (p) => p.host.id === props.host.id && agent(p.project) === props.provider,
  ),
)
const unavailable = computed(() =>
  props.host.unavailableAgents?.filter((a) => a === props.provider).join('、'),
)
const chats = computed(() => {
  const groups = new Map<string, Tab[]>()
  for (const t of orderedChats.value) {
    if (t.host.id !== props.host.id) continue
    const id = t.project.id
    if (!groups.has(id)) groups.set(id, [])
    groups.get(id)!.push(t)
  }
  return groups
})
const rows = computed(() => {
  const term = props.query.trim().toLowerCase()
  return projects.value.flatMap((place) => {
    const { project } = place
    const name = folder(project)
    const match = !term || [name, project.path].some((s) => s.toLowerCase().includes(term))
    const sessions = chats.value.get(project.id) || []
    const visible = match ? sessions : sessions.filter((t) => t.session.title.toLowerCase().includes(term))
    if (!match && !visible.length) return []
    const open = expanded.value.has(project.id) || (!match && !collapsedMatches.value.has(project.id))
    return [{ place, name, sessions: visible, open }]
  })
})

async function reveal(id: string) {
  await nextTick()
  const row = tree.value?.querySelector('[data-project="' + CSS.escape(id) + '"]')
  row?.scrollIntoView({ block: 'nearest' })
  row?.nextElementSibling?.querySelector('.session-row, small')?.scrollIntoView({ block: 'nearest' })
}
function toggle(p: Place, open: boolean) {
  userToggled.value = true
  const id = p.project.id
  if (open) {
    expanded.value.delete(id)
    if (props.query.trim()) collapsedMatches.value.add(id)
    return
  }
  expanded.value.add(id)
  visit(p)
  void reveal(id)
}
function create(p: Place) {
  expanded.value.add(p.project.id)
  void reveal(p.project.id)
  emit('create', p)
}

watch(
  projects,
  (list) => {
    if (userToggled.value || !list.length || list.some((p) => expanded.value.has(p.project.id))) return
    const current = active.value
    const target =
      current && current.host.id === props.host.id && list.some((p) => p.project.id === current.project.id)
        ? current.project.id
        : list[0].project.id
    expanded.value.add(target)
  },
  { immediate: true },
)
watch(
  active,
  (tab) => {
    if (!tab || tab.host.id !== props.host.id) return
    if (!expanded.value.has(tab.project.id)) {
      expanded.value.add(tab.project.id)
    }
  },
  { immediate: true },
)
watch(
  () => props.addedId,
  (id) => {
    if (!id) return
    order.value = projectVisitOrder()
    expanded.value.add(id)
    void reveal(id)
  },
  { immediate: true },
)
</script>

<template>
  <section class="device-projects" :aria-label="host.name + ' · ' + provider">
    <div class="tree" ref="tree">
      <small v-if="host.loading && !projects.length" class="state-msg">正在读取项目…</small>
      <small v-else-if="unavailable" class="state-msg">
        {{ unavailable }} 的对话列表暂时无法读取。
        <button class="inline-action" @click="refresh(host)">重新读取</button>
      </small>
      <div v-else-if="!rows.length && !host.error" class="empty-block">
        <small>{{ query.trim() ? '当前设备没有匹配的项目或对话' : '暂无项目' }}</small>
        <button v-if="query.trim()" class="inline-action" @click="emit('globalSearch')">
          在全部设备中搜索
        </button>
      </div>

      <template v-for="{ place, name, sessions, open } in rows" :key="place.project.id">
        <div class="row project-row" :class="{ open }" :data-project="place.project.id">
          <button
            class="grow project-name"
            :aria-expanded="open"
            :title="place.project.path"
            @click="toggle(place, open)"
            @contextmenu.prevent="emit('details', place)"
          >
            <IconChevronRight class="chev" />
            <IconFolderFilled v-if="open" class="folder-icon" />
            <IconFolder v-else class="folder-icon" />
            <span class="grow title cut">{{ name }}</span>
          </button>
          <button
            v-if="host.info.createSession === '1'"
            class="icon new-chat-btn"
            title="新建对话"
            :aria-label="name + ' · 新建对话'"
            :disabled="busy"
            @click="create(place)"
          >
            <IconEdit />
          </button>
        </div>

        <div v-if="open" class="sessions">
          <small
            v-if="!sessions.length && !host.error && !host.unavailableAgents?.includes(agent(place.project))"
          >
            {{ host.loading ? '正在读取对话…' : '暂无对话' }}
          </small>
          <div
            v-for="t in sessions"
            :key="t.key"
            class="row session-row"
            :class="{ selected: selection === t.key }"
          >
            <button
              class="grow session-btn"
              :aria-current="selection === t.key ? 'true' : undefined"
              :title="t.session.title.length > 18 ? t.session.title : undefined"
              :disabled="archivingKey === t.key"
              @click="emit('open', t)"
              @contextmenu.prevent="emit('actions', t)"
            >
              <span class="grow cut session-title">{{ t.session.title || '新会话' }}</span>
              <small v-if="indicators[t.key]" class="meta" :class="indicators[t.key]">{{
                activityLabel(t)
              }}</small>
            </button>
            <button
              v-if="supportsArchive(t)"
              class="icon archive-btn"
              :title="archivingKey === t.key ? '正在归档' : archiveBlockReason(t) || '归档对话'"
              :aria-label="(archivingKey === t.key ? '正在归档' : '归档对话') + ' · ' + t.session.title"
              :aria-busy="archivingKey === t.key"
              :disabled="busy || !!archiveBlockReason(t)"
              @click="emit('archive', t)"
            >
              <IconLoader2 v-if="archivingKey === t.key" class="archive-progress" />
              <IconArchive v-else />
            </button>
          </div>
        </div>
      </template>
    </div>
  </section>
</template>

<style scoped>
.device-projects {
  display: flex;
  flex-direction: column;
  flex: 1;
  min-height: 0;
  font-size: 13px;
}
.tree {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  padding: 8px 10px 12px;
}
.tree small {
  color: var(--dim);
}
.state-msg,
.sessions > small {
  display: block;
  padding: 8px 8px;
}
.empty-block {
  display: flex;
  flex-direction: column;
  align-items: flex-start;
  gap: 6px;
  padding: 10px 8px;
}
.inline-action {
  font-size: 12px;
  color: var(--purple);
  padding: 2px 6px;
  border-radius: 6px;
  height: auto;
}
.tree .row {
  gap: 2px;
}
.project-row {
  margin-top: 2px;
  border-radius: 8px;
}
.project-row:first-child {
  margin-top: 0;
}
.project-name {
  min-height: 32px;
  padding: 4px 6px;
  gap: 6px;
  justify-content: flex-start;
  text-align: left;
  font-weight: 600;
  color: var(--text);
}
.chev {
  width: 13px;
  height: 13px;
  color: var(--second);
  opacity: 0.78;
  transition: transform 0.14s ease;
}
.project-row.open .chev {
  transform: rotate(90deg);
}
.folder-icon {
  width: 16px;
  height: 16px;
  color: var(--second);
}
.project-row.open .folder-icon {
  color: var(--purple);
}
.new-chat-btn {
  width: 26px;
  height: 26px;
  opacity: 0;
  color: var(--dim);
  transition:
    opacity 0.14s,
    color 0.14s,
    background 0.14s;
}
.project-row.open .new-chat-btn {
  color: var(--second);
  opacity: 0.8;
}
.project-row:hover .new-chat-btn,
.project-row:focus-within .new-chat-btn {
  opacity: 1;
}
.new-chat-btn:hover {
  color: var(--text);
}
.new-chat-btn svg,
.archive-btn svg {
  width: 15px;
  height: 15px;
}
.sessions {
  margin: 1px 0 6px 14px;
  padding-left: 8px;
  border-left: 1px solid var(--stroke);
  display: flex;
  flex-direction: column;
  gap: 1px;
}
.session-row {
  position: relative;
  border-radius: 7px;
}
.session-row.selected {
  background: var(--on);
  box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--purple) 16%, transparent);
}
.session-row.selected::before {
  content: '';
  position: absolute;
  left: 0;
  top: 7px;
  bottom: 7px;
  width: 3px;
  border-radius: 99px;
  background: var(--purple);
}
.session-btn {
  height: 32px;
  padding: 0 8px 0 9px;
  gap: 8px;
  justify-content: flex-start;
  text-align: left;
  color: var(--ink);
}
.session-row:hover .session-btn {
  color: var(--text);
}
.session-row.selected .session-btn {
  color: var(--on-text);
  font-weight: 560;
}
.session-row.selected .session-btn:hover {
  background: transparent;
}
.session-title {
  font-size: 13px;
  font-weight: 440;
}
.session-row.selected .session-title {
  font-weight: inherit;
}
.tree .meta {
  flex: none;
  font-size: 11px;
  color: var(--purple);
  font-weight: 530;
}
.meta.pending {
  color: var(--orange);
}
.meta.unread {
  color: var(--green);
}
.session-row.selected .meta {
  color: var(--on-text);
  opacity: 0.82;
}
.archive-btn {
  width: 26px;
  height: 26px;
  margin-right: 2px;
  color: var(--dim);
}
.session-row.selected .archive-btn {
  color: var(--on-text);
}
@media (prefers-reduced-motion: no-preference) {
  .archive-progress {
    animation: archive-spin 0.8s linear infinite;
  }
}
@keyframes archive-spin {
  to {
    transform: rotate(360deg);
  }
}
</style>
