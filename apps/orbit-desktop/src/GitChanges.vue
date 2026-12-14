<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, shallowRef, watch } from 'vue'
import { IconChevronDown, IconGitBranch, IconRefresh, IconX } from '@tabler/icons-vue'
import { api, indicators, readHost, type Tab } from './workspace'
import { sectionNames, summarize, type GitFile, type GitListing, type GitPreview } from './gitChanges'
import DiffPreview from './DiffPreview.vue'

const props = defineProps<{ tab: Tab }>()
// Inspector remounts this component on a different conversation, route policy or grant.
const { host, project } = props.tab
const endpoint = 'projects/' + project.id + '/git-changes'
const listing = shallowRef<GitListing>()
const issue = ref('')
const loading = ref(false)
const selected = shallowRef<GitFile>()
const fileList = ref<HTMLElement>()
const preview = shallowRef<GitPreview>()
const previewIssue = ref('')
const groups = computed(() =>
  (Object.keys(sectionNames) as (keyof typeof sectionNames)[])
    .map((section) => ({
      section,
      files: listing.value?.files.filter((file) => file.section === section) ?? [],
    }))
    .filter((group) => group.files.length),
)
const totals = computed(() => summarize(listing.value?.files ?? []))
const statusNames: Record<string, string> = {
  A: '新增',
  D: '删除',
  M: '修改',
  T: '类型变更',
  U: '冲突',
  '?': '未跟踪',
}
const notes: Record<string, string> = {
  大文件: '文件或差异超过 512 KiB，请在项目所在电脑查看。',
  二进制: '无法预览二进制文件或非 UTF-8 文本。',
  无法预览: '无法读取此文件，可能是符号链接或文件已移动。',
}
const fileName = (path: string) => path.slice(path.lastIndexOf('/') + 1)
const directory = (path: string) => path.slice(0, path.lastIndexOf('/') + 1)
const message = (e: unknown) => (e instanceof Error ? e.message : String(e))

let disposed = false
let queued = false
let requestId = 0

async function select(file?: GitFile) {
  const id = ++requestId
  const keepPosition = file && selected.value?.section === file.section && selected.value.path === file.path
  selected.value = file
  if (!keepPosition) preview.value = undefined
  previewIssue.value = ''
  if (!file) return
  if (!keepPosition) {
    void nextTick(() => fileList.value?.querySelector('.active')?.scrollIntoView({ block: 'nearest' }))
  }
  if (file.note && file.note !== '未统计' && file.note !== '冲突') {
    preview.value = { diff: '', note: file.note }
    return
  }
  try {
    const data = await api<GitPreview>(host, endpoint, { section: file.section, path: file.path })
    if (requestId === id) preview.value = data
  } catch (e) {
    if (requestId === id) previewIssue.value = message(e)
  }
}

async function refresh() {
  if (disposed) return
  if (loading.value) {
    queued = true
    return
  }
  loading.value = true
  issue.value = ''
  try {
    const info =
      host.info.gitChanges === '1' && host.info.mode === 'prompt' ? host.info : await readHost(host)
    if (disposed) return
    if (info.mode === 'read-only') throw Error('查看 Git 更改需要这台电脑授予提问权限。')
    if (info.gitChanges !== '1') throw Error('请更新项目所在电脑的 Orbit Core 后刷新。')
    const result = await api<GitListing>(host, endpoint, {})
    if (disposed) return
    listing.value = result
    const old = selected.value
    if (old) void select(result.files.find((f) => f.section === old.section && f.path === old.path))
  } catch (e) {
    listing.value = undefined
    void select()
    issue.value = message(e)
  } finally {
    loading.value = false
    if (queued && !disposed) {
      queued = false
      void refresh()
    }
  }
}

watch(
  () => indicators[props.tab.key],
  (now, last) => {
    if (last === 'busy' && now !== 'busy') void refresh()
  },
)
onMounted(() => {
  void refresh()
  window.addEventListener('focus', refresh)
})
onBeforeUnmount(() => {
  disposed = true
  requestId++
  window.removeEventListener('focus', refresh)
})
</script>

<template>
  <section class="git" aria-label="Git 工作区">
    <div class="row toolbar">
      <IconGitBranch />
      <strong class="grow cut" :title="host.name + ' · ' + project.path + ' · ' + (listing?.branch || '')">
        {{ listing?.branch || 'Git 工作区' }}
      </strong>
      <div v-if="totals.count" class="row totals" title="各分组增删行数之和，同一文件只计一次">
        <span>{{ totals.count }} 个文件</span>
        <span class="add">+{{ totals.added }}</span>
        <span class="del">−{{ totals.removed }}</span>
      </div>
      <button
        class="icon"
        title="刷新 Git 更改"
        aria-label="刷新 Git 更改"
        :disabled="loading"
        @click="refresh"
      >
        <IconRefresh :class="{ spinning: loading }" />
      </button>
    </div>
    <p v-if="issue" class="state" role="alert">{{ issue }}</p>
    <p v-else-if="!listing" class="state" role="status">正在读取 Git 更改…</p>
    <p v-else-if="!totals.count && !listing.partial" class="state" role="status">
      当前项目没有未提交的更改。
    </p>
    <template v-else>
      <small v-if="listing.partial || totals.incomplete" class="notice">
        <template v-if="listing.partial">部分文件未列出。</template>行数只统计已列出且可计数的改动。
      </small>
      <div ref="fileList" class="files" :class="{ split: selected }">
        <details v-for="group in groups" :key="group.section" open>
          <summary class="row">
            <IconChevronDown />{{ sectionNames[group.section] }} <small>{{ group.files.length }}</small>
          </summary>
          <button
            v-for="file in group.files"
            :key="file.path"
            class="row file"
            :class="{ active: selected === file }"
            :aria-pressed="selected === file"
            :title="(statusNames[file.status] || file.status) + ' · ' + file.path"
            @click="select(selected === file ? undefined : file)"
          >
            <span
              class="status"
              :class="{ add: ['A', '?'].includes(file.status), del: ['D', 'U'].includes(file.status) }"
            >
              {{ file.status }}
            </span>
            <span class="cut filename">{{ fileName(file.path) }}</span>
            <small class="grow cut">{{ directory(file.path) }}</small>
            <small v-if="file.note">{{ file.note }}</small>
            <template v-else>
              <span class="add">+{{ file.added }}</span>
              <span class="del">−{{ file.removed }}</span>
            </template>
          </button>
        </details>
      </div>
      <template v-if="selected">
        <div class="row detail">
          <small>{{ sectionNames[selected.section] }}</small>
          <strong class="grow cut" :title="selected.path">{{ fileName(selected.path) }}</strong>
          <button class="icon" title="收起差异" aria-label="收起差异" @click="select()"><IconX /></button>
        </div>
        <p v-if="previewIssue" class="state" role="alert">{{ previewIssue }}</p>
        <p v-else-if="!preview" class="state" role="status">正在读取差异…</p>
        <p v-else-if="preview.note" class="state">{{ notes[preview.note] ?? preview.note }}</p>
        <DiffPreview v-else :text="preview.diff" />
      </template>
    </template>
  </section>
</template>

<style scoped>
.git {
  display: flex;
  flex: 1;
  flex-direction: column;
  min-height: 0;
  font-size: 13px;
  font-variant-numeric: tabular-nums;
}
.toolbar,
.detail {
  min-height: 40px;
  padding: 3px 8px 3px 14px;
  border-bottom: 1px solid var(--line);
}
.toolbar svg,
.detail svg {
  width: 16px;
  height: 16px;
}
strong {
  font-weight: 600;
}
.totals,
.file {
  gap: 6px;
  font-size: 12px;
}
.totals {
  color: var(--second);
}
.files {
  overflow: auto;
  padding: 4px 6px 8px;
}
.files.split {
  max-height: 43%;
}
summary {
  padding: 5px 6px;
  gap: 5px;
  font-size: 12px;
  font-weight: 600;
  cursor: pointer;
  border-radius: 5px;
  color: var(--second);
}
summary::-webkit-details-marker {
  display: none;
}
summary svg {
  width: 14px;
  height: 14px;
}
details:not([open]) summary svg {
  transform: rotate(-90deg);
}
.file {
  width: 100%;
  padding: 5px 9px 5px 16px;
  border-radius: 5px;
}
.status {
  font:
    600 11px Menlo,
    Consolas,
    monospace;
  color: var(--second);
  width: 14px;
  flex: none;
}
.status.add {
  color: var(--green);
}
.status.del {
  color: var(--red);
}
.filename {
  font-size: 13px;
  max-width: 64%;
}
.detail {
  border-top: 1px solid var(--line);
}
.state,
.notice {
  color: var(--second);
  margin: 0;
  padding: 16px 14px;
  overflow-wrap: anywhere;
}
.notice {
  padding-block: 8px;
}
@media (prefers-reduced-motion: no-preference) {
  .spinning {
    animation: turn 1s linear infinite;
  }
}
@keyframes turn {
  to {
    transform: rotate(360deg);
  }
}
</style>
