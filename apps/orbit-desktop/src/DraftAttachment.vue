<script setup lang="ts">
import { ref, watch } from 'vue'
import { IconX } from '@tabler/icons-vue'
import ImageViewer from './ImageViewer.vue'

const props = defineProps<{ file: File; locked: boolean }>()
const emit = defineEmits<{ remove: [] }>()
const src = ref('')
const expanded = ref(false)

watch(
  () => props.file,
  (file, _, onCleanup) => {
    if (!file.type.startsWith('image/')) return
    const url = URL.createObjectURL(file)
    src.value = url
    onCleanup(() => {
      expanded.value = false
      URL.revokeObjectURL(url)
      src.value = ''
    })
  },
  { immediate: true },
)
</script>

<template>
  <div v-if="src" class="draft-image">
    <button class="thumbnail" :title="'查看大图 · ' + file.name" @mousedown.prevent @click="expanded = true">
      <img :key="src" :src="src" :alt="file.name" draggable="false" @error="src = ''" />
    </button>
    <button
      v-if="!locked"
      class="remove-image"
      :title="'移除 ' + file.name"
      @mousedown.prevent
      @click="emit('remove')"
    >
      <IconX />
    </button>
    <ImageViewer v-if="expanded" :src="src" :alt="file.name" @close="expanded = false" />
  </div>
  <button v-else class="draft-file" :title="'移除 ' + file.name" :disabled="locked" @click="emit('remove')">
    <span class="cut">{{ file.name }}</span>
    <IconX />
  </button>
</template>

<style scoped>
.draft-file {
  flex: none;
  max-width: 100%;
  padding: 5px 10px;
  font-size: 12px;
  background: var(--side);
}
.draft-file svg,
.remove-image svg {
  width: 15px;
  height: 15px;
}
.draft-image {
  position: relative;
  flex: none;
}
.thumbnail {
  display: flex;
  width: min(122px, 19vh);
  height: min(122px, 19vh);
  overflow: hidden;
  border-radius: 10px;
  background: var(--side);
  cursor: zoom-in;
}
.thumbnail img {
  width: 100%;
  height: 100%;
  object-fit: cover;
  border: 1px solid var(--line);
  border-radius: inherit;
}
.remove-image {
  position: absolute;
  top: 6px;
  right: 6px;
  width: 22px;
  height: 22px;
  border-radius: 50%;
  color: white;
  background: #000a;
  opacity: 0;
  transition: opacity 0.14s;
}
.draft-image:hover .remove-image,
.draft-image:focus-within .remove-image {
  opacity: 1;
}
@media (hover: none) {
  .remove-image {
    opacity: 1;
  }
}
.remove-image:hover {
  background: #000d;
}
</style>
