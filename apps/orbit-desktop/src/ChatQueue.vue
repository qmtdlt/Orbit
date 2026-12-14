<script setup lang="ts">
import {
  IconAlertTriangle,
  IconClock,
  IconCornerDownRight,
  IconLoader2,
  IconPaperclip,
  IconPencil,
  IconTrash,
} from '@tabler/icons-vue'
import { requiresIdle } from './drafts'
import MessageImage from './MessageImage.vue'
import type { QueueEntry } from './session'
import type { Host } from './workspace'

defineProps<{
  host: Host
  path: string
  items: QueueEntry[]
  canGuide: boolean
  disabled: boolean
  canRetryLocal: boolean
}>()

const emit = defineEmits<{
  sendNow: [entry: QueueEntry]
  retry: [entry: QueueEntry]
  edit: [entry: QueueEntry]
  remove: [entry: QueueEntry]
}>()

function summary(entry: QueueEntry) {
  const line = entry.text.replace(/\s+/g, ' ').trim()
  if (line) return line
  if (entry.fileNames.length) return entry.fileNames[0]
  if (entry.imageSources.length) return `${entry.imageSources.length} 张图片`
  return '排队消息'
}
</script>

<template>
  <div class="queue-tray" role="region" aria-label="排队消息">
    <div class="queue-list">
      <div
        v-for="entry in items"
        :key="entry.id"
        class="queue-row"
        :class="{ failed: entry.failed, busy: entry.delivering || entry.uploading || entry.editing }"
      >
        <div class="queue-main">
          <IconAlertTriangle
            v-if="entry.failed"
            class="queue-state failed"
            :aria-label="entry.uncertain ? '发送结果未确认' : '发送失败'"
          />
          <IconClock v-else class="queue-state" aria-label="排队中" />

          <div v-if="entry.imageSources.length" class="queue-thumb">
            <MessageImage :host="host" :path="path" :source="entry.imageSources[0]" user compact />
            <span v-if="entry.imageSources.length > 1" class="queue-thumb-count">
              {{ entry.imageSources.length }}
            </span>
          </div>

          <IconPaperclip
            v-if="entry.fileNames.length"
            class="queue-clip"
            :title="entry.fileNames.join('、')"
            :aria-label="entry.fileNames.join('、')"
          />

          <span v-if="entry.settingsFailed" class="queue-flag">设置未生效</span>
          <span
            v-else-if="entry.failed"
            class="queue-flag"
            :title="entry.failure"
          >
            {{ entry.uncertain ? '未确认' : '发送失败' }}
          </span>

          <span class="queue-text cut" :title="entry.text || summary(entry)">{{ summary(entry) }}</span>
        </div>

        <div class="queue-actions">
          <span v-if="entry.editing || entry.delivering || entry.uploading" class="queue-busy">
            <IconLoader2 class="queue-spin" />
            <span>{{ entry.editing ? '取回中' : entry.uploading ? '排队中' : '投递中' }}</span>
          </span>
          <template v-else-if="entry.failed">
            <button
              type="button"
              class="queue-pill danger"
              :disabled="entry.local ? !canRetryLocal : disabled"
              @click="emit('retry', entry)"
            >
              重试
            </button>
            <button
              type="button"
              class="icon queue-icon"
              :title="entry.uncertain ? '放弃重试并编辑' : '编辑并放回输入框'"
              :aria-label="entry.uncertain ? '放弃重试并编辑' : '编辑排队消息'"
              :disabled="disabled"
              @click="emit('edit', entry)"
            >
              <IconPencil />
            </button>
            <button
              v-if="!entry.local"
              type="button"
              class="icon queue-icon danger"
              title="移除排队消息"
              aria-label="移除排队消息"
              :disabled="disabled"
              @click="emit('remove', entry)"
            >
              <IconTrash />
            </button>
          </template>
          <template v-else>
            <span v-if="entry.mode === 'steer' || entry.sendNow" class="queue-status">等待插队</span>
            <button
              v-else-if="canGuide && !entry.settings && !requiresIdle(entry.text)"
              type="button"
              class="queue-pill"
              title="插队补充到当前任务"
              :disabled="disabled"
              @click="emit('sendNow', entry)"
            >
              <IconCornerDownRight />
              <span>插队</span>
            </button>
            <button
              type="button"
              class="icon queue-icon"
              title="编辑并放回输入框"
              aria-label="编辑排队消息"
              :disabled="disabled"
              @click="emit('edit', entry)"
            >
              <IconPencil />
            </button>
            <button
              type="button"
              class="icon queue-icon danger"
              title="移除排队消息"
              aria-label="移除排队消息"
              :disabled="disabled"
              @click="emit('remove', entry)"
            >
              <IconTrash />
            </button>
          </template>
        </div>
      </div>
    </div>
  </div>
</template>

<style scoped>
.queue-tray {
  width: calc(100% - 24px);
  max-width: 762px;
  margin: 0 auto -15px;
  padding: 5px 6px 18px;
  background: var(--side);
  border: 1px solid var(--stroke);
  border-bottom: 0;
  border-radius: 16px 16px 0 0;
  position: relative;
  z-index: 0;
}
.queue-list {
  display: flex;
  flex-direction: column;
  gap: 2px;
  max-height: 156px;
  overflow-y: auto;
}
.queue-row {
  display: flex;
  align-items: center;
  gap: 8px;
  min-height: 36px;
  padding: 3px 4px 3px 9px;
  border-radius: 10px;
  transition: background 0.14s;
}
.queue-row:hover {
  background: var(--hover);
}
.queue-main {
  display: flex;
  align-items: center;
  gap: 7px;
  flex: 1;
  min-width: 0;
}
.queue-state {
  width: 15px;
  height: 15px;
  color: var(--second);
  flex: none;
}
.queue-state.failed {
  color: var(--orange);
}
.queue-thumb {
  position: relative;
  flex: none;
}
.queue-thumb-count {
  position: absolute;
  right: -2px;
  bottom: -2px;
  min-width: 15px;
  height: 15px;
  padding: 0 3px;
  border-radius: 999px;
  background: rgba(20, 21, 30, 0.82);
  color: #fff;
  font-size: 10px;
  font-weight: 600;
  line-height: 15px;
  text-align: center;
  pointer-events: none;
}
.queue-clip {
  width: 15px;
  height: 15px;
  color: var(--second);
  flex: none;
}
.queue-flag {
  flex: none;
  font-size: 11px;
  font-weight: 500;
  color: var(--orange);
  background: color-mix(in srgb, var(--orange) 12%, transparent);
  padding: 1px 6px;
  border-radius: 999px;
  line-height: 1.4;
}
.queue-text {
  font-size: 13px;
  font-weight: 400;
  color: var(--ink);
  flex: 1;
  min-width: 0;
}
.queue-actions {
  display: flex;
  align-items: center;
  gap: 2px;
  flex: none;
}
.queue-busy,
.queue-status {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 12px;
  color: var(--second);
  padding: 0 6px;
  white-space: nowrap;
}
.queue-spin {
  width: 14px;
  height: 14px;
}
@media (prefers-reduced-motion: no-preference) {
  .queue-spin {
    animation: queue-spin 0.85s linear infinite;
  }
}
@keyframes queue-spin {
  to {
    transform: rotate(360deg);
  }
}
.queue-pill {
  height: 26px;
  padding: 0 8px;
  gap: 4px;
  border-radius: 7px;
  font-size: 12px;
  font-weight: 500;
  color: var(--second);
}
.queue-pill:hover {
  color: var(--text);
}
.queue-pill.danger {
  color: var(--red);
}
.queue-pill svg {
  width: 14px;
  height: 14px;
}
.queue-icon {
  width: 26px;
  height: 26px;
  border-radius: 7px;
  color: var(--second);
}
.queue-icon svg {
  width: 15px;
  height: 15px;
}
.queue-icon.danger:hover {
  color: var(--red);
}
</style>
