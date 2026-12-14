<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { invoke } from '@tauri-apps/api/core'
import { IconExternalLink } from '@tabler/icons-vue'
import { api, hosts, agents, CoreError, type Host, type Agent } from './workspace'
import { confirmAction } from './confirm'
import { load, save } from './store'
interface Credit {
  id?: string
  title: string
  status?: string
  expiresAt?: number
}
interface ApiSection {
  kind: string
  through?: number
  usd?: string
  error?: string
  models?: {
    model: string
    requests: number
    input?: number
    output?: number
    characters?: number
    seconds?: number
  }[]
}
const apiTitles: Record<string, string> = {
  costs: '本月组织费用',
  completions: '模型调用与实时语音',
  audio_transcriptions: '语音转写',
  audio_speeches: '传统语音合成',
}
interface Report {
  api?: { start: number; sections: ApiSection[] }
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
  provider = ref<Agent | 'OpenAI'>('Codex'),
  report = ref<Report>(),
  loading = ref(false),
  working = ref(false),
  message = ref(''),
  issue = ref(''),
  used = ref<Record<string, string>>({})
defineExpose({ working })
let generation = 0
const pad2 = (n: number) => String(n).padStart(2, '0')
function date(v: number) {
  const d = new Date(v * 1000)
  const nowYear = new Date().getFullYear()
  const md = `${d.getMonth() + 1}月${d.getDate()}日`
  const time = `${pad2(d.getHours())}:${pad2(d.getMinutes())}`
  return d.getFullYear() === nowYear ? `${md} ${time}` : `${d.getFullYear()}年${md} ${time}`
}
function dateRange(start: number, end?: number) {
  const s = new Date(start * 1000)
  const nowYear = new Date().getFullYear()
  const startPrefix = s.getFullYear() === nowYear ? '' : `${s.getFullYear()}年`
  const startText = `${startPrefix}${s.getMonth() + 1}月${s.getDate()}日`
  if (!end || end <= start) return startText
  const e = new Date(end * 1000)
  if (s.getFullYear() === e.getFullYear() && s.getMonth() === e.getMonth() && s.getDate() === e.getDate()) {
    return startText
  }
  if (s.getFullYear() === e.getFullYear() && s.getMonth() === e.getMonth()) {
    return `${startText} – ${e.getDate()}日`
  }
  const endPrefix = e.getFullYear() === s.getFullYear() ? '' : `${e.getFullYear()}年`
  return `${startText} – ${endPrefix}${e.getMonth() + 1}月${e.getDate()}日`
}
function formatUsd(raw: string) {
  const n = Number(raw)
  if (!Number.isFinite(n)) return '$' + raw
  if (n === 0) return '$0.00'
  const abs = Math.abs(n)
  const prefix = n < 0 ? '-$' : '$'
  if (abs >= 0.01) {
    return prefix + abs.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
  }
  if (abs >= 0.0001) {
    return prefix + abs.toLocaleString('en-US', { minimumFractionDigits: 4, maximumFractionDigits: 4 })
  }
  return n < 0 ? '-< $0.0001' : '< $0.0001'
}
function formatDuration(seconds: number) {
  const total = Math.max(0, Math.round(seconds))
  const hours = Math.floor(total / 3600)
  const mins = Math.floor((total % 3600) / 60)
  const secs = total % 60
  return hours > 0 ? `${hours}:${pad2(mins)}:${pad2(secs)}` : `${mins}:${pad2(secs)}`
}
function metricDetail(kind: string, m: NonNullable<ApiSection['models']>[number]) {
  const parts: string[] = []
  if (m.input != null && m.output != null) {
    parts.push(`输入 ${m.input.toLocaleString()} · 输出 ${m.output.toLocaleString()} tokens`)
  }
  if (m.seconds != null) {
    const prefix = kind === 'audio_transcriptions' ? '语音转写 · ' : '时长 '
    parts.push(prefix + formatDuration(m.seconds))
  }
  if (m.characters != null) {
    const prefix = kind === 'audio_speeches' ? '语音合成 · ' : ''
    parts.push(`${prefix}${m.characters.toLocaleString()} 字符`)
  }
  return parts.join(' · ')
}
const apiSummary = computed(() => {
  const apiReport = report.value?.api
  if (!apiReport) return undefined
  const costSection = apiReport.sections.find((s) => s.kind === 'costs')
  const usageSections = apiReport.sections.filter((s) => s.kind !== 'costs')
  const models = usageSections
    .flatMap((s) =>
      (s.models || []).map((m) => ({
        id: `${s.kind}:${m.model}`,
        model: m.model,
        requests: m.requests,
        detail: metricDetail(s.kind, m),
      })),
    )
    .sort((a, b) => (b.requests !== a.requests ? b.requests - a.requests : a.model.localeCompare(b.model)))
  const errors = usageSections
    .filter((s) => s.error)
    .map((s) => ({ kind: s.kind, title: apiTitles[s.kind] || s.kind, message: s.error! }))
  const usageThroughs = usageSections.filter((s) => !s.error && s.through).map((s) => s.through!)
  const allThroughs = apiReport.sections.filter((s) => !s.error && s.through).map((s) => s.through!)
  return {
    start: apiReport.start,
    costSection,
    models,
    errors,
    usageThrough: usageThroughs.length ? Math.max(...usageThroughs) : undefined,
    periodEnd: allThroughs.length ? Math.max(...allThroughs) : undefined,
  }
})
async function openReport(credits: boolean) {
  try {
    await invoke('open_api_report', { credits })
  } catch (e) {
    issue.value = String(e)
  }
}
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
      provider.value === 'Codex' ? load<Record<string, string>>(host.id, 'resets') : undefined,
    ])
    if (n === generation) {
      report.value = r
      used.value = credits || {}
    }
  } catch (e) {
    if (n === generation)
      issue.value =
        provider.value === 'OpenAI' && e instanceof CoreError && e.status === 404
          ? '请更新这台电脑上的 Orbit Core 以查看 OpenAI API 用量。'
          : String(e)
  } finally {
    if (n === generation) loading.value = false
  }
}
watch(
  [h, provider],
  () => {
    message.value = ''
    if (provider.value !== 'OpenAI' && !agents(h.value).includes(provider.value)) provider.value = 'Codex'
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
      >服务<select v-model="provider" :disabled="working">
        <option v-for="a in agents(h)" :key="a">{{ a }}</option>
        <option value="OpenAI">OpenAI API</option>
      </select></label
    >
  </div>
  <p v-if="message" class="setting-note" role="status">{{ message }}</p>
  <p v-if="issue" class="alert" role="alert">{{ issue }}</p>
  <p v-if="working || loading" class="setting-note" role="status">
    {{ working ? '正在核对重置结果，请勿重复提交…' : '正在读取用量…' }}
  </p>
  <template v-if="apiSummary">
    <div class="setting-card setting-block numeric cost-summary">
      <div class="cost-head">
        <span>本月组织费用</span>
        <span>{{ dateRange(apiSummary.start, apiSummary.periodEnd) }}</span>
      </div>
      <div v-if="apiSummary.costSection?.error" class="cost-muted" role="alert">
        {{ apiSummary.costSection.error }}
      </div>
      <strong v-else-if="apiSummary.costSection?.usd != null" class="cost-amount">
        {{ formatUsd(apiSummary.costSection.usd) }}
      </strong>
      <div v-else class="cost-muted">暂无账单数据</div>
      <small v-if="!apiSummary.costSection?.error && apiSummary.costSection?.through" class="cost-through">
        账单统计至 {{ date(apiSummary.costSection.through) }}
      </small>
    </div>

    <h3>模型用量</h3>
    <div class="setting-card numeric">
      <div v-if="!apiSummary.models.length && !apiSummary.errors.length" class="setting-line cost-muted">
        本月暂无模型调用记录
      </div>
      <template v-else>
        <div class="setting-line" v-for="m in apiSummary.models" :key="m.id">
          <span class="setting-copy">
            {{ m.model }}
            <small v-if="m.detail">{{ m.detail }}</small>
          </span>
          <span class="setting-value">{{ m.requests.toLocaleString() }} 次</span>
        </div>
        <div class="setting-line cost-muted" v-for="err in apiSummary.errors" :key="err.kind" role="alert">
          {{ err.title }}：{{ err.message }}
        </div>
      </template>
    </div>
    <p v-if="apiSummary.usageThrough" class="setting-note">用量统计至 {{ date(apiSummary.usageThrough) }}</p>

    <div class="setting-card api-links">
      <button class="setting-line route-row" @click="openReport(false)">
        查看官方用量明细<IconExternalLink />
      </button>
      <button class="setting-line route-row" @click="openReport(true)">
        查看赠送余额与有效期<IconExternalLink />
      </button>
    </div>
    <p class="setting-note">
      包含该 OpenAI 组织本月全部应用用量，Orbit 朗读计入实时语音。费用可能延迟，请以官方账单为准。
    </p>
  </template>
  <template v-else-if="report">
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
  height: 7px;
  margin: 8px 0;
  border: 0;
  border-radius: 999px;
  overflow: hidden;
  appearance: none;
  -webkit-appearance: none;
  background: var(--divider);
  accent-color: var(--accent);
}
progress::-webkit-progress-bar {
  background: var(--divider);
  border-radius: 999px;
}
progress::-webkit-progress-value {
  background: var(--accent);
  border-radius: 999px;
}
progress::-moz-progress-bar {
  background: var(--accent);
  border-radius: 999px;
}
.cost-summary {
  margin-top: 16px;
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.cost-head {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 12px;
  font-size: 13px;
  color: var(--hint);
}
.cost-amount {
  font-size: 26px;
  line-height: 1.2;
  font-weight: 600;
  letter-spacing: -0.01em;
}
.cost-muted,
.cost-through {
  color: var(--hint);
}
.cost-through {
  font-size: 12px;
}
.api-links {
  margin-top: 16px;
}
</style>
