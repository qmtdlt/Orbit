<script setup lang="ts">
import { computed, onMounted, onBeforeUnmount, ref, watch } from 'vue'
import { invoke } from '@tauri-apps/api/core'
import {
  IconPlus,
  IconChevronRight,
  IconChevronLeft,
  IconX,
  IconExternalLink,
  IconSettings,
  IconVolume,
  IconBolt,
  IconDevices,
  IconShieldCheck,
  IconChartPie,
  IconClipboard,
  IconMailOpened,
} from '@tabler/icons-vue'
import {
  hosts,
  makeHost,
  refresh,
  persist,
  notify,
  policies,
  wait,
  type Host,
  type Device,
  removeHost,
  openShell,
  shellTabs,
} from './workspace'
import SpacePanel from './SpacePanel.vue'
import UsagePanel from './UsagePanel.vue'
import Preferences from './Preferences.vue'
import ClipboardPanel from './ClipboardPanel.vue'
import ClipboardSettings from './ClipboardSettings.vue'
import { sharing } from './clipboard'
import { backgroundSync, pause, roster, inviting, renameHost, syncSpace } from './space'
import { computerKind, defaultClientName } from './deviceKind'
import DeviceIcon from './DeviceIcon.vue'
import mark from './assets/orbit.png'

const props = defineProps<{ initial?: Host; add?: boolean; incoming?: string; accept?: boolean }>()
const emit = defineEmits<{ close: [] }>()
const titles = {
  prefs: '通用',
  voice: '语音与朗读',
  prompts: '快捷提示词',
  list: '我的电脑',
  space: '设备与授权',
  clipboard: '共享剪贴板',
  usage: '用量与限额',
  pair: '添加电脑',
  settings: '电脑设置',
  forget: '移除电脑',
}
const categories = [
  {
    label: '偏好设置',
    items: [
      { id: 'prefs', icon: IconSettings, color: '#858b98' },
      { id: 'voice', icon: IconVolume, color: '#ed5454' },
      { id: 'prompts', icon: IconBolt, color: '#ef9423' },
    ],
  },
  {
    label: '连接与用量',
    items: [
      { id: 'list', icon: IconDevices, color: '#3286ec' },
      { id: 'space', icon: IconShieldCheck, color: '#30a66b' },
      { id: 'clipboard', icon: IconClipboard, color: '#5e4fd1' },
      { id: 'usage', icon: IconChartPie, color: '#8466de' },
    ],
  },
] as const
type Category = (typeof categories)[number]['items'][number]['id']
type Mode = Category | 'pair' | 'settings' | 'forget'
const dialog = ref<HTMLDialogElement>()
const clipboardOpen = ref(false)
const content = ref<HTMLElement>()
onMounted(() => {
  dialog.value?.showModal()
  if (document.activeElement?.closest('.settings-nav')) {
    dialog.value?.focus({ preventScroll: true })
  }
})
const mode = ref<Mode>(props.accept ? 'space' : props.add ? 'pair' : props.initial ? 'settings' : 'prefs')
const host = ref<Host>()
const section = computed<Category>(() => {
  switch (mode.value) {
    case 'pair':
    case 'settings':
    case 'forget':
      return 'list'
    default:
      return mode.value
  }
})
const trail = ref<Mode[]>(props.add || props.initial ? ['list'] : [])
const spacePanel = ref<InstanceType<typeof SpacePanel>>()
const usagePanel = ref<InstanceType<typeof UsagePanel>>()
const locked = computed(
  () => busy.value || inviting.value || spacePanel.value?.busy || usagePanel.value?.working,
)
const subpage = computed(
  () => mode.value === 'space' && spacePanel.value?.page !== 'home' && !!spacePanel.value,
)
const heading = computed(() => (subpage.value ? spacePanel.value?.heading : titles[mode.value]))
watch(heading, () => content.value?.scrollTo(0, 0), { flush: 'post' })
function navigate(page: Mode, from?: Mode) {
  if (locked.value) return
  if (from) trail.value.push(from)
  else trail.value = []
  if (!from) host.value = undefined
  if (page === 'pair' && mode.value !== 'pair') link.value = ''
  if (page === 'space') {
    if (subpage.value) spacePanel.value?.home()
    accept.value = false
    incoming.value = ''
  }
  mode.value = page
}
function back() {
  if (subpage.value && !(accept.value && trail.value.length && spacePanel.value?.page === 'accept')) {
    spacePanel.value?.home()
    return
  }
  const target = trail.value.pop()
  if (target) mode.value = target
}
watch(mode, () => {
  message.value = ''
  clipboardOpen.value = false
})
const address = ref(''),
  accept = ref(props.accept),
  incoming = ref(props.incoming)
watch(
  () => props.incoming,
  (value) => {
    if (value) {
      trail.value = []
      incoming.value = value
      mode.value = 'space'
    }
  },
)
function workspace(join = false) {
  trail.value.push(mode.value)
  accept.value = join
  incoming.value = join && mode.value === 'pair' ? link.value.trim() : ''
  link.value = ''
  mode.value = 'space'
}
const name = ref(''),
  username = ref(''),
  port = ref(22),
  policy = ref<Device['policy']>('automatic')
// Keep an untouched name field in sync without replacing a draft being edited.
watch(
  () => host.value?.name,
  (next, previous) => {
    if (next && name.value === previous) name.value = next
  },
)
const link = ref(''),
  clientName = ref(defaultClientName)
const pending = ref(''),
  code = ref(''),
  busy = ref(false),
  message = ref('')
let disposed = false
function clearSsh() {
  username.value = ''
  port.value = 22
  address.value = ''
}
function edit(h: Host) {
  host.value = h
  address.value = h.manual || ''
  name.value = h.name
  username.value = h.user
  port.value = h.port
  policy.value = h.policy
  message.value = ''
  trail.value = ['list']
  mode.value = 'settings'
}
if (props.initial) edit(props.initial)
async function admin() {
  try {
    await invoke('open_admin')
  } catch (e) {
    message.value = String(e)
  }
}
async function pair(local: boolean) {
  if (!local && link.value.trim().startsWith('orbit://workspace/')) return workspace(true)
  if (!clientName.value.trim() || (!local && !link.value.trim())) return
  busy.value = true
  message.value = ''
  try {
    const request = await invoke<{ id: string; code: string }>('pair', {
      link: local ? null : link.value.trim(),
      name: clientName.value.trim(),
    })
    if (disposed) {
      await invoke('forget', { id: request.id })
      return
    }
    pending.value = request.id
    code.value = request.code
    link.value = ''
    if (local) void admin()
    for (let i = 0; i < 150; i++) {
      await wait(2000)
      if (disposed) return
      const result = await invoke<Device | null>('poll_pair', { id: request.id })
      if (disposed) return
      if (!result) continue
      if (hosts.value.some((h) => h.origin === result.origin)) {
        await invoke('forget', { id: request.id })
        throw new Error('这台电脑已在列表中。如要换用新授权，请先移除旧记录，再重新配对。')
      }
      pending.value = ''
      const h = makeHost(result)
      hosts.value.push(h)
      persist()
      void refresh(h).then(backgroundSync)
      emit('close')
      return
    }
    throw new Error('确认已超时，请重新配对')
  } catch (e) {
    if (pending.value) void invoke('forget', { id: pending.value }).catch(() => {})
    pending.value = ''
    code.value = ''
    message.value = String(e)
  } finally {
    busy.value = false
  }
}
onBeforeUnmount(() => {
  disposed = true
  if (pending.value) void invoke('forget', { id: pending.value }).catch(() => {})
})
async function save(connect = false) {
  const h = host.value
  if (!h) return
  const nickname = name.value.trim()
  if ([...nickname].length > 50 || /[\u0000-\u001f\u007f-\u009f]/.test(nickname)) {
    message.value = '电脑名称最多 50 个字符，不能包含控制字符'
    return
  }
  if (!h.local && (!Number.isInteger(port.value) || port.value < 1 || port.value > 65535)) {
    message.value = '请填写 1 到 65535 之间的端口'
    return
  }
  if (connect && !username.value.trim()) {
    message.value = '请输入远程电脑上的 SSH 用户名'
    return
  }
  const changed =
    address.value.trim() !== (h.manual || '') ||
    h.policy !== policy.value ||
    h.user !== username.value.trim() ||
    h.port !== port.value
  if (changed && shellTabs.value.some((s) => s.id === h.id)) {
    message.value = '请先关闭该电脑的 SSH 标签，再修改通讯方式或登录信息。'
    return
  }
  if (address.value.trim() !== (h.manual || '')) {
    try {
      await invoke('manual_lan', { id: h.id, address: address.value.trim() })
    } catch (e) {
      message.value = String(e)
      return
    }
  }
  const renamed = nickname !== h.name
  if (renamed) renameHost(h, nickname)
  Object.assign(h, {
    manual: address.value.trim(),
    user: username.value.trim(),
    port: port.value,
    policy: policy.value,
  })
  persist()
  if (connect) openShell(h)
  if (changed) void refresh(h)
  if (renamed && h.workspaceLabel && !inviting.value) void syncSpace().catch(notify)
  else backgroundSync()
  emit('close')
}
async function forget() {
  const h = host.value
  if (!h) return
  try {
    if (h.shared && roster.value) await pause(h.shared, true)
    await removeHost(h)
    emit('close')
  } catch (e) {
    message.value = String(e)
  }
}
</script>
<template>
  <dialog
    class="settings-window"
    ref="dialog"
    tabindex="-1"
    aria-labelledby="settings-heading"
    @cancel.prevent="emit('close')"
    @click.self="emit('close')"
  >
    <div class="settings-shell">
      <nav class="settings-nav" aria-label="设置分类">
        <div class="settings-brand"><img :src="mark" alt="Orbit" />设置</div>
        <div class="settings-menu">
          <div v-for="group in categories" :key="group.label">
            <h3>{{ group.label }}</h3>
            <button
              v-for="page in group.items"
              :key="page.id"
              :aria-current="section === page.id ? 'page' : undefined"
              :disabled="locked"
              @click="navigate(page.id)"
            >
              <span class="setting-symbol" :style="{ backgroundColor: page.color }"
                ><component :is="page.icon"
              /></span>
              {{ titles[page.id] }}
            </button>
          </div>
        </div>
        <button class="admin-link" @click="admin">本机 Core 管理页<IconExternalLink /></button>
      </nav>
      <div class="settings-pane">
        <div class="settings-bar">
          <button
            v-if="trail.length || subpage"
            :disabled="locked"
            class="icon"
            title="返回"
            aria-label="返回"
            @click="back"
          >
            <IconChevronLeft />
          </button>
          <h2 id="settings-heading" class="grow cut">{{ heading }}</h2>
          <button v-if="mode === 'clipboard' && sharing.enabled" type="button" @click="clipboardOpen = true">
            查看内容
          </button>
          <button class="icon" aria-label="关闭设置" title="关闭设置" @click="emit('close')">
            <IconX />
          </button>
        </div>
        <div ref="content" class="settings-content">
          <Preferences
            v-if="mode === 'prefs' || mode === 'voice' || mode === 'prompts'"
            :page="mode"
            @open="navigate($event, 'prefs')"
          />
          <SpacePanel ref="spacePanel" v-else-if="mode === 'space'" :incoming="incoming" :accept="accept" />
          <ClipboardSettings v-else-if="mode === 'clipboard'" in-settings />
          <template v-else-if="mode === 'usage'">
            <UsagePanel ref="usagePanel" v-if="hosts.length" :initial="host" />
            <div v-else class="setting-card empty-setting">
              <IconChartPie /><strong>还没有连接电脑</strong>
              <p>连接电脑后，就能在这里查看 Codex 和 Antigravity 的剩余额度。</p>
              <button class="primary" @click="navigate('pair', 'usage')">添加电脑</button>
            </div>
          </template>
          <template v-else-if="mode === 'list'">
            <h3>已添加的电脑</h3>
            <div class="setting-card">
              <button class="setting-line route-row" v-for="h in hosts" :key="h.id" @click="edit(h)">
                <DeviceIcon :kind="computerKind(h.info.os || h.os, h.name)" />
                <span class="setting-copy"
                  ><strong>{{ h.name }}</strong
                  ><small
                    >{{ h.local ? '本机' : policies[h.policy] }} ·
                    {{ h.shared ? '工作空间共享' : '独立配对' }}</small
                  ></span
                >
                <span class="setting-status"
                  ><i class="dot" :class="{ offline: !h.route }"></i
                  >{{ h.revoked ? '授权失效' : h.route || (h.loading ? '连接中' : '离线') }}</span
                ><IconChevronRight />
              </button>
              <div v-if="!hosts.length" class="setting-line">
                <span class="setting-copy"
                  ><strong>还没有添加电脑</strong
                  ><small>可以配对本机或远程电脑，也可以通过邀请加入工作空间。</small></span
                >
              </div>
              <button class="setting-line route-row add-row" @click="navigate('pair', 'list')">
                <IconPlus />添加电脑
              </button>
            </div>
            <p v-if="hosts.length" class="setting-note">选择一台电脑，修改名称、通讯方式或 SSH 登录信息。</p>
            <h3>工作空间</h3>
            <div class="setting-card">
              <button class="setting-line route-row" @click="workspace(!roster)">
                <span class="setting-copy"
                  ><strong>{{ roster ? '设备与授权' : '接受邀请' }}</strong
                  ><small>{{
                    roster ? '管理共享电脑和客户端权限' : '粘贴邀请链接，或扫描二维码'
                  }}</small></span
                ><IconChevronRight />
              </button>
            </div>
          </template>
          <template v-else-if="mode === 'pair'">
            <template v-if="code">
              <div class="setting-card empty-setting">
                <strong>等待电脑批准配对</strong>
                <div class="pair-code">{{ code }}</div>
                <p>请在目标电脑的 Core 管理页核对确认码。需要发送消息时，请勾选「允许提问」。</p>
              </div>
            </template>
            <template v-else>
              <h3>工作空间邀请</h3>
              <div class="setting-card">
                <button class="setting-line route-row" :disabled="busy" @click="workspace(true)">
                  <IconMailOpened class="setting-device" /><span class="setting-copy"
                    ><strong>接受邀请</strong
                    ><small>使用其他设备分享的链接或二维码，同步共享电脑。</small></span
                  ><IconChevronRight />
                </button>
              </div>
              <h3>独立配对</h3>
              <div class="setting-card">
                <label class="setting-line"
                  >此客户端名称<input v-model="clientName" maxlength="32" :disabled="busy"
                /></label>
                <button
                  v-if="!hosts.some((h) => h.local)"
                  class="setting-line route-row"
                  :disabled="busy || !clientName.trim()"
                  @click="pair(true)"
                >
                  <span class="grow">配对此电脑上的 Core</span><IconChevronRight />
                </button>
                <div class="setting-block">
                  <label
                    >远程配对链接<input
                      type="password"
                      v-model="link"
                      :disabled="busy"
                      autocomplete="off"
                      placeholder="https://…/#pair=…"
                      @keyup.enter="!busy && pair(false)"
                  /></label>
                  <p>在目标电脑上打开 <code>http://127.0.0.1:47822</code>，生成并复制配对链接。</p>
                </div>
              </div>
              <div class="setting-actions">
                <button
                  class="primary"
                  :disabled="busy || !link.trim() || !clientName.trim()"
                  @click="pair(false)"
                >
                  {{ busy ? '正在连接…' : '申请远程配对' }}
                </button>
              </div>
            </template>
          </template>
          <template v-else-if="mode === 'settings' && host">
            <h3>电脑信息</h3>
            <div class="setting-card">
              <label class="setting-line">
                电脑名称<input v-model="name" :placeholder="host.info.name" />
              </label>
              <div class="setting-line">
                Core 地址<span class="setting-value">{{ host.origin }}</span>
              </div>
              <template v-if="!host.local">
                <label class="setting-line"
                  >通讯方式<select v-model="policy">
                    <option v-for="(title, key) in policies" :key="key" :value="key">{{ title }}</option>
                  </select></label
                >
                <label v-if="policy !== 'tailscaleOnly'" class="setting-line"
                  >局域网地址<input v-model="address" placeholder="自动发现，或输入 IPv4"
                /></label>
              </template>
            </div>
            <p v-if="host.workspaceLabel" class="setting-note">
              名称会同步到工作空间的其他设备。清空后恢复电脑原名。
              <span v-if="host.workspaceLabel.pending !== undefined">名称待同步。</span>
            </p>
            <template v-if="!host.local">
              <h3>远程终端 · SSH</h3>
              <div class="setting-card">
                <label class="setting-line"
                  >用户名<input v-model="username" autocomplete="off" placeholder="远程系统账户"
                /></label>
                <label class="setting-line"
                  >端口<input v-model.number="port" type="number" min="1" max="65535"
                /></label>
                <div v-if="username || address || port !== 22" class="setting-line">
                  <button class="text-action" @click="clearSsh">清除 SSH 配置及手动地址</button>
                </div>
              </div>
              <p class="setting-note">
                首次连接请核对主机指纹，密码在终端输入。清除配置会保留系统已信任的指纹。
              </p>
            </template>
            <div class="setting-actions">
              <button v-if="!host.local" class="secondary" @click="save(true)">保存并打开 SSH</button>
              <button class="primary" @click="save()">保存</button>
            </div>
            <h3>管理</h3>
            <div class="setting-card">
              <button class="setting-line route-row" @click="navigate('usage', 'settings')">
                用量与限额<IconChevronRight />
              </button>
              <button class="setting-line route-row" @click="workspace()">
                设备与授权<IconChevronRight />
              </button>
              <button class="setting-line route-row danger" @click="navigate('forget', 'settings')">
                移除电脑…<IconChevronRight />
              </button>
            </div>
          </template>
          <template v-else-if="mode === 'forget'">
            <div class="setting-card setting-block">
              <strong>移除「{{ host?.name }}」？</strong>
              <p>
                将删除本机的配对凭据和未发送的草稿，并关闭该电脑的终端和对话。要撤销服务端授权，请在目标电脑管理页操作。
              </p>
            </div>
            <div class="setting-actions">
              <button class="secondary" @click="back">取消</button
              ><button class="secondary danger" @click="forget">确认移除</button>
            </div>
          </template>
          <div class="alert" role="alert" v-if="message">{{ message }}</div>
        </div>
      </div>
    </div>
  </dialog>
  <ClipboardPanel v-if="clipboardOpen" from-settings @close="clipboardOpen = false" />
</template>
<style src="./settings.css"></style>
