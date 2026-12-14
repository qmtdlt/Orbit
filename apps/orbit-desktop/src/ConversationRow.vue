<script setup lang="ts">
import { computed } from 'vue'
import { IconArchive, IconLoader2, IconMessageCircle, IconPin, IconPinFilled } from '@tabler/icons-vue'
import {
  agent,
  archiveBlockReason,
  folder,
  icons,
  indicators,
  isPinned,
  relative,
  selection,
  setPinned,
  supportsArchive,
  type Tab,
} from './workspace'

const props = defineProps<{
  chat: Tab
  layout: 'sidebar' | 'home' | 'project' | 'search'
  busy: boolean
  archivingKey?: string
}>()
const emit = defineEmits<{
  open: [chat: Tab]
  actions: [chat: Tab]
  archive: [chat: Tab]
}>()
const dialog = computed(() => props.layout === 'project' || props.layout === 'search')
const selected = computed(() => props.layout === 'sidebar' && selection.value === props.chat.key)
const title = computed(() => props.chat.session.title || '新会话')
const status = computed(() => indicators[props.chat.key])
const pinned = computed(() => isPinned(props.chat))
const pinLabel = computed(() => (pinned.value ? '取消置顶' : '置顶对话'))
const archiving = computed(() => props.archivingKey === props.chat.key)
</script>

<template>
  <div class="session-row" :class="{ selected, pinned }">
    <button
      class="grow session-btn"
      :class="{ item: dialog, 'start-recent-item': layout === 'home', 'sidebar-chat': layout === 'sidebar' }"
      :aria-current="selected ? 'true' : undefined"
      :title="title"
      :disabled="archiving || (dialog && busy)"
      @click="emit('open', chat)"
      @contextmenu.prevent="emit('actions', chat)"
    >
      <img
        v-if="layout === 'home'"
        class="mini-agent"
        :src="icons[agent(chat.project)]"
        :alt="agent(chat.project)"
      />
      <IconMessageCircle v-else-if="dialog" />
      <span class="grow cut">{{ title }}</span>
      <span v-if="layout === 'home'" class="start-recent-place cut">
        {{ chat.host.name }} · {{ folder(chat.project) }}
      </span>
      <small v-else-if="layout === 'search'">{{ chat.host.name }} · {{ agent(chat.project) }}</small>
      <span
        v-if="status === 'unread'"
        class="unread-dot"
        role="img"
        aria-label="已完成，未读"
        title="已完成，未读"
      />
      <small v-else-if="status" class="meta" :class="status">{{
        status === 'busy' ? '进行中' : '待确认'
      }}</small>
      <small v-else-if="layout === 'home' || layout === 'project'" class="start-recent-time">
        {{ relative(chat.session.updatedAt) }}
      </small>
    </button>
    <div v-if="chat.session.id" class="session-actions">
      <button
        class="icon"
        :title="pinLabel"
        :aria-label="pinLabel + ' · ' + title"
        :aria-pressed="pinned"
        :disabled="busy"
        @click="setPinned(chat, !pinned)"
      >
        <IconPinFilled v-if="pinned" />
        <IconPin v-else />
      </button>
      <button
        v-if="supportsArchive(chat)"
        class="icon"
        :title="archiving ? '正在归档' : archiveBlockReason(chat) || '归档对话'"
        :aria-label="(archiving ? '正在归档' : '归档对话') + ' · ' + title"
        :aria-busy="archiving"
        :disabled="busy || !!archiveBlockReason(chat)"
        @click="emit('archive', chat)"
      >
        <IconLoader2 v-if="archiving" class="archive-progress" />
        <IconArchive v-else />
      </button>
    </div>
  </div>
</template>

<style scoped>
.session-row {
  --row-bg: transparent;
  position: relative;
  display: flex;
  align-items: center;
  border-radius: 7px;
}
.session-row:hover {
  --row-bg: color-mix(in srgb, var(--side) 92%, var(--text));
  background: var(--hover);
}
.session-row.selected {
  --row-bg: var(--on);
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
  justify-content: flex-start;
  text-align: left;
}
.session-btn:hover {
  background: transparent;
  color: var(--text);
}
.sidebar-chat {
  height: 32px;
  padding: 0 8px 0 9px;
  font-size: 13px;
  font-weight: 400;
  color: var(--ink);
}
.session-row.pinned .session-btn {
  padding-right: 32px;
}
.selected .session-btn {
  color: var(--on-text);
  font-weight: 600;
}
.meta {
  flex: none;
  font-size: 11px;
  color: var(--purple);
  font-weight: 500;
}
.meta.pending {
  color: var(--orange);
}
.unread-dot {
  width: 8px;
  height: 8px;
  margin: 0 4px;
  flex: none;
  border-radius: 50%;
  background: #2486fa;
}
.session-actions {
  position: absolute;
  right: 3px;
  top: 50%;
  transform: translateY(-50%);
  display: none;
  align-items: center;
  gap: 4px;
  padding-left: 16px;
  border-radius: 0 7px 7px 0;
  background: linear-gradient(90deg, transparent, var(--row-bg) 16px);
}
.session-row.pinned:not(:hover):not(:has(:focus-visible)) .session-actions {
  display: flex;
  padding-left: 0;
  background: none;
}
.session-row.pinned:not(:hover):not(:has(:focus-visible)) .session-actions button:not([aria-pressed='true']) {
  display: none;
}
.session-row:is(:hover, :has(:focus-visible)) .session-actions {
  display: flex;
}
.session-row:is(:hover, :has(:focus-visible)):has(.session-actions) .start-recent-time {
  opacity: 0;
}
.session-actions .icon {
  width: 26px;
  height: 26px;
  color: var(--dim);
}
.session-actions .icon[aria-pressed='true'] {
  color: var(--purple);
}
.session-actions svg {
  width: 16px;
  height: 16px;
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
