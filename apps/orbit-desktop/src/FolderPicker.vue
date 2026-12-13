<script setup lang="ts">
import { ref, watch } from 'vue'
import { api, type Host } from './workspace'
const props = defineProps<{ host: Host }>()
const value = defineModel<string>({ required: true })
interface Listing {
  path: string
  parent?: string
  showDrives?: boolean
  folders: { name: string; path: string }[]
}
const listing = ref<Listing>(),
  busy = ref(false),
  error = ref('')
let generation = 0
async function browse(path = '', drives = false) {
  const n = ++generation
  busy.value = true
  error.value = ''
  // Don't let the form submit the previous folder while opening the next one.
  value.value = ''
  try {
    const result = await api<Listing>(props.host, 'folders', { path, drives })
    if (n !== generation) return
    listing.value = result
    value.value = result.path
  } catch (e) {
    if (n !== generation) return
    value.value = path
    error.value = e instanceof Error ? e.message : String(e)
  } finally {
    if (n === generation) busy.value = false
  }
}
watch(
  () => props.host.id,
  () => {
    listing.value = undefined
    void browse()
  },
  { immediate: true },
)
</script>
<template>
  <label
    >{{ host.name }} 上的项目目录（选择已有文件夹）<input
      v-model="value"
      :disabled="busy"
      placeholder="选择下方目录或输入绝对路径"
      required
      @input="error = ''"
      @keydown.enter.prevent="browse(value.trim())"
  /></label>
  <div class="row">
    <button type="button" :disabled="busy" @click="browse()">主目录</button>
    <button
      type="button"
      v-if="host.os === 'windows' || listing?.showDrives"
      :disabled="busy"
      @click="browse('', true)"
    >
      磁盘
    </button>
    <button type="button" :disabled="busy || !listing?.parent" @click="browse(listing?.parent)">
      上一级
    </button>
    <button type="button" :disabled="busy || !value.trim()" @click="browse(value.trim())">前往</button>
  </div>
  <div class="folders">
    <p v-if="busy">正在读取目录…</p>
    <p v-else-if="error" class="alert">{{ error }}</p>
    <template v-else
      ><button v-for="f in listing?.folders" type="button" :key="f.path" class="item" @click="browse(f.path)">
        <span class="grow cut">{{ f.name }}</span
        >›
      </button>
      <p v-if="listing?.path && !listing.folders.length">没有子目录，可以直接添加当前目录。</p></template
    >
  </div>
</template>
<style scoped>
.folders {
  max-height: 28vh;
  overflow: auto;
  margin: 8px 0 14px;
  border: 1px solid var(--line);
  border-radius: 10px;
}
</style>
