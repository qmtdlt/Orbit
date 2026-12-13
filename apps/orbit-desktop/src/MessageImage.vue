<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { IconPhoto, IconRefresh } from '@tabler/icons-vue'
import { api, type Host } from './workspace'
import { load, save } from './store'
import ImageViewer from './ImageViewer.vue'

const props = defineProps<{ host: Host; path: string; source: string | File; user: boolean; compact?: boolean }>()
const frame = ref<HTMLElement>()
const src = ref('')
const visible = ref(false)
const expanded = ref(false)
const requested = ref(false)
const failed = ref(false)
const retry = ref(0)
let observer: IntersectionObserver | undefined

onMounted(() => {
  if (props.compact || !props.user || !frame.value) return
  observer = new IntersectionObserver(
    ([entry]) => {
      visible.value = entry.isIntersecting
    },
    { rootMargin: '180px' },
  )
  observer.observe(frame.value)
})
onBeforeUnmount(() => observer?.disconnect())

watch(
  [() => props.source, () => (props.compact ? true : props.user ? visible.value || expanded.value : requested.value), retry],
  async ([source, show, attempt], previous, cleanup) => {
    src.value = ''
    if (!show) return
    failed.value = false
    if (typeof source !== 'string') {
      const url = URL.createObjectURL(source)
      src.value = url
      cleanup(() => URL.revokeObjectURL(url))
      return
    }
    let cancelled = false
    cleanup(() => {
      cancelled = true
    })
    try {
      const key = 'image/' + props.path + source
      const forceReload = previous?.[2] !== undefined && attempt !== previous[2]
      let data = forceReload ? undefined : await load<string>(props.host.id, key).catch(() => undefined)
      if (cancelled || props.host.revoked) return
      if (!data) {
        data = await api<string>(props.host, props.path + 'images/' + source)
        if (cancelled || props.host.revoked) return
        void save(props.host.id, key, data).catch(() => {})
      }
      const mime = data.startsWith('/9j') ? 'jpeg' : data.startsWith('R0l') ? 'gif' : 'png'
      src.value = 'data:image/' + mime + ';base64,' + data
    } catch {
      if (!cancelled) failed.value = true
    }
  },
  { immediate: true },
)
</script>

<template>
  <div ref="frame" :class="{ 'sent-image': user && !compact, 'compact-image': compact }">
    <button
      v-if="failed"
      class="retry-image"
      :title="compact ? '重新载入图片' : undefined"
      :aria-label="compact ? '重新载入图片' : undefined"
      @click="retry++"
    >
      <IconRefresh /><template v-if="!compact">重新载入图片</template>
    </button>
    <button v-else-if="!user && !compact && !requested" @click="requested = true">查看图片</button>
    <button v-else-if="src" class="picture" title="查看大图" @click="expanded = true">
      <img :src="src" alt="消息附件" draggable="false" @error="failed = true" />
    </button>
    <IconPhoto v-else class="placeholder" aria-label="正在载入图片" />
    <ImageViewer v-if="expanded && src" :src="src" alt="消息附件" @close="expanded = false" />
  </div>
</template>

<style scoped>
.sent-image {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  width: min(220px, 100%);
  height: 176px;
}
.picture {
  display: flex;
  cursor: zoom-in;
  max-width: 100%;
  border-radius: 10px;
}
.picture img {
  max-width: 100%;
  max-height: 370px;
  border-radius: inherit;
}
.sent-image .picture {
  align-self: flex-end;
}
.sent-image .picture img {
  max-height: 176px;
}
.compact-image {
  display: flex;
  align-items: center;
  justify-content: center;
  width: 28px;
  height: 28px;
  border-radius: 6px;
  overflow: hidden;
  border: 1px solid var(--stroke);
  background: var(--bg);
  flex: none;
}
.compact-image .picture {
  width: 100%;
  height: 100%;
  border-radius: 0;
}
.compact-image .picture img {
  width: 100%;
  height: 100%;
  max-height: none;
  object-fit: cover;
}
.compact-image .placeholder,
.compact-image .retry-image {
  padding: 0;
  width: 100%;
  height: 100%;
}
.compact-image svg {
  width: 15px;
  height: 15px;
}
.placeholder,
.retry-image {
  color: var(--dim);
}
.retry-image {
  font-size: 13px;
  padding: 6px 9px;
}
</style>
