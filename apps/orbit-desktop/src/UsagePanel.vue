<script setup lang="ts">
import { ref, watch } from 'vue'
import { api, hosts, agents, CoreError, type Host, type Agent } from './workspace'
import { confirmAction } from './confirm'
import { load, save } from './store'
interface Credit {
  id?: string
  title: string
  status?: string
  expiresAt?: number
}
interface Report {
  plan?: string
  updatedAt: number
  windows?: {
    group: string
    label: string
    remainingPercent?: number
    remainingAmount?: number
    resetsAt?: number
    windowDurationMins?: number
  }[]
  credits?: { group: string; balance?: string; unlimited: boolean }[]
  resets?: { availableCount: number; canReset: boolean; credits?: Credit[] }
}
const props = defineProps<{ initial?: Host }>()
const h = ref(props.initial || hosts.value[0]),
  provider = ref<Agent>('Codex'),
  report = ref<Report>(),
  loading = ref(false),
  working = ref(false),
  message = ref(''),
  issue = ref(''),
  used = ref<Record<string, string>>({})
defineExpose({ working })
let generation = 0
const date = (v: number) => new Date(v * 1000).toLocaleString()
async function fetchReport() {
  const n = ++generation,
    host = h.value
  if (!host) return
  loading.value = true
  issue.value = ''
  report.value = undefined
  try {
    const [r, credits] = await Promise.all([
      api<Report>(host, 'usage/' + provider.value.toLowerCase()),
      load<Record<string, string>>(host.id, 'resets'),
    ])
    if (n === generation) {
      report.value = r
      used.value = credits || {}
    }
  } catch (e) {
    if (n === generation) issue.value = String(e)
  } finally {
    if (n === generation) loading.value = false
  }
}
watch(
  [h, provider],
  () => {
    message.value = ''
    if (!agents(h.value).includes(provider.value)) provider.value = 'Codex'
    else void fetchReport()
  },
  { immediate: true },
)
const outcomes: Record<string, string> = {
  reset: '重置已完成，额度可能稍后更新',
  alreadyRedeemed: '该机会已经使用',
  nothingToReset: '当前无需重置，未消耗次数',
  noCredit: '没有可用重置次数',
}
async function redeem(c: Credit) {
  const id = c.id,
    host = h.value,
    resets = report.value?.resets
  if (!id || used.value[id] || working.value || !resets?.canReset || !resets.availableCount) return
  if (
    !(await confirmAction(
      '使用一次 Codex 用量重置？',
      host.name + ' · ' + c.title + '。剩余 ' + resets.availableCount + ' 次，使用后无法撤销。',
      '使用一次',
    ))
  )
    return
  working.value = true
  const idempotencyKey = crypto.randomUUID()
  let submitted = false
  try {
    used.value[id] = idempotencyKey
    await save(host.id, 'resets', used.value)
    submitted = true
    const reply = await api<{ outcome: string }>(host, 'usage/codex/reset', {
      confirmed: true,
      creditId: id,
      availableCount: resets.availableCount,
      idempotencyKey,
    })
    message.value = outcomes[reply.outcome] || '请核对重置结果'
    if (['nothingToReset', 'noCredit'].includes(reply.outcome)) delete used.value[id]
  } catch (e) {
    if (!submitted || (e instanceof CoreError && (e.status < 500 || e.status === 503))) {
      delete used.value[id]
      message.value = String(e)
    } else message.value = '结果待确认，请核对剩余次数，勿重复提交'
  } finally {
    await save(host.id, 'resets', used.value).catch((e) => (issue.value = String(e)))
    await fetchReport()
    working.value = false
  }
}
</script>
<template>
  <div class="setting-heading">
    <h3>查看用量</h3>
    <button class="secondary" :disabled="loading || working" @click="fetchReport">
      {{ loading ? '正在刷新…' : '刷新' }}
    </button>
  </div>
  <div class="setting-card">
    <label class="setting-line"
      >电脑<select v-model="h" :disabled="working">
        <option v-for="host in hosts" :key="host.id" :value="host">{{ host.name }}</option>
      </select></label
    >
    <label class="setting-line"
      >应用<select v-model="provider" :disabled="working">
        <option v-for="a in agents(h)" :key="a">{{ a }}</option>
      </select></label
    >
  </div>
  <p v-if="message" class="setting-note" role="status">{{ message }}</p>
  <p v-if="issue" class="alert" role="alert">{{ issue }}</p>
  <p v-if="working || loading" class="setting-note" role="status">
    {{ working ? '正在核对重置结果，请勿重复提交…' : '正在读取用量…' }}
  </p>
  <template v-if="report">
    <p class="setting-note">
      {{ report.plan ? report.plan + ' · ' : '' }}更新于 {{ date(report.updatedAt) }}
    </p>
    <template v-if="report.windows?.length || report.credits?.length">
      <h3>剩余额度</h3>
      <div class="setting-card numeric">
        <div class="setting-block" v-for="w in report.windows" :key="w.group + w.label">
          <div class="row">
            <strong class="grow">{{ w.group }} · {{ w.label }}</strong>
            <span v-if="w.remainingPercent != null">{{ +w.remainingPercent.toFixed(1) }}%</span>
            <span v-if="w.remainingAmount != null">{{ w.remainingAmount }}</span>
          </div>
          <progress
            v-if="w.remainingPercent != null"
            :aria-label="w.group + w.label + '剩余额度'"
            :value="w.remainingPercent"
            max="100"
          ></progress>
          <small v-if="w.resetsAt">{{ date(w.resetsAt) }} 重置</small>
        </div>
        <div class="setting-line" v-for="c in report.credits" :key="c.group">
          {{ c.group }}<span class="setting-value">{{ c.unlimited ? '不限量' : c.balance }}</span>
        </div>
      </div>
    </template>
    <p v-else class="setting-note">暂无额度数据。</p>
    <template v-if="report.resets">
      <h3>用量重置</h3>
      <div class="setting-card">
        <div class="setting-line">
          可用次数<span class="setting-value">{{ report.resets.availableCount }} 次</span>
        </div>
        <div class="setting-line" v-for="(c, i) in report.resets.credits" :key="c.id || i">
          <span class="setting-copy"
            >{{ c.title }}<small>{{ c.expiresAt ? date(c.expiresAt) + ' 到期' : c.status }}</small></span
          >
          <button
            class="secondary"
            v-if="c.id && report.resets.canReset"
            :disabled="working || !!used[c.id] || !report.resets.availableCount"
            @click="redeem(c)"
          >
            {{ used[c.id] ? '已提交' : '使用一次' }}
          </button>
        </div>
      </div>
      <p class="setting-note" v-if="!report.resets.canReset">重置需要具备提问权限的管理设备。</p>
    </template>
  </template>
</template>
<style scoped>
progress {
  display: block;
  width: 100%;
  height: 8px;
  accent-color: var(--accent);
  margin: 8px 0;
}
</style>
