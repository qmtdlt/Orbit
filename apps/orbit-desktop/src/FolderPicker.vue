<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import {
  IconArrowLeft,
  IconArrowRight,
  IconArrowUp,
  IconChevronDown,
  IconChevronLeft,
  IconChevronRight,
  IconChevronUp,
  IconColumns3,
  IconEye,
  IconEyeOff,
  IconFolderFilled,
  IconLayoutGrid,
  IconList,
  IconPencil,
  IconRefresh,
  IconSearch,
  IconSelector,
  IconServer,
  IconSortAscending,
  IconSortDescending,
  IconX,
} from '@tabler/icons-vue'
import FolderSidebar from './FolderSidebar.vue'
import { useFolderBrowser } from './useFolderBrowser'
import type { Host } from './workspace'

const props = defineProps<{ host: Host }>()
const value = defineModel<string>({ required: true })
const {
  mac,
  windows,
  home,
  drives,
  current,
  crumbs,
  parent,
  pages,
  canBack,
  canForward,
  move,
  browse,
  retry,
  loading,
  error,
  filter,
  showHidden,
  descending,
  selected,
  candidate,
} = useFolderBrowser(props.host)

const alternateView = ref(false)
const columns = computed(() => mac.value && !alternateView.value)
const grid = computed(() => !mac.value && (windows.value ? alternateView.value : !alternateView.value))
const viewLabel = computed(() =>
  columns.value || grid.value ? '列表视图' : mac.value ? '分栏视图' : '图标视图',
)
const visiblePages = computed(() => (columns.value ? pages.value : pages.value.slice(-1)))
const picker = ref<HTMLElement>()
const contents = ref<HTMLElement>()
const trail = ref<HTMLElement>()
const address = ref<HTMLInputElement>()
const search = ref<HTMLInputElement>()
const draft = ref<string>()

watch(
  [candidate, draft],
  () => {
    value.value = draft.value === undefined ? candidate.value : ''
  },
  { immediate: true },
)

watch(
  [current, columns, descending],
  () => {
    const body = contents.value
    if (!body) return
    // Returning from a filtered list can move the selected ancestor out of view.
    for (const row of body.querySelectorAll<HTMLElement>('.folder-entry[aria-pressed=true]')) {
      row.scrollIntoView({ block: 'nearest', inline: 'nearest' })
    }
    body.scrollLeft = body.scrollWidth
  },
  { flush: 'post' },
)
watch(
  [current, trail],
  () => {
    if (trail.value) trail.value.scrollLeft = trail.value.scrollWidth
  },
  { flush: 'post' },
)

async function editPath(path = current.value?.path ?? '') {
  draft.value = path
  await nextTick()
  address.value?.focus()
  address.value?.select()
}

function cancelEdit() {
  draft.value = undefined
  if (current.value) error.value = ''
  picker.value?.focus()
}

async function open(path?: string, enter = false) {
  draft.value = undefined
  const opened = await browse(path)
  if (enter && opened) {
    await nextTick()
    const row = contents.value?.querySelector<HTMLButtonElement>('.folder-page:last-child button')
    const focusTarget = row ?? picker.value
    focusTarget?.focus()
  }
}

function openShortcut(path?: string) {
  draft.value = undefined
  void browse(path, { resetColumns: true })
}

function navigate(step: -1 | 1) {
  if (step < 0 ? !canBack.value : !canForward.value) return
  draft.value = undefined
  void move(step)
}

async function goToAddress() {
  const path = draft.value?.trim()
  if (!path || loading.value) return
  if (await browse(path)) cancelEdit()
  else if (error.value) address.value?.focus()
}

function chooseLocation(event: Event) {
  const select = event.target as HTMLSelectElement
  if (select.value === 'edit') {
    select.value = current.value?.path ?? ''
    void editPath()
  } else void open(select.value)
}

function selectFolder(button: HTMLButtonElement) {
  // WebKit does not always focus clicked buttons, but Enter should open this row.
  button.focus()
  if (columns.value) return open(button.value)
  draft.value = undefined
  error.value = ''
  selected.value = button.value
}

function moveFocus(event: KeyboardEvent, pagePath: string) {
  if (event.altKey || event.metaKey || event.ctrlKey || event.isComposing) return
  const button = event.currentTarget as HTMLButtonElement
  const page = button.parentElement!
  const rows = Array.from(page.querySelectorAll('button'))
  const index = rows.indexOf(button)
  let step = 1
  if (grid.value) {
    const nextLine = rows.findIndex((row) => row.offsetTop > rows[0].offsetTop)
    step = nextLine > 0 ? nextLine : rows.length
  }
  let next: HTMLButtonElement | undefined
  switch (event.key) {
    case 'Enter':
      void open(button.value, true)
      break
    case 'ArrowUp':
    case 'ArrowDown':
      next = rows[index + (event.key === 'ArrowUp' ? -step : step)]
      break
    case 'ArrowRight':
      if (grid.value) next = rows[index + 1]
      else void open(button.value, true)
      break
    case 'ArrowLeft':
      if (grid.value) next = rows[index - 1]
      else if (columns.value && pagePath !== current.value?.path) void open(pagePath, true)
      else if (parent.value !== undefined) void open(parent.value, true)
      break
    default:
      return
  }
  event.preventDefault()
  if (next) selectFolder(next)
}

function shortcuts(event: KeyboardEvent) {
  if (event.defaultPrevented || event.isComposing || picker.value?.closest('fieldset')?.disabled) return
  const key = event.key.toLowerCase()
  const command = event.ctrlKey || event.metaKey
  const inInput = event.target instanceof HTMLInputElement
  if (key === 'escape' && draft.value !== undefined) cancelEdit()
  else if (key === 'escape' && filter.value) filter.value = ''
  else if (
    (command && key === 'l') ||
    (event.altKey && key === 'd') ||
    (mac.value && command && event.shiftKey && key === 'g')
  )
    void editPath()
  else if (command && key === 'f') {
    search.value?.focus()
    search.value?.select()
  } else if (
    !windows.value &&
    ((event.ctrlKey && key === 'h') || (command && event.shiftKey && event.code === 'Period'))
  )
    showHidden.value = !showHidden.value
  else if (
    (event.altKey && key === 'arrowleft') ||
    (command && key === '[') ||
    (!inInput && key === 'backspace')
  )
    navigate(-1)
  else if ((event.altKey && key === 'arrowright') || (command && key === ']')) navigate(1)
  else if ((event.altKey || (mac.value && command)) && key === 'arrowup' && parent.value !== undefined)
    void open(parent.value)
  else return
  event.preventDefault()
}

let dialog: HTMLDialogElement | null
onMounted(() => {
  dialog = picker.value!.closest('dialog')
  dialog?.addEventListener('keydown', shortcuts)
  picker.value?.focus({ preventScroll: true })
})
onBeforeUnmount(() => dialog?.removeEventListener('keydown', shortcuts))
</script>

<template>
  <div
    ref="picker"
    class="folder-picker"
    :class="mac ? 'finder' : windows ? 'explorer' : 'ubuntu'"
    tabindex="-1"
    role="group"
    aria-label="选择项目目录"
  >
    <FolderSidebar :host="host" :home="home" :drives="drives" :path="current?.path" @open="openShortcut" />
    <div class="folder-toolbar">
      <div class="folder-history">
        <button type="button" class="icon" title="后退" :disabled="!canBack || loading" @click="navigate(-1)">
          <IconChevronLeft v-if="mac" /><IconArrowLeft v-else />
        </button>
        <button
          type="button"
          class="icon"
          title="前进"
          :disabled="!canForward || loading"
          @click="navigate(1)"
        >
          <IconChevronRight v-if="mac" /><IconArrowRight v-else />
        </button>
      </div>
      <button
        type="button"
        class="icon"
        title="上一级"
        :disabled="parent === undefined || loading"
        @click="open(parent)"
      >
        <IconArrowUp />
      </button>
      <button
        v-if="mac"
        type="button"
        class="icon"
        :title="viewLabel"
        @click="alternateView = !alternateView"
      >
        <IconList v-if="columns" /><IconColumns3 v-else />
      </button>
      <button
        v-if="columns || grid"
        type="button"
        class="icon"
        :title="descending ? '按名称升序' : '按名称降序'"
        @click="descending = !descending"
      >
        <IconSortDescending v-if="descending" /><IconSortAscending v-else />
      </button>

      <div v-if="draft !== undefined" class="folder-address">
        <input
          ref="address"
          v-model="draft"
          placeholder="输入绝对路径"
          aria-label="文件夹路径"
          spellcheck="false"
          :readonly="loading"
          @keydown.enter="!$event.isComposing && goToAddress()"
        />
        <button
          type="button"
          class="icon"
          title="前往"
          :disabled="loading || !draft.trim()"
          @click="goToAddress"
        >
          <IconArrowRight />
        </button>
        <button type="button" class="icon" title="取消编辑" @click="cancelEdit"><IconX /></button>
      </div>
      <div v-else-if="mac && current" class="folder-location" :title="current.path">
        <IconFolderFilled class="folder-symbol" />
        <span class="grow cut">{{ crumbs.at(-1)?.name }}</span
        ><IconSelector />
        <select :value="current.path" aria-label="当前位置" @change="chooseLocation">
          <option v-for="part in crumbs.slice().reverse()" :key="part.path" :value="part.path">
            {{ part.name }}
          </option>
          <option value="edit">前往文件夹…</option>
        </select>
      </div>
      <div v-else class="folder-trail" @click.self="editPath()">
        <div ref="trail" class="trail-items" @click.self="editPath()">
          <template v-for="(part, index) in crumbs" :key="part.path">
            <IconChevronRight v-if="index" />
            <button type="button" :title="part.path || part.name" @click="open(part.path)">
              <span class="cut">{{ part.name }}</span>
            </button>
          </template>
        </div>
        <button type="button" class="icon" title="输入路径" @click="editPath()"><IconPencil /></button>
      </div>

      <div class="folder-search">
        <IconSearch />
        <input
          ref="search"
          v-model="filter"
          type="search"
          placeholder="搜索"
          aria-label="搜索当前目录"
          title="搜索当前目录"
          :disabled="loading"
        />
      </div>
      <button
        v-if="!mac"
        type="button"
        class="icon"
        :title="viewLabel"
        @click="alternateView = !alternateView"
      >
        <IconList v-if="grid" /><IconLayoutGrid v-else />
      </button>
      <button
        v-if="!windows"
        type="button"
        class="icon"
        :aria-pressed="showHidden"
        :title="showHidden ? '隐藏以点开头的文件夹' : '显示隐藏文件夹'"
        @click="showHidden = !showHidden"
      >
        <IconEye v-if="showHidden" /><IconEyeOff v-else />
      </button>
      <button v-else type="button" class="icon" title="刷新" :disabled="loading" @click="open(current?.path)">
        <IconRefresh />
      </button>
    </div>

    <div class="folder-body" :aria-busy="loading">
      <div v-if="error" class="folder-error" role="alert">
        <span class="grow">{{ error }}</span>
        <button type="button" @click="draft === undefined ? retry() : goToAddress()">重试</button>
        <button v-if="current" type="button" class="icon" title="关闭提示" @click="cancelEdit">
          <IconX />
        </button>
      </div>
      <div v-if="!columns && !grid" class="folder-heading">
        <button type="button" @click="descending = !descending">
          名称 <IconChevronDown v-if="descending" /><IconChevronUp v-else />
        </button>
        <span>类型</span>
      </div>
      <div ref="contents" class="folder-contents" :class="{ columns, grid }">
        <div
          v-for="page in visiblePages"
          :key="page.path"
          class="folder-page"
          role="group"
          :aria-label="page.path || '此电脑'"
          @click.self="columns ? open(page.path) : (selected = '')"
        >
          <button
            v-for="(item, index) in page.folders"
            :key="item.path"
            type="button"
            class="folder-entry"
            :title="item.path"
            :value="item.path"
            :aria-pressed="page.selected === item.path"
            :tabindex="(page.selected ? page.selected === item.path : index === 0) ? 0 : -1"
            @click="selectFolder($event.currentTarget as HTMLButtonElement)"
            @dblclick="!columns && open(item.path)"
            @keydown="moveFocus($event, page.path)"
          >
            <IconFolderFilled v-if="page.path" class="folder-symbol" /><IconServer v-else />
            <span class="cut">{{ item.name }}</span>
            <IconChevronRight v-if="columns" class="folder-chevron" />
            <span v-else-if="!grid" class="folder-type">{{ page.path ? '文件夹' : '驱动器' }}</span>
          </button>
          <div class="folder-empty" v-if="!page.folders.length && !loading">
            {{ filter.trim() ? '没有匹配的文件夹' : page.path ? '没有可显示的子文件夹' : '没有可用的驱动器' }}
          </div>
        </div>
      </div>
      <div v-if="loading && !current" class="folder-loading" role="status">正在读取目录…</div>
    </div>

    <footer class="folder-actions">
      <button
        type="button"
        class="folder-selection"
        :disabled="loading"
        :title="candidate || '输入绝对路径'"
        @click="editPath(candidate || current?.path)"
      >
        <IconFolderFilled class="folder-symbol" />
        <span class="grow cut" aria-live="polite">
          <bdi v-if="candidate && draft === undefined" dir="ltr">{{ candidate }}</bdi>
          <template v-else-if="loading">正在读取目录…</template>
          <template v-else>{{ draft !== undefined ? '回车前往文件夹' : '选择文件夹或输入路径' }}</template>
        </span>
        <IconPencil />
      </button>
      <slot />
    </footer>
  </div>
</template>
<style src="./folder-picker.css"></style>
