<script setup lang="ts">
import { copyText } from './clipboard'
import { computed, ref, watch, onBeforeUnmount } from 'vue'
import { Channel, invoke } from '@tauri-apps/api/core'
import QRCode from 'qrcode'
import { hosts, api, policies, type Host } from './workspace'
import {
  syncSpace,
  backgroundSync,
  roster,
  localKey,
  owner,
  syncing,
  spaceError,
  inviting,
  confirmed,
  statuses,
  hostFor,
  limits,
  share,
  paused,
  pause,
  leave,
  title,
  changeMember,
  invite,
  receive,
  joinSpace,
  authorize,
  type Access,
} from './space'
import {
  b64,
  accessModes,
  fingerprint,
  offer,
  requestKeys,
  code,
  parseJoin,
  link,
  unpack,
  openReply,
  sealReply,
  now,
  type Member,
  type Computer,
} from './roster'
import { confirmAction } from './confirm'
import { IconChevronRight, IconMailOpened, IconUserPlus } from '@tabler/icons-vue'
import LinkInput from './LinkInput.vue'
import DeviceIcon from './DeviceIcon.vue'
import { clientKind, computerKind, defaultClientName, deviceLabels } from './deviceKind'

const props = defineProps<{ incoming?: string; accept?: boolean }>()
const page = ref<'home' | 'accept' | 'invite' | 'legacy' | 'access' | 'member'>(
  props.accept ? 'accept' : 'home',
)
const text = ref(''),
  out = ref(''),
  qr = ref(''),
  info = ref(''),
  error = ref(''),
  busy = ref(false),
  prompt = ref(false)
const independent = computed(() => hosts.value.filter((h) => !h.shared))
const activeHosts = computed(() => roster.value?.hosts.filter((c) => !c.removed) || [])
const managerKind = computed(() => clientKind(roster.value?.ownerDeviceKind, '', owner.value))
const workspaceTitle = computed(() => {
  if (owner.value) return '本机是管理端'
  if (managerKind.value === 'client') return '已加入工作空间 · 管理端设备未知'
  return '已加入工作空间 · 管理端 ' + deviceLabels[managerKind.value]
})
function sharedComputerKind(c: Computer) {
  const host = hostFor(c)
  return computerKind(c.os || host?.info.os || host?.os, title(c))
}
const heading = computed(
  () =>
    ({
      home: '设备与授权',
      accept: '接受邀请',
      invite: '邀请客户端',
      legacy: '旧版申请与确认',
      access: '独立授权',
      member: '客户端权限',
    })[page.value],
)
defineExpose({ page, busy, heading, home: () => go('home') })
const name = ref(defaultClientName)
const member = ref<Member>(),
  device = ref<Host>(),
  entries = ref<Access[]>([])
const current = computed(() => roster.value?.clients.find((m) => m.key === member.value?.key))
let controller = new AbortController(),
  keys: ReturnType<typeof requestKeys> | undefined
const clock = ref(now())
const interval = window.setInterval(() => (clock.value = now()), 1000)
watch(clock, (t) => {
  if (keys && keys.join.expires <= t) {
    stopTransfer()
    out.value = ''
    info.value = '申请已过期，请重新生成'
  }
})
function showMember(m: Member) {
  member.value = m
  page.value = 'member'
}
function stopTransfer() {
  if (keys) void invoke('stop_transfer').catch(() => {})
  keys = undefined
}
function cancel() {
  stopTransfer()
  controller.abort()
  controller = new AbortController()
  out.value = ''
  busy.value = false
  inviting.value = false
}
onBeforeUnmount(() => {
  clearInterval(interval)
  cancel()
})
function go(p: typeof page.value) {
  cancel()
  text.value = ''
  info.value = ''
  error.value = ''
  prompt.value = false
  page.value = p
}
watch(
  () => props.incoming,
  (v) => {
    if (!v || busy.value) return
    if (v.startsWith('orbit://workspace/accept#') && keys) {
      text.value = v
      return
    }
    go(v.startsWith('orbit://workspace/invite#') ? 'accept' : 'legacy')
    text.value = v
  },
  { immediate: true },
)
watch(out, async (url) => {
  qr.value = ''
  if (!url || url.length > 2000) return
  const image = await QRCode.toDataURL(url, { width: 300, margin: 2, errorCorrectionLevel: 'L' }).catch(
    () => '',
  )
  if (out.value === url) qr.value = image
})
const invitation = computed(() => {
  if (!text.value) return
  try {
    return offer(text.value)
  } catch {
    return
  }
})
const legacyCode = computed(() => {
  try {
    return code(parseJoin(text.value))
  } catch {
    return ''
  }
})
const pendingCode = ref('')
async function run(work: (s: AbortSignal) => Promise<unknown>, auth = false) {
  if (busy.value) return
  const s = controller.signal
  busy.value = true
  info.value = ''
  error.value = ''
  try {
    if (auth) await invoke('authenticate')
    if (!s.aborted) await work(s)
  } catch (e) {
    if (!s.aborted) error.value = String(e)
  } finally {
    if (!s.aborted) {
      busy.value = false
      inviting.value = false
    }
  }
}
async function accept(s: AbortSignal) {
  if (roster.value) throw Error('此客户端已有工作空间，请先核对现有身份')
  inviting.value = true
  await receive(text.value, name.value, s)
  if (!s.aborted) {
    go('home')
    info.value = '已加入，请核对下方各台电脑的同步状态'
  }
}
async function send(s: AbortSignal) {
  inviting.value = true
  try {
    info.value = await invite(prompt.value, s, (url) => {
      if (!s.aborted) out.value = url
    })
  } finally {
    out.value = ''
    void syncSpace().catch((e) => (error.value = String(e)))
  }
}
async function old(s: AbortSignal) {
  if (owner.value) {
    const j = parseJoin(text.value)
    const packet = sealReply(j, await authorize(j, prompt.value))
    out.value = link('accept', packet)
    info.value = '正在尝试局域网回传…'
    const sent = await invoke<boolean>('deliver_reply', {
      transport: j.transport,
      packet: b64(packet),
    }).catch(() => false)
    info.value = sent ? '已通过局域网发送，请在申请设备上核对指纹。' : '请将上面的确认链接发给申请设备。'
    backgroundSync()
  } else if (!keys) {
    keys = requestKeys(name.value)
    out.value = link('join', keys.join)
    pendingCode.value = code(keys.join)
    const currentKeys = keys
    const output = new Channel<string>()
    output.onmessage = (packet) => {
      if (currentKeys !== keys || busy.value || s.aborted) return
      try {
        openReply(currentKeys, packet)
        text.value =
          'orbit://workspace/accept#' + packet.replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '')
        void run(old)
      } catch {
        /* Ignore unrelated packets on the local network. */
      }
    }
    await invoke('listen_reply', { transport: keys.join.transport, output }).catch(
      (e) => (error.value = String(e)),
    )
    info.value = '请将申请链接交给管理端，核对码 ' + pendingCode.value + '。收到确认链接后粘贴到下方。'
  } else {
    const result = openReply(keys, unpack(text.value, 'accept'))
    if (
      (await confirmAction(
        '确认加入工作空间？',
        '请与管理端核对指纹 ' + fingerprint(result.roster.root),
        '加入',
      )) &&
      !s.aborted
    ) {
      if (!keys || keys.join.expires <= now()) throw Error('申请已过期')
      await joinSpace(result)
      go('home')
    }
  }
}
async function copy() {
  try {
    await copyText(out.value, true)
    info.value =
      '已复制，请只发给可信设备。' + (page.value === 'legacy' && keys ? '核对码 ' + pendingCode.value : '')
  } catch {
    error.value = '请手动选择并复制链接'
  }
}
async function access(h: Host, body?: object) {
  device.value = h
  if (!body) {
    entries.value = []
    page.value = 'access'
  }
  entries.value = ((await api<Access[]>(h, 'access', body)) || []).filter(
    (e) => !e.current && (!owner.value || !e.workspace),
  )
}
async function revoke(e: Access) {
  if (await confirmAction('撤销独立授权？', e.name + ' 将无法再连接 ' + device.value?.name, '撤销'))
    void run(() => access(device.value!, { id: e.id, revoke: true }), true)
}
async function remove(m: Member) {
  if (
    await confirmAction(
      '撤销客户端？',
      '「' + m.name + '」将失去所有共享电脑的访问权限，离线电脑在同步后生效。',
      '撤销',
    )
  )
    void run(async () => {
      await changeMember(m.key)
      go('home')
    }, true)
}
function setAccess(m: Member, h: Computer, event: Event) {
  const value = (event.target as HTMLSelectElement).value as keyof typeof accessModes
  ;(event.target as HTMLSelectElement).value = m.access?.[h.id] || 'inherit'
  return run(() => changeMember(m.key, { access: { ...m.access, [h.id]: value } }), true)
}
async function quit() {
  if (
    await confirmAction(
      '退出工作空间？',
      owner.value
        ? '将删除唯一管理密钥。请先在每台电脑解除工作空间信任，否则将无法继续管理。'
        : '会移除本机的共享电脑、已合并配对及其缓存，保留独立配对。',
      '退出',
    )
  )
    void run(() => leave(), owner.value)
}
function limit(c: Computer, m: Member) {
  const entry = limits[c.id]?.find((e) => e.memberKey === m.key)
  if (!entry) return '等待同步'
  if (entry.limit === 'blocked') return '电脑已撤销'
  if (entry.limit === 'local') return '电脑限制只读'
  if (entry.limit === 'remote') return '远程限制只读'
  return !entry.id ? '尚未连接' : entry.prompt ? '实际可提问' : '实际只读'
}
</script>
<template>
  <div v-if="spaceError" class="alert" role="alert">{{ spaceError }}</div>
  <fieldset :disabled="busy">
    <template v-if="page === 'home'">
      <div class="setting-heading">
        <h3>工作空间</h3>
        <button class="secondary" :disabled="syncing" @click="run(() => syncSpace())">
          {{ syncing ? '同步中…' : '立即同步' }}
        </button>
      </div>
      <div class="setting-card">
        <div class="setting-line" v-if="roster">
          <DeviceIcon :kind="managerKind" manager />
          <span class="setting-copy"
            ><strong>{{ workspaceTitle }}</strong
            ><small>指纹 {{ fingerprint(roster.root) }}</small></span
          >
          <span class="setting-value">版本 {{ roster.revision }}</span>
        </div>
        <button v-if="!roster" class="setting-line route-row" @click="go('accept')">
          <IconMailOpened class="setting-device" /><span class="setting-copy"
            ><strong>接受邀请</strong><small>粘贴邀请链接，或扫描二维码加入工作空间。</small></span
          ><IconChevronRight />
        </button>
        <button v-if="owner" class="setting-line route-row" @click="go('invite')">
          <IconUserPlus class="setting-device" /><span class="setting-copy">邀请客户端</span
          ><IconChevronRight />
        </button>
      </div>
      <p v-if="!hosts.length && !roster" class="setting-note">
        也可以先配对一台电脑，在电脑上授予管理权限后创建工作空间。
      </p>
      <template v-if="roster?.hosts.length">
        <h3>共享电脑</h3>
        <div class="setting-card">
          <div v-for="c in roster.hosts" :key="c.id" class="setting-line">
            <DeviceIcon :kind="sharedComputerKind(c)" />
            <span class="setting-copy"
              ><strong>{{ title(c) }}</strong>
              <small
                >{{ c.removed ? '已停止共享' : paused(c.id) ? '已暂停' : statuses[c.id] || '等待同步'
                }}{{ owner && confirmed[c.id] !== roster.revision ? ' · 更改尚未送达' : '' }}</small
              >
            </span>
            <button v-if="owner" class="secondary" @click="run(() => share(c.id, c.removed), true)">
              {{ c.removed ? '恢复共享' : '停止共享' }}
            </button>
            <button v-else-if="!c.removed" class="secondary" @click="run(() => pause(c.id, !paused(c.id)))">
              {{ paused(c.id) ? '恢复连接' : '暂停同步' }}
            </button>
          </div>
        </div>
      </template>
      <template v-if="independent.length">
        <h3>独立配对的电脑</h3>
        <div class="setting-card">
          <div v-for="h in independent" :key="h.id" class="setting-line">
            <DeviceIcon :kind="computerKind(h.info.os || h.os, h.name)" />
            <span class="setting-copy">{{ h.name }}</span>
            <button v-if="h.info.manageAccess" class="secondary" @click="run(() => access(h))">
              独立授权
            </button>
            <button
              v-if="
                (!roster || owner) &&
                h.info.workspaceHost &&
                !h.info.workspaceOwner &&
                !h.info.workspaceEnroll
              "
              class="secondary"
              @click="run(() => syncSpace(h.info.workspaceHost), true)"
            >
              {{ roster ? '申请信任' : '创建工作空间' }}
            </button>
          </div>
        </div>
      </template>
      <template v-if="roster">
        <h3>客户端 · {{ roster.clients.length }}</h3>
        <div class="setting-card">
          <component
            :is="owner ? 'button' : 'div'"
            v-for="m in roster.clients"
            :key="m.key"
            class="setting-line"
            :class="{ 'route-row': owner }"
            @click="owner && showMember(m)"
          >
            <DeviceIcon :kind="clientKind(m.deviceKind, m.name, m.key === localKey)" />
            <span class="setting-copy">{{ m.name }}{{ m.key === localKey ? ' · 本机' : '' }}</span>
            <span class="setting-value">{{ m.prompt ? '允许提问' : '只读' }}</span
            ><IconChevronRight v-if="owner" />
          </component>
        </div>
        <p class="setting-note">单机限制优先。离线电脑收到变更后才会生效。SSH 仍需单独登录。</p>
      </template>
      <h3>其他操作</h3>
      <div class="setting-card">
        <button v-if="owner || !roster" class="setting-line route-row" @click="go('legacy')">
          旧版申请与确认链接<IconChevronRight />
        </button>
        <button v-if="roster" class="setting-line route-row danger" @click="quit">退出工作空间…</button>
      </div>
    </template>
    <template v-else-if="page === 'member' && current">
      <h3>{{ current.name }}</h3>
      <div class="setting-card">
        <div class="setting-line">
          <span id="default-prompt">默认允许提问</span>
          <button
            role="switch"
            aria-labelledby="default-prompt"
            :aria-checked="current.prompt"
            class="permission-switch"
            @click="run(() => changeMember(current!.key, { prompt: !current!.prompt }), true)"
          ></button>
        </div>
      </div>
      <template v-if="activeHosts.length">
        <h3>单台电脑权限</h3>
        <div class="setting-card">
          <label v-for="c in activeHosts" :key="c.id" class="setting-line">
            <span class="setting-copy"
              >{{ title(c) }}<small>{{ limit(c, current) }}</small></span
            >
            <select
              :value="current.access?.[c.id] || 'inherit'"
              :disabled="hostFor(c)?.info.unifiedAccess !== '1'"
              @change="setAccess(current, c, $event)"
            >
              <option v-for="(label, id) in accessModes" :key="id" :value="id">{{ label }}</option>
            </select>
          </label>
        </div>
      </template>
      <div class="setting-card">
        <button class="setting-line route-row danger" @click="remove(current)">撤销客户端…</button>
      </div>
    </template>
    <template v-else-if="page === 'access' && device">
      <h3>{{ device.name }}</h3>
      <div class="setting-card">
        <div v-for="e in entries" :key="e.id" class="setting-line">
          <span class="setting-copy"
            >{{ e.name }}<small>{{ e.protected ? '管理端' : e.prompt ? '允许提问' : '只读' }}</small></span
          >
          <template v-if="!e.protected">
            <button
              class="secondary"
              :disabled="!e.prompt && !e.canAllow"
              @click="run(() => access(device!, { id: e.id, allow: !e.prompt }), true)"
            >
              {{ e.prompt ? '改为只读' : '允许提问' }}
            </button>
            <button class="secondary danger" @click="revoke(e)">撤销…</button>
          </template>
        </div>
        <div class="setting-line" v-if="!entries.length">
          {{ busy ? '正在加载授权…' : error ? '加载授权失败' : '没有其他独立授权' }}
        </div>
      </div>
    </template>
    <template v-else-if="page === 'accept' || page === 'legacy' || page === 'invite'">
      <h3>{{ page === 'invite' ? '邀请设置' : page === 'accept' ? '加入工作空间' : '申请与确认' }}</h3>
      <div class="setting-card">
        <label class="setting-line" v-if="!owner"
          >本机客户端名称<input v-model="name" maxlength="48"
        /></label>
        <label v-if="owner && page !== 'accept'" class="setting-line"
          >默认访问权限<select v-model="prompt">
            <option :value="false">只读</option>
            <option :value="true">允许提问</option>
          </select></label
        >
        <div v-if="page !== 'invite'" class="setting-block">
          <LinkInput
            v-model="text"
            :label="page === 'accept' ? '邀请链接' : owner ? '申请链接' : '确认链接'"
          />
        </div>
      </div>
      <p v-if="roster && (!owner || page === 'accept')" class="setting-note">
        {{ owner ? '本机已经是管理端，无法直接替换现有身份。' : '此设备已有工作空间，不能覆盖现有身份。' }}
      </p>
      <template v-if="page === 'accept'">
        <template v-if="invitation">
          <h3>核对邀请信息</h3>
          <div class="setting-card">
            <div class="setting-line">
              工作空间指纹<span class="setting-value">{{ fingerprint(invitation.root) }}</span>
            </div>
            <div class="setting-line">
              访问权限<span class="setting-value">{{ invitation.prompt ? '允许提问' : '只读' }}</span>
            </div>
            <div class="setting-line">
              {{ policies[invitation.policy] }}<span class="setting-value">{{ invitation.origin }}</span>
            </div>
          </div>
          <p class="setting-note" v-if="!busy">
            {{
              invitation.expires > clock
                ? invitation.expires - clock + ' 秒后过期'
                : '邀请已过期，请重新生成。'
            }}
          </p>
        </template>
        <p v-else class="setting-note">
          {{ text ? '邀请无效或已过期，请重新生成。' : '请在管理端生成邀请，接收期间保持管理端在线。' }}
        </p>
        <div class="setting-actions" v-if="!busy">
          <button
            class="primary"
            :disabled="!!roster || !invitation || invitation.expires <= clock || !name.trim()"
            @click="run(accept)"
          >
            确认加入
          </button>
        </div>
      </template>
      <template v-else-if="page === 'invite'">
        <p class="setting-note">链接两分钟有效，持有者可以加入。仅发给可信设备，并保持此窗口打开。</p>
        <div class="setting-actions" v-if="!out">
          <button class="primary" @click="run(send, true)">生成邀请</button>
        </div>
      </template>
      <template v-else>
        <p v-if="owner" class="setting-note">请核对申请设备上的确认码 {{ legacyCode }}</p>
        <div class="setting-actions">
          <button
            class="primary"
            :disabled="(!!roster && !owner) || (owner && !legacyCode)"
            @click="run(old, owner)"
          >
            {{ owner ? '核对并批准' : out ? '核对确认链接' : '生成申请链接' }}
          </button>
        </div>
      </template>
    </template>
  </fieldset>
  <template v-if="out">
    <h3>{{ page === 'invite' ? '邀请链接' : owner ? '确认链接' : '申请链接' }}</h3>
    <div class="setting-card setting-block">
      <img v-if="qr" class="qr" :src="qr" alt="工作空间二维码" />
      <div class="row">
        <input
          readonly
          aria-label="工作空间链接"
          :value="out"
          @focus="($event.target as HTMLInputElement).select()"
        /><button class="secondary" @click="copy">复制链接</button>
      </div>
    </div>
  </template>
  <p v-if="info" class="setting-note" role="status">{{ info }}</p>
  <p v-if="busy && !out && !info" class="setting-note" role="status">
    {{ page === 'accept' ? '等待授权，请回到管理端的邀请页查看加入申请，并保持双方在线。' : '正在处理…' }}
  </p>
  <div class="setting-actions" v-if="busy && inviting">
    <button class="secondary" @click="cancel">{{ page === 'accept' ? '取消加入' : '取消邀请' }}</button>
  </div>
  <div class="alert" role="alert" v-if="error">{{ error }}</div>
</template>
<style scoped>
.qr {
  display: block;
  margin: 0 auto 12px;
  width: min(230px, 100%);
  border-radius: 10px;
}
.row input[readonly] {
  margin: 0;
}
</style>
