import { computed, onBeforeUnmount, ref, shallowRef, watch } from 'vue'
import { api, type Host } from './workspace'

export interface Folder {
  name: string
  path: string
}
interface Listing {
  path: string
  parent?: string
  showDrives?: boolean
  folders: Folder[]
}

// Paths belong to the remote Core. A backslash can be part of a Unix folder name.
export function pathParts(path: string, windows: boolean): Folder[] {
  if (windows) path = path.replaceAll('/', '\\')
  if (windows ? !/^[a-z]:\\/i.test(path) : !path.startsWith('/')) return []
  const separator = windows ? '\\' : '/'
  const root = windows ? path.slice(0, 3) : '/'
  const parts = [{ name: root, path: root }]
  let prefix = root
  for (const name of path.slice(root.length).split(separator)) {
    if (!name) continue
    parts.push({ name, path: prefix + name })
    prefix += name + separator
  }
  return parts
}

// Each instance is keyed by host ID. Only a successful read commits a new location.
export function useFolderBrowser(host: Host) {
  const home = shallowRef<Listing>()
  const drives = shallowRef<Folder[]>([])
  const columns = shallowRef<Listing[]>([])
  const current = computed(() => columns.value.at(-1))
  const mac = computed(() => host.os === 'darwin')
  const windows = computed(() => host.os === 'windows' || !!current.value?.showDrives)
  const crumbs = computed(() => {
    const parts = pathParts(current.value?.path ?? '', windows.value)
    if (windows.value) parts.unshift({ name: '此电脑', path: '' })
    return parts
  })
  const parent = computed(() => (current.value?.showDrives ? '' : current.value?.parent))
  const loading = ref(false)
  const error = ref('')
  const filter = ref('')
  const selected = ref('')
  const showHidden = ref(false)
  const descending = ref(false)
  const collator = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' })
  const history = ref<string[]>([])
  const position = ref(-1)
  const canBack = computed(() => position.value > 0)
  const canForward = computed(() => position.value + 1 < history.value.length)
  let generation = 0
  type Navigation = { index?: number; resetColumns?: boolean }
  let failed: { path?: string; options: Navigation } | undefined

  // undefined requests the home directory, while '' represents the Windows drive list.
  async function browse(path?: string, options: Navigation = {}) {
    const request = ++generation
    const { index, resetColumns } = options
    loading.value = true
    error.value = ''
    selected.value = ''
    try {
      const result = await api<Listing>(host, 'folders', { path, drives: path === '' })
      if (request !== generation) return false
      result.folders.sort((a, b) => collator.compare(a.name, b.name))
      if (path === undefined || result.path === home.value?.path) home.value = result
      if (result.path === '') drives.value = result.folders
      const previous =
        mac.value && !resetColumns ? columns.value.findIndex((page) => page.path === result.parent) : -1
      columns.value = [...columns.value.slice(0, previous + 1), result]
      filter.value = ''
      if (index !== undefined) {
        position.value = index
      } else if (history.value[position.value] !== result.path) {
        history.value.splice(position.value + 1, Infinity, result.path)
        position.value++
      }
      failed = undefined
      return true
    } catch (e) {
      if (request !== generation) return false
      failed = { path, options }
      error.value = e instanceof Error ? e.message : String(e)
      return false
    } finally {
      if (request === generation) loading.value = false
    }
  }

  function move(step: -1 | 1) {
    const index = position.value + step
    const path = history.value[index]
    if (path !== undefined) return browse(path, { index })
  }
  function retry() {
    return browse(failed?.path, failed?.options)
  }

  // A slow removable drive should not block access to the user's home directory.
  watch(
    windows,
    async (enabled) => {
      if (!enabled) return
      try {
        const list = await api<Listing>(host, 'folders', { drives: true })
        if (!drives.value.length) drives.value = list.folders
      } catch {
        // Clicking 此电脑 requests the drives again and displays any failure.
      }
    },
    { immediate: true },
  )
  onBeforeUnmount(() => generation++)
  void browse()
  const pages = computed(() =>
    columns.value.map((page, i) => {
      const child = columns.value[i + 1]?.path
      const term = child ? '' : filter.value.trim().toLocaleLowerCase()
      const folders = page.folders.filter((item) => {
        if (item.path === child) return true
        if (!windows.value && !showHidden.value && item.name.startsWith('.')) return false
        return !term || item.name.toLocaleLowerCase().includes(term)
      })
      if (descending.value) folders.reverse()
      return { path: page.path, folders, selected: child ?? selected.value }
    }),
  )
  watch([filter, showHidden], () => {
    selected.value = ''
  })
  const candidate = computed(() => {
    if (loading.value || error.value) return ''
    // Do not submit the parent when the user is looking at filtered results.
    return selected.value || (!filter.value.trim() && current.value?.path) || ''
  })

  return {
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
  }
}
