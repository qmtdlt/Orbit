<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { IconChevronDown, IconClipboard, IconDevices } from '@tabler/icons-vue'
import DeviceIcon from './DeviceIcon.vue'
import { clientKind } from './deviceKind'
import { policies } from './workspace'
import { localKey, roster } from './space'
import { fingerprint } from './roster'
import {
  sharing,
  updateSharing,
  clipMembers,
  clipStatus,
  clipError,
  clipReady,
  allowedAddress,
  type RouteChoice,
} from './clipboard'

const props = defineProps<{ inSettings?: boolean }>()

const error = ref('')
const saving = ref(false)
const pendingEnable = ref(false)
const expandedKey = ref('')
const editPolicy = ref<RouteChoice['policy']>('automatic')
const editAddress = ref('')

const enabled = computed(() => sharing.value.enabled || pendingEnable.value)
const online = computed(() => Object.keys(clipStatus.value.links).length)
const activeCount = computed(() => Object.keys(sharing.value.peers).length)
const hasPaused = computed(() => Object.keys(sharing.value.paused ?? {}).length > 0)

watch([clipReady, localKey], () => {
  error.value = ''
  pendingEnable.value = false
  expandedKey.value = ''
})

function activePeer(key: string): RouteChoice | undefined {
  return sharing.value.peers[key]
}

function pausedPeer(key: string): RouteChoice | undefined {
  return sharing.value.paused?.[key]
}

function isActive(key: string) {
  return !!activePeer(key)
}

function isPaused(key: string) {
  return !!pausedPeer(key)
}

function openEditor(key: string) {
  if (expandedKey.value === key) {
    expandedKey.value = ''
    error.value = ''
    return
  }
  const route = activePeer(key) ?? pausedPeer(key) ?? { policy: 'automatic', address: '' }
  editPolicy.value = route.policy
  editAddress.value = route.address
  expandedKey.value = key
  error.value = ''
}

function validPeers(source: Record<string, RouteChoice>) {
  const memberIds = new Set(clipMembers.value.map((m) => m.key))
  const out: Record<string, RouteChoice> = {}
  for (const [key, peer] of Object.entries(source)) {
    if (memberIds.has(key)) out[key] = { ...peer }
  }
  return out
}

async function persist(
  nextEnabled: boolean,
  nextPeers: Record<string, RouteChoice>,
  nextPaused?: Record<string, RouteChoice>,
) {
  saving.value = true
  try {
    error.value = ''
    const payload = {
      enabled: nextEnabled && Object.keys(nextPeers).length > 0,
      peers: nextPeers,
      ...(nextPaused && Object.keys(nextPaused).length ? { paused: nextPaused } : {}),
    }
    await updateSharing(payload)
  } catch (e) {
    error.value = String(e)
  } finally {
    saving.value = false
  }
}

async function toggleMaster() {
  if (!clipReady.value || saving.value) return
  error.value = ''
  const peers = validPeers(sharing.value.peers)
  const paused = sharing.value.paused ? { ...sharing.value.paused } : undefined
  if (enabled.value) {
    pendingEnable.value = false
    expandedKey.value = ''
    if (sharing.value.enabled) await persist(false, peers, paused)
  } else {
    if (Object.keys(peers).length > 0) {
      pendingEnable.value = false
      await persist(true, peers, paused)
    } else {
      pendingEnable.value = true
    }
  }
}

async function togglePeer(key: string) {
  if (!clipReady.value || saving.value) return
  error.value = ''
  if (isPaused(key)) {
    openEditor(key)
    return
  }
  const peers = validPeers(sharing.value.peers)
  const paused = sharing.value.paused ? { ...sharing.value.paused } : undefined
  if (peers[key]) {
    delete peers[key]
    if (expandedKey.value === key) expandedKey.value = ''
    const hasLeft = Object.keys(peers).length > 0
    pendingEnable.value = !hasLeft
    await persist(hasLeft, peers, paused)
  } else {
    peers[key] = { policy: 'automatic', address: '' }
    pendingEnable.value = false
    await persist(true, peers, paused)
  }
}

async function onPolicyChange(key: string, value: RouteChoice['policy']) {
  editPolicy.value = value
  error.value = ''
  if (!isActive(key)) return
  const peers = validPeers(sharing.value.peers)
  const paused = sharing.value.paused ? { ...sharing.value.paused } : undefined
  peers[key] = { ...peers[key], policy: value }
  await persist(sharing.value.enabled || pendingEnable.value, peers, paused)
}

const routeDirty = computed(() => {
  const key = expandedKey.value
  if (!key) return false
  const saved = activePeer(key) ?? pausedPeer(key)
  if (!saved) return false
  return editAddress.value.trim() !== saved.address || editPolicy.value !== saved.policy
})

async function saveRoute(key: string) {
  if (!clipReady.value || saving.value) return
  const address = editAddress.value.trim()
  if (address && !allowedAddress(address)) {
    error.value = '请输入局域网或 Tailscale 的 IPv4 地址'
    return
  }
  const peers = validPeers(sharing.value.peers)
  const paused = sharing.value.paused ? { ...sharing.value.paused } : undefined
  if (paused) delete paused[key]
  peers[key] = { policy: editPolicy.value, address }
  pendingEnable.value = false
  await persist(true, peers, paused)
  editAddress.value = address
  if (!error.value && !isPaused(key)) expandedKey.value = ''
}

function routeHint(policy: RouteChoice['policy']) {
  if (policy === 'lanOnly') return '仅在同一局域网内自动发现，也可手动填写对方局域网 IPv4。'
  if (policy === 'tailscaleOnly') return '双方开启 Tailscale，任意一端填写对方 100.x.x.x 地址即可。'
  return '优先使用局域网；跨网时双方开启 Tailscale，任意一端填对方 IPv4 即可。'
}
</script>

<template>
  <div class="clip-settings" :class="{ 'in-settings': props.inSettings }">
    <div v-if="!roster" class="clip-empty-card">
      <div class="clip-empty-icon"><IconClipboard /></div>
      <strong>请先加入工作空间</strong>
      <p>在「设置 → 设备与授权」加入工作空间后，即可在可信设备之间直连共享剪贴板。</p>
    </div>
    <div v-else-if="!clipMembers.length" class="clip-empty-card">
      <div class="clip-empty-icon"><IconDevices /></div>
      <strong>暂无其他客户端</strong>
      <p>请先在「设置 → 设备与授权」邀请其他设备加入工作空间。</p>
    </div>
    <template v-else>
      <div v-if="clipError || error" class="alert" role="alert">{{ clipError || error }}</div>

      <div class="clip-card-group">
        <div class="clip-setting-row">
          <div class="clip-row-copy">
            <strong id="clip-master-label">开启共享剪贴板</strong>
            <small>检测本机新复制，并允许所选设备预览与取用最新内容</small>
          </div>
          <button
            type="button"
            role="switch"
            aria-labelledby="clip-master-label"
            :aria-checked="enabled"
            :disabled="!clipReady || saving"
            class="clip-switch"
            @click="toggleMaster"
          ></button>
        </div>
      </div>

      <template v-if="enabled || hasPaused">
        <div class="clip-section-head">
          <span>共享设备</span>
          <small v-if="sharing.enabled && activeCount">
            {{ online > 0 ? online + ' 台在线' : '等待连接' }}
          </small>
          <small v-else-if="pendingEnable && !activeCount" class="clip-need-peer">请至少开启一台设备</small>
        </div>
        <div class="clip-card-group">
          <div v-for="m in clipMembers" :key="m.key" class="clip-peer-item">
            <div class="clip-setting-row clip-peer-row">
              <button
                type="button"
                class="clip-peer-main"
                :disabled="!isActive(m.key) && !isPaused(m.key)"
                @click="(isActive(m.key) || isPaused(m.key)) && openEditor(m.key)"
              >
                <DeviceIcon :kind="clientKind(m.deviceKind, m.name)" :manager="m.key === roster.root" />
                <span class="clip-row-copy">
                  <strong class="cut">{{ m.name }}</strong>
                  <small class="clip-peer-meta">
                    <template v-if="isPaused(m.key)">
                      <i class="clip-status-dot warn"></i><span class="cut">已暂停 · 请确认连接方式</span>
                    </template>
                    <template v-else-if="isActive(m.key)">
                      <i class="clip-status-dot" :class="{ online: !!clipStatus.links[m.key] }"></i>
                      <span class="cut"
                        >{{ clipStatus.links[m.key] ? '在线 · ' + clipStatus.links[m.key] : '等待连接' }} ·
                        {{ policies[activePeer(m.key)!.policy]
                        }}{{ activePeer(m.key)!.address ? ' · ' + activePeer(m.key)!.address : '' }}</span
                      >
                    </template>
                    <span v-else class="cut">指纹 {{ fingerprint(m.key) }}</span>
                  </small>
                </span>
              </button>
              <button
                v-if="isActive(m.key) || isPaused(m.key)"
                type="button"
                class="icon clip-route-toggle"
                :title="expandedKey === m.key ? '收起连接设置' : '设置连接方式与地址'"
                :aria-label="m.name + ' 连接设置'"
                :aria-expanded="expandedKey === m.key"
                @click="openEditor(m.key)"
              >
                <IconChevronDown :class="{ open: expandedKey === m.key }" />
              </button>
              <button
                type="button"
                role="switch"
                :aria-label="'与 ' + m.name + ' 共享剪贴板'"
                :aria-checked="isActive(m.key)"
                :disabled="!clipReady || saving"
                class="clip-switch"
                @click="togglePeer(m.key)"
              ></button>
            </div>

            <div
              v-if="expandedKey === m.key && (isActive(m.key) || isPaused(m.key))"
              class="clip-route-editor"
            >
              <div class="clip-route-row">
                <select
                  :value="editPolicy"
                  aria-label="连接方式"
                  :disabled="saving"
                  @change="onPolicyChange(m.key, ($event.target as HTMLSelectElement).value as RouteChoice['policy'])"
                >
                  <option v-for="(title, key) in policies" :key="key" :value="key">{{ title }}</option>
                </select>
                <input
                  v-model="editAddress"
                  :disabled="saving"
                  :placeholder="
                    editPolicy === 'tailscaleOnly' ? '对方 Tailscale IPv4（100.x.x.x）' : '自动发现，或填对方 IPv4'
                  "
                  aria-label="对方客户端地址"
                  maxlength="15"
                  @keydown.enter.prevent="saveRoute(m.key)"
                />
                <button
                  v-if="routeDirty || isPaused(m.key)"
                  type="button"
                  class="primary clip-route-save"
                  :disabled="saving"
                  @click="saveRoute(m.key)"
                >
                  {{ isPaused(m.key) ? '恢复' : '保存' }}
                </button>
              </div>
              <small class="clip-route-hint">{{ routeHint(editPolicy) }}</small>
            </div>
          </div>
        </div>
      </template>

      <p class="clip-footnote">
        双方都需要开启对方。所选设备可预览并取用最新复制的内容（含未标记的密码），请仅对可信设备开启。单次上限 1
        GiB。
      </p>
    </template>
  </div>
</template>

<style scoped>
.clip-settings {
  display: flex;
  flex-direction: column;
  gap: 12px;
  min-width: 0;
}
.clip-empty-card {
  display: flex;
  flex-direction: column;
  align-items: center;
  text-align: center;
  gap: 8px;
  padding: 28px 20px;
  border-radius: 14px;
  background: var(--side);
  border: 1px solid var(--line);
}
.in-settings .clip-empty-card {
  background: var(--card, var(--bg));
  border-color: var(--hairline, var(--line));
}
.clip-empty-icon {
  width: 44px;
  height: 44px;
  border-radius: 12px;
  display: grid;
  place-items: center;
  background: var(--on);
  color: var(--on-text);
  margin-bottom: 2px;
}
.clip-empty-icon svg {
  width: 22px;
  height: 22px;
}
.clip-empty-card strong {
  font-size: 14.5px;
  font-weight: 600;
  color: var(--text);
}
.clip-empty-card p {
  margin: 0;
  padding: 0;
  font-size: 13px;
  line-height: 1.55;
  color: var(--dim);
  max-width: 320px;
}
.clip-section-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding: 2px 4px 0;
  font-size: 12.5px;
  font-weight: 600;
  color: var(--second);
}
.clip-section-head small {
  font-size: 12px;
  font-weight: 400;
  color: var(--dim);
}
.clip-section-head small.clip-need-peer {
  color: var(--purple);
}
.clip-card-group {
  border-radius: 13px;
  border: 1px solid var(--line);
  background: var(--side);
  overflow: hidden;
}
.in-settings .clip-card-group {
  background: var(--card, var(--bg));
  border-color: var(--hairline, var(--line));
}
.clip-peer-item + .clip-peer-item {
  border-top: 1px solid var(--line);
}
.clip-setting-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 12px 14px;
  min-height: 54px;
}
.clip-peer-row {
  padding: 8px 14px 8px 10px;
  gap: 6px;
}
.clip-settings button.clip-peer-main {
  flex: 1;
  min-width: 0;
  display: flex;
  align-items: center;
  justify-content: flex-start;
  gap: 10px;
  padding: 4px 6px;
  border-radius: 9px;
  text-align: left;
  min-height: 38px;
}
.clip-settings button.clip-peer-main:disabled {
  opacity: 1;
  cursor: default;
}
.clip-settings button.clip-peer-main:disabled:hover {
  background: transparent;
}
.clip-row-copy {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 2px;
}
.clip-row-copy strong {
  font-size: 14px;
  font-weight: 500;
  color: var(--text);
  line-height: 1.35;
}
.clip-row-copy small {
  font-size: 12px;
  color: var(--dim);
  line-height: 1.4;
}
.clip-peer-meta {
  display: flex;
  align-items: center;
  gap: 5px;
}
.clip-status-dot {
  width: 6px;
  height: 6px;
  border-radius: 50%;
  flex: none;
  background: var(--dim);
  opacity: 0.65;
}
.clip-status-dot.online {
  background: var(--green);
  opacity: 1;
}
.clip-status-dot.warn {
  background: var(--orange);
  opacity: 1;
}
.clip-route-toggle {
  width: 28px;
  height: 28px;
  border-radius: 7px;
  color: var(--dim);
}
.clip-route-toggle svg {
  width: 16px;
  height: 16px;
  transition: transform 0.16s;
}
.clip-route-toggle svg.open {
  transform: rotate(180deg);
}
.clip-switch {
  display: block;
  appearance: none;
  -webkit-appearance: none;
  flex: none;
  width: 38px;
  height: 23px;
  min-height: 23px !important;
  padding: 2px !important;
  border-radius: 14px;
  border: none;
  background: var(--stroke);
  transition: background-color 0.16s;
}
.clip-switch:hover {
  background: var(--stroke) !important;
  filter: brightness(0.96);
}
.clip-switch[aria-checked='true'],
.clip-switch[aria-checked='true']:hover {
  background: var(--green) !important;
}
.clip-switch::before {
  content: '';
  display: block;
  width: 19px;
  height: 19px;
  border-radius: 50%;
  background: #fff;
  box-shadow: 0 1px 3px #0003;
  transition: transform 0.16s;
}
.clip-switch[aria-checked='true']::before {
  transform: translateX(15px);
}
.clip-route-editor {
  padding: 10px 14px 12px 44px;
  border-top: 1px dashed var(--line);
  background: color-mix(in srgb, var(--bg) 55%, var(--side));
}
.clip-route-row {
  display: flex;
  align-items: center;
  gap: 8px;
}
.clip-route-row select {
  width: auto !important;
  flex: none;
  margin: 0 !important;
  padding: 6px 10px !important;
  font-size: 13px;
  background: var(--bg) !important;
  border: 1px solid var(--stroke) !important;
  border-radius: 8px;
  height: 34px;
}
.clip-route-row input {
  flex: 1;
  min-width: 0;
  width: auto !important;
  margin: 0 !important;
  padding: 6px 10px !important;
  font-size: 13px;
  background: var(--bg) !important;
  border: 1px solid var(--stroke) !important;
  border-radius: 8px;
  height: 34px;
}
.clip-route-save {
  flex: none;
  height: 34px;
  min-height: 34px !important;
  padding: 0 12px !important;
  font-size: 13px;
  border-radius: 8px;
}
.clip-route-hint {
  display: block;
  margin-top: 7px;
  font-size: 12px;
  color: var(--dim);
  line-height: 1.45;
}
.clip-footnote {
  margin: 2px 4px 0 !important;
  padding: 0 !important;
  font-size: 12px !important;
  line-height: 1.55 !important;
  color: var(--dim) !important;
}
</style>
