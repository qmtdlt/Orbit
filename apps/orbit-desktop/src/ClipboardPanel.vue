<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { invoke } from '@tauri-apps/api/core'
import {
  IconAlertTriangle,
  IconChevronLeft,
  IconChevronRight,
  IconClipboard,
  IconCopy,
  IconDownload,
  IconFile,
  IconFolder,
  IconPhoto,
  IconSettings,
  IconTrash,
  IconTypography,
} from '@tabler/icons-vue'
import Modal from './Modal.vue'
import ClipboardSettings from './ClipboardSettings.vue'
import { notify } from './workspace'
import { localKey, roster } from './space'
import {
  sharing,
  clipMembers,
  clipItem,
  remoteItem,
  sourceName,
  clipPreview,
  previewLatest,
  clipBusy,
  clipProblem,
  clipStatus,
  clipError,
  clipReady,
  previewError,
  sizeText,
  itemTitle,
  limit,
  saveLatest,
  cancelClip,
  progress,
  publishFile,
} from './clipboard'

defineProps<{ insert?: boolean; blocked?: string; fromSettings?: boolean }>()
const emit = defineEmits<{ close: []; insert: [] }>()

const view = ref<'main' | 'settings'>('main')
const online = computed(() => Object.keys(clipStatus.value.links).length)
const peerCount = computed(() => Object.keys(sharing.value.peers).length)
const hasPaused = computed(() => Object.keys(sharing.value.paused ?? {}).length > 0)
const progressPercent = computed(() => {
  const total = clipItem.value?.size || 0
  if (!total) return 0
  return Math.min(100, Math.round((progress.value / total) * 100))
})
const cardTitle = computed(() => {
  const item = clipItem.value
  if (!item) return ''
  if (item.kind === 'text') return remoteItem.value ? `来自 ${sourceName.value} 的文字` : '本机文字'
  return itemTitle(item)
})

watch([clipReady, localKey], () => {
  view.value = 'main'
})
watch([() => remoteItem.value?.id, () => remoteItem.value?.session], () => void previewLatest(), { immediate: true })

function clearClip() {
  void invoke('clip_clear').catch(notify)
}
</script>

<template>
  <Modal
    :title="view === 'settings' ? '共享设备' : '共享剪贴板'"
    :badge="view === 'main' && sharing.enabled ? (online > 0 ? online + ' 台在线' : '等待连接') : undefined"
    @close="emit('close')"
  >
    <template #tools>
      <button
        v-if="view === 'settings'"
        type="button"
        class="clip-head-btn"
        @click="view = 'main'"
      >
        <IconChevronLeft />返回
      </button>
      <button
        v-else-if="!fromSettings && roster && clipMembers.length && sharing.enabled"
        type="button"
        class="clip-head-btn"
        title="管理共享设备"
        @click="view = 'settings'"
      >
        <IconSettings />设备
      </button>
    </template>

    <div class="clip-panel">
      <ClipboardSettings v-if="view === 'settings' || !roster || !clipMembers.length" />

      <div v-else-if="!sharing.enabled" class="clip-onboard">
        <div class="clip-onboard-icon"><IconClipboard /></div>
        <strong>跨设备直连共享剪贴板</strong>
        <p>在工作空间的已选设备之间，通过局域网或 Tailscale 直接传输最新复制的文字、图片与文件。</p>
        <div v-if="hasPaused" class="clip-notice warn" role="status">
          <IconAlertTriangle />部分设备的共享已暂停，请确认连接方式后恢复。
        </div>
        <button type="button" class="primary clip-onboard-btn" @click="view = 'settings'">
          {{ hasPaused ? '确认连接方式' : '选择共享设备' }}
        </button>
      </div>

      <template v-else>
        <div v-if="clipError" class="alert" role="alert">{{ clipError }}</div>

        <div class="clip-card">
          <template v-if="clipItem">
            <div class="row clip-card-head">
              <img
                v-if="remoteItem?.kind === 'image' && clipPreview"
                :src="clipPreview"
                class="clip-thumb"
                alt="图片预览"
              />
              <div v-else class="clip-kind-badge">
                <IconPhoto v-if="clipItem.kind === 'image'" />
                <IconFile v-else-if="clipItem.kind === 'file'" />
                <IconTypography v-else />
              </div>
              <div class="grow clip-card-meta">
                <strong class="cut" :title="itemTitle(clipItem)">{{ cardTitle }}</strong>
                <small class="cut">{{ sourceName }} · {{ sizeText(clipItem.size) }}</small>
              </div>
              <button
                v-if="!clipBusy"
                type="button"
                class="icon clip-clear-btn"
                title="清空共享剪贴板"
                aria-label="清空共享剪贴板"
                @click="clearClip"
              >
                <IconTrash />
              </button>
            </div>

            <div v-if="remoteItem?.kind === 'text' && clipPreview" class="clip-preview-box">
              {{ clipPreview }}
            </div>

            <div v-if="clipBusy" class="clip-transfer" role="status">
              <div class="clip-progress-track">
                <div class="clip-progress-fill" :style="{ width: progressPercent + '%' }"></div>
              </div>
              <div class="row clip-transfer-meta">
                <small class="grow">已接收 {{ sizeText(progress) }} / {{ sizeText(clipItem.size) }}</small>
                <button type="button" class="clip-sec-btn compact" @click="cancelClip">取消</button>
              </div>
            </div>

            <div v-else-if="clipProblem || (!remoteItem && clipStatus.notice)" class="clip-notice warn" role="alert">
              <IconAlertTriangle /><span>{{ clipProblem || clipStatus.notice }}</span>
            </div>

            <template v-else-if="remoteItem">
              <div v-if="clipStatus.notice" class="clip-notice warn" role="alert">{{ clipStatus.notice }}</div>
              <div v-if="previewError" class="clip-notice">{{ previewError }}</div>
              <div v-if="insert && blocked" class="clip-notice">{{ blocked }}，仍可另存到本机。</div>
              <div class="row clip-card-actions">
                <button
                  v-if="remoteItem.kind === 'text' && remoteItem.size <= 20 << 20"
                  type="button"
                  class="clip-sec-btn"
                  @click="saveLatest('copy')"
                >
                  <IconCopy />复制到本机
                </button>
                <button
                  v-if="remoteItem.size <= limit"
                  type="button"
                  class="clip-sec-btn"
                  @click="saveLatest()"
                >
                  <IconDownload />另存为…
                </button>
                <span class="grow"></span>
                <button
                  v-if="insert"
                  type="button"
                  class="primary clip-insert-btn"
                  :disabled="!!blocked"
                  @click="emit('insert')"
                >
                  {{ remoteItem.kind === 'text' ? '插入文字' : '添加到对话' }}
                </button>
              </div>
            </template>

            <p v-else class="clip-local-hint">
              {{ online ? '已连接的设备可以预览或取用。' : '等待共享设备连接，请确认双方已互选并打开 Orbit。' }}
            </p>
          </template>

          <div v-else class="clip-empty-inner">
            <IconClipboard />
            <strong>暂无共享内容</strong>
            <small>{{ clipStatus.notice || '在已选设备上复制文字、图片或文件后会自动显示' }}</small>
          </div>
        </div>

        <div class="clip-publish-grid">
          <button
            type="button"
            class="clip-sec-btn clip-publish-btn"
            :disabled="clipBusy"
            @click="invoke('clip_publish_current').catch(notify)"
          >
            <IconClipboard />共享本机剪贴板
          </button>
          <button type="button" class="clip-sec-btn clip-publish-btn" :disabled="clipBusy" @click="publishFile">
            <IconFolder />选择文件共享
          </button>
        </div>

        <button v-if="!fromSettings" type="button" class="row clip-devices-bar" @click="view = 'settings'">
          <i class="clip-bar-dot" :class="{ online: online > 0 }"></i>
          <span class="grow cut">
            已选 {{ peerCount }} 台共享设备 · {{ online > 0 ? online + ' 台在线' : '等待连接' }}
          </span>
          <small>管理</small>
          <IconChevronRight />
        </button>
      </template>
    </div>
  </Modal>
</template>

<style scoped>
.clip-head-btn {
  height: 28px;
  min-height: 28px !important;
  padding: 0 9px !important;
  gap: 4px;
  border-radius: 8px;
  font-size: 12.5px;
  font-weight: 500;
  color: var(--second);
  background: var(--side);
  border: 1px solid var(--line);
}
.clip-head-btn:hover {
  color: var(--text);
  background: var(--hover) !important;
}
.clip-head-btn svg {
  width: 14px;
  height: 14px;
}
.clip-panel {
  display: flex;
  flex-direction: column;
  gap: 12px;
  padding: 2px 2px 4px;
  overflow-wrap: anywhere;
}
.clip-onboard {
  display: flex;
  flex-direction: column;
  align-items: center;
  text-align: center;
  gap: 10px;
  padding: 26px 20px;
  border-radius: 14px;
  background: var(--side);
  border: 1px solid var(--line);
}
.clip-onboard-icon {
  width: 46px;
  height: 46px;
  border-radius: 13px;
  display: grid;
  place-items: center;
  background: var(--on);
  color: var(--on-text);
}
.clip-onboard-icon svg {
  width: 23px;
  height: 23px;
}
.clip-onboard strong {
  font-size: 15px;
  font-weight: 600;
  color: var(--text);
}
.clip-onboard p {
  margin: 0;
  padding: 0;
  font-size: 13px;
  line-height: 1.55;
  color: var(--dim);
  max-width: 340px;
}
.clip-onboard-btn {
  margin-top: 4px;
  border-radius: 10px;
  padding: 0 16px;
  height: 36px;
  min-height: 36px;
  font-size: 13.5px;
}
.clip-card {
  display: flex;
  flex-direction: column;
  gap: 10px;
  padding: 14px;
  border-radius: 14px;
  background: var(--side);
  border: 1px solid var(--line);
}
.clip-card-head {
  gap: 11px;
}
.clip-thumb {
  width: 44px;
  height: 44px;
  flex: none;
  object-fit: cover;
  border-radius: 10px;
  border: 1px solid var(--line);
  background: var(--bg);
}
.clip-kind-badge {
  width: 40px;
  height: 40px;
  flex: none;
  border-radius: 10px;
  display: grid;
  place-items: center;
  background: var(--on);
  color: var(--on-text);
}
.clip-kind-badge svg {
  width: 20px;
  height: 20px;
}
.clip-card-meta {
  display: flex;
  flex-direction: column;
  gap: 2px;
}
.clip-card-meta strong {
  font-size: 14px;
  font-weight: 600;
  color: var(--text);
  line-height: 1.35;
}
.clip-card-meta small {
  font-size: 12px;
  color: var(--dim);
}
.clip-clear-btn {
  width: 30px;
  height: 30px;
  border-radius: 8px;
  color: var(--dim);
}
.clip-clear-btn svg {
  width: 16px;
  height: 16px;
}
.clip-clear-btn:hover {
  color: var(--red);
  background: color-mix(in srgb, var(--red) 12%, transparent);
}
.clip-preview-box {
  padding: 9px 11px;
  border-radius: 10px;
  background: var(--bg);
  border: 1px solid var(--line);
  font-size: 13px;
  line-height: 1.55;
  color: var(--text);
  white-space: pre-wrap;
  max-height: 8.5em;
  overflow-y: auto;
  user-select: text;
}
.clip-transfer {
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.clip-progress-track {
  height: 5px;
  border-radius: 999px;
  background: var(--line);
  overflow: hidden;
}
.clip-progress-fill {
  height: 100%;
  background: var(--purple);
  border-radius: inherit;
  transition: width 0.15s;
}
.clip-transfer-meta {
  gap: 8px;
}
.clip-notice {
  display: flex;
  align-items: flex-start;
  gap: 6px;
  font-size: 12.5px;
  line-height: 1.45;
  color: var(--dim);
  padding: 2px 0;
}
.clip-notice.warn {
  color: var(--orange);
  background: color-mix(in srgb, var(--orange) 10%, var(--bg));
  border: 1px solid color-mix(in srgb, var(--orange) 26%, transparent);
  border-radius: 9px;
  padding: 7px 10px;
}
.clip-notice svg {
  width: 15px;
  height: 15px;
  margin-top: 1px;
  flex: none;
}
.clip-card-actions {
  flex-wrap: wrap;
  gap: 8px;
  padding-top: 8px;
  border-top: 1px solid var(--line);
}
.clip-sec-btn {
  height: 32px;
  min-height: 32px !important;
  padding: 0 11px !important;
  gap: 6px;
  border-radius: 9px;
  font-size: 12.5px;
  font-weight: 500;
  color: var(--text);
  background: var(--bg);
  border: 1px solid var(--stroke);
  box-shadow: 0 1px 2px #00000008;
}
.clip-sec-btn:enabled:hover {
  background: var(--hover) !important;
  border-color: var(--dim);
}
.clip-sec-btn.compact {
  height: 26px;
  min-height: 26px !important;
  padding: 0 9px !important;
  font-size: 12px;
}
.clip-sec-btn svg {
  width: 15px;
  height: 15px;
  color: var(--second);
}
.clip-insert-btn {
  height: 32px;
  min-height: 32px !important;
  padding: 0 13px !important;
  border-radius: 9px;
  font-size: 12.5px;
}
.clip-local-hint {
  margin: 0;
  padding: 8px 0 0;
  border-top: 1px solid var(--line);
  font-size: 12px;
  line-height: 1.5;
  color: var(--dim);
}
.clip-empty-inner {
  display: flex;
  flex-direction: column;
  align-items: center;
  text-align: center;
  gap: 5px;
  padding: 16px 8px;
}
.clip-empty-inner svg {
  width: 24px;
  height: 24px;
  color: var(--dim);
  opacity: 0.7;
  margin-bottom: 2px;
}
.clip-empty-inner strong {
  font-size: 13.5px;
  font-weight: 500;
  color: var(--second);
}
.clip-empty-inner small {
  font-size: 12px;
  color: var(--dim);
  line-height: 1.5;
}
.clip-publish-grid {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 8px;
}
.clip-publish-btn {
  height: 38px;
  min-height: 38px !important;
  width: 100%;
  justify-content: center;
  font-size: 13px;
  background: var(--side);
}
.clip-devices-bar {
  width: 100%;
  min-height: 40px !important;
  padding: 8px 12px !important;
  border-radius: 11px;
  background: var(--side);
  border: 1px solid var(--line);
  font-size: 12.5px;
  color: var(--second);
  text-align: left;
}
.clip-devices-bar:hover {
  background: var(--hover) !important;
  color: var(--text);
}
.clip-devices-bar svg {
  width: 15px;
  height: 15px;
  color: var(--dim);
}
.clip-bar-dot {
  width: 7px;
  height: 7px;
  border-radius: 50%;
  flex: none;
  background: var(--dim);
  opacity: 0.6;
}
.clip-bar-dot.online {
  background: var(--green);
  opacity: 1;
}
</style>
