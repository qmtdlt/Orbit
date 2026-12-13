<script setup lang="ts">
import { computed } from 'vue'
import {
  IconApps,
  IconDeviceDesktop,
  IconDeviceImac,
  IconDownload,
  IconFileText,
  IconFolder,
  IconHome,
  IconMovie,
  IconMusic,
  IconPhoto,
  IconServer,
} from '@tabler/icons-vue'
import { places, type Host } from './workspace'
import { pathParts, type Folder } from './useFolderBrowser'

const props = defineProps<{
  host: Host
  home?: { path: string; folders: Folder[] }
  drives: Folder[]
  path?: string
}>()
const emit = defineEmits<{ open: [path?: string] }>()
interface Shortcut {
  name: string
  path?: string
  icon: typeof IconFolder
}

const sections = computed(() => {
  const { home, drives, host } = props
  const mac = host.os === 'darwin'
  const win = host.os === 'windows'
  const favorites: Shortcut[] = [{ name: mac ? '个人目录' : '主文件夹', path: home?.path, icon: IconHome }]
  if (mac) favorites.push({ name: '应用程序', path: '/Applications', icon: IconApps })

  // Resolve localized folder names against the actual home listing on this computer.
  const known: [string[], string, typeof IconFolder][] = [
    [['Desktop', '桌面'], '桌面', IconDeviceDesktop],
    [['Documents', '文稿', '文档'], mac ? '文稿' : '文档', IconFileText],
    [['Downloads', '下载'], '下载', IconDownload],
    [['Movies', 'Videos', '影片', '视频'], mac ? '影片' : '视频', IconMovie],
    [['Music', '音乐'], '音乐', IconMusic],
    [['Pictures', '图片'], '图片', IconPhoto],
  ]
  for (const [names, name, icon] of known) {
    const folder = home?.folders.find((entry) => names.includes(entry.name))
    if (folder) favorites.push({ name, path: folder.path, icon })
  }

  const locations: Shortcut[] = win
    ? [
        { name: '此电脑', path: '', icon: IconDeviceDesktop },
        ...drives.map((drive) => ({ ...drive, icon: IconServer })),
      ]
    : [{ name: mac ? host.name : '文件系统', path: '/', icon: mac ? IconDeviceImac : IconServer }]
  if (mac) locations.push({ name: '宗卷', path: '/Volumes', icon: IconServer })

  // Reuse real project locations, including the top-level working folder under home.
  const shortcuts: Shortcut[] = []
  const seen = new Set([...favorites, ...locations].map((item) => item.path))
  for (const place of places.value) {
    if (place.host.id !== host.id) continue
    const parts = pathParts(place.project.path, win).slice(0, -1)
    const base = parts.findIndex((item) => item.path === home?.path)
    for (const item of [base >= 0 ? parts[base + 1] : undefined, parts.at(-1)]) {
      if (!item || seen.has(item.path) || shortcuts.length >= 4) continue
      seen.add(item.path)
      shortcuts.push({ ...item, icon: IconFolder })
    }
    if (shortcuts.length >= 4) break
  }
  const projects = { title: '项目位置', items: shortcuts }
  const devices = { title: '位置', items: locations }
  return [
    { title: mac ? '个人收藏' : win ? '快速访问' : '个人文件夹', items: favorites },
    ...(win ? [devices, projects] : [projects, devices]),
  ].filter((section) => section.items.length)
})
const active = computed(() => {
  const path = props.path
  if (path === undefined) return
  const separator = props.host.os === 'windows' ? '\\' : '/'
  let match: string | undefined
  for (const { items } of sections.value) {
    for (const { path: key } of items) {
      if (key === undefined) continue
      if (path === key) return key
      if (
        key &&
        path.startsWith(key.endsWith(separator) ? key : key + separator) &&
        key.length > (match?.length ?? 0)
      )
        match = key
    }
  }
  return match
})
</script>

<template>
  <nav class="folder-sidebar" aria-label="常用位置">
    <section v-for="section in sections" :key="section.title">
      <h3>{{ section.title }}</h3>
      <button
        v-for="entry in section.items"
        :key="entry.path ?? entry.name"
        type="button"
        :aria-current="active !== undefined && active === entry.path ? 'location' : undefined"
        :title="entry.path || entry.name"
        @click="emit('open', entry.path)"
      >
        <component :is="entry.icon" /><span class="cut">{{ entry.name }}</span>
      </button>
    </section>
  </nav>
</template>
