<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { invoke } from '@tauri-apps/api/core'
import { IconFile, IconPhoto, IconTypography, IconChevronRight, IconFolder } from '@tabler/icons-vue'
import Modal from './Modal.vue'
import DeviceIcon from './DeviceIcon.vue'
import { clientKind } from './deviceKind'
import { hosts, notify, policies } from './workspace'
import { localKey, roster } from './space'
import { fingerprint } from './roster'
import {
  sharing,
  updateSharing,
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
  allowedAddress,
} from './clipboard'

defineProps<{ insert?: boolean; blocked?: string }>()
const emit = defineEmits<{ close: []; insert: [] }>()
const draft = ref(structuredClone(sharing.value))
const error = ref('')
const saving = ref(false)
const online = computed(() => Object.keys(clipStatus.value.links).length)
const selecting = computed(() => Object.keys(draft.value.peers).length)
const editing = ref(!sharing.value.enabled)
watch([clipReady, localKey], () => {
  draft.value = structuredClone(sharing.value)
  editing.value = !sharing.value.enabled
})
watch([() => remoteItem.value?.id, clipProblem], () => void previewLatest(), { immediate: true })
function toggle(key: string) {
  if (draft.value.peers[key]) delete draft.value.peers[key]
  else draft.value.peers[key] = { address: '', policy: 'automatic' }
}
async function commit() {
  const peers: typeof draft.value.peers = Object.fromEntries(
    Object.entries(draft.value.peers).map(([key, p]) => [key, { ...p }]),
  )
  for (const key of Object.keys(peers)) {
    const peer = peers[key]
    if (!draft.value.enabled || !clipMembers.value.some((m) => m.key === key)) {
      delete peers[key]
      continue
    }
    peer.address = peer.address.trim()
    if (peer.address && !allowedAddress(peer.address)) {
      error.value = '请输入局域网或 Tailscale 的 IPv4 地址'
      return
    }
    if (peer.host && !hosts.value.some((h) => h.id === peer.host && !h.revoked)) {
      error.value = '关联电脑已不可用，请重新选择通讯方式'
      return
    }
  }
  saving.value = true
  try {
    error.value = ''
    await updateSharing({ enabled: draft.value.enabled, peers })
    draft.value = structuredClone(sharing.value)
    editing.value = !draft.value.enabled
  } catch (e) {
    error.value = String(e)
  } finally {
    saving.value = false
  }
}
function clearClip() {
  void invoke('clip_clear').catch(notify)
}
</script>
<template>
  <Modal title="共享剪贴板" :badge="sharing.enabled ? online + ' 台在线' : undefined" @close="emit('close')">
    <div class="clip-panel">
      <p v-if="!roster">请在「设置 → 设备与授权」加入工作空间，再选择共享设备。</p>
      <p v-else-if="!clipMembers.length">请先在「设备与授权」邀请其他客户端。</p>
      <template v-else>
        <div v-if="clipError || error" class="alert" role="alert">{{ clipError || error }}</div>
        <template v-if="sharing.enabled">
          <div v-if="clipItem" class="clip-current">
            <div class="row">
              <img v-if="remoteItem?.kind === 'image' && clipPreview" :src="clipPreview" alt="图片预览" />
              <IconPhoto v-else-if="clipItem.kind === 'image'" />
              <IconFile v-else-if="clipItem.kind === 'file'" />
              <IconTypography v-else />
              <div class="grow">
                <strong>{{ itemTitle(clipItem) }}</strong>
                <small>{{ sourceName }} · {{ sizeText(clipItem.size) }}</small>
              </div>
              <button v-if="!clipBusy" @click="clearClip">清空</button>
            </div>
            <p v-if="remoteItem?.kind === 'text' && clipPreview" class="clip-text">{{ clipPreview }}</p>
            <p v-if="clipBusy" class="row" role="status">
              已接收 {{ sizeText(progress) }} <button @click="cancelClip">取消</button>
            </p>
            <p v-else-if="clipProblem || clipStatus.notice" role="alert">
              {{ clipProblem || clipStatus.notice }}
            </p>
            <template v-else-if="remoteItem">
              <p v-if="previewError">{{ previewError }}</p>
              <p v-if="insert && blocked">{{ blocked }}，仍可另存到本机。</p>
              <div class="row clip-actions">
                <button
                  v-if="remoteItem.kind === 'text' && remoteItem.size <= 20 << 20"
                  @click="saveLatest('copy')"
                >
                  复制到本机
                </button>
                <button v-if="remoteItem.size <= limit" @click="saveLatest()">另存为…</button>
                <button v-if="insert" class="primary" :disabled="!!blocked" @click="emit('insert')">
                  {{ remoteItem.kind === 'text' ? '插入文字' : '添加到对话' }}
                </button>
              </div>
            </template>
            <p v-else>其他已授权设备可以从本机取用这条内容。</p>
          </div>
          <p v-else>{{ clipStatus.notice || '暂无共享内容。在已开启共享的设备上复制文字、图片或文件。' }}</p>
          <div class="row clip-buttons">
            <button :disabled="clipBusy" @click="invoke('clip_publish_current').catch(notify)">
              共享本机剪贴板
            </button>
            <button :disabled="clipBusy" @click="publishFile"><IconFolder />选择文件共享</button>
            <span class="grow"></span>
            <button :aria-expanded="editing" @click="editing = !editing">
              共享设备<IconChevronRight :class="{ rotated: editing }" />
            </button>
          </div>
        </template>
        <fieldset v-if="editing || !sharing.enabled" :disabled="!clipReady || saving">
          <label class="row clip-allow">
            <input type="checkbox" v-model="draft.enabled" /> 开启共享剪贴板
          </label>
          <p>
            双方都要选中对方。开启后会检测本机的新复制，所选设备能预览并取用最新内容，包括未标记的密码。请只选可信设备。
          </p>
          <template v-if="draft.enabled">
            <div v-for="m in clipMembers" :key="m.key" class="clip-member">
              <label class="row clip-allow">
                <input type="checkbox" :checked="!!draft.peers[m.key]" @change="toggle(m.key)" />
                <DeviceIcon :kind="clientKind(m.deviceKind, m.name)" :manager="m.key === roster.root" />
                <span class="grow"
                  >{{ m.name }}<small>{{ fingerprint(m.key) }}</small></span
                >
                <small>{{ clipStatus.links[m.key] || (sharing.peers[m.key] ? '未连接' : '') }}</small>
              </label>
              <div v-if="draft.peers[m.key]" class="clip-route">
                <select v-model="draft.peers[m.key].host" aria-label="关联电脑">
                  <option :value="undefined">单独选择通讯方式</option>
                  <option v-for="h in hosts.filter((x) => !x.revoked)" :key="h.id" :value="h.id">
                    沿用 {{ h.name }} · {{ policies[h.policy] }}
                  </option>
                </select>
                <select
                  v-if="!draft.peers[m.key].host"
                  v-model="draft.peers[m.key].policy"
                  aria-label="通讯方式"
                >
                  <option v-for="(title, key) in policies" :key="key" :value="key">{{ title }}</option>
                </select>
                <input
                  v-model="draft.peers[m.key].address"
                  placeholder="自动发现，或填写对方 IPv4"
                  aria-label="对方客户端地址"
                  maxlength="15"
                />
              </div>
            </div>
            <p>
              同一局域网自动发现。跨网络需开启 Tailscale，并在任意一端填写对方的 Tailscale IPv4。单次最多 1
              GiB。
            </p>
          </template>
          <div class="row clip-actions">
            <button class="primary" :disabled="draft.enabled && !selecting" @click="commit">保存</button>
          </div>
        </fieldset>
      </template>
    </div>
  </Modal>
</template>
<style scoped>
.clip-panel {
  display: grid;
  gap: 12px;
  padding: 1px 4px 4px;
  overflow-wrap: anywhere;
}
.clip-panel fieldset {
  padding: 0;
  border: none;
  min-width: 0;
}
.clip-panel small {
  display: block;
  color: var(--dim);
  font-size: 12px;
}
.clip-panel .clip-current {
  padding: 14px;
  background: var(--side);
  border-radius: 15px;
}
.clip-current img {
  width: 64px;
  height: 58px;
  object-fit: contain;
  border-radius: 8px;
}
.clip-panel p {
  margin: 7px 0;
  color: var(--second);
  padding: 0;
}
.clip-panel .clip-text {
  white-space: pre-wrap;
  max-height: 10em;
  overflow: auto;
  color: var(--text);
}
.clip-panel .clip-allow {
  display: flex;
  align-items: center;
  gap: 10px;
  color: var(--text);
  font-size: 14px;
  cursor: pointer;
}
.clip-allow input {
  width: 16px;
  height: 16px;
  margin: 0;
  accent-color: var(--purple);
}
.clip-member {
  border-top: 1px solid var(--line);
}
.clip-buttons {
  flex-wrap: wrap;
  gap: 4px;
}
.clip-route {
  margin: 0 0 12px 26px;
}
.clip-actions {
  flex-wrap: wrap;
  justify-content: flex-end;
  margin-top: 10px;
}
.rotated {
  transform: rotate(90deg);
}
</style>
