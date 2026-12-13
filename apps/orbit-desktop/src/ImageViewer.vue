<script setup lang="ts">
import { onMounted, ref } from 'vue'

defineProps<{ src: string; alt: string }>()
const emit = defineEmits<{ close: [] }>()
const viewer = ref<HTMLDialogElement>()
onMounted(() => viewer.value?.showModal())
</script>

<template>
  <dialog
    ref="viewer"
    class="image-viewer"
    :aria-label="alt"
    @close="emit('close')"
    @click.self="viewer?.close()"
  >
    <button class="icon" aria-label="关闭图片预览" @click="viewer?.close()">
      <img :src="src" :alt="alt" draggable="false" />
    </button>
  </dialog>
</template>

<style scoped>
.image-viewer {
  width: fit-content;
  max-width: 94vw;
  max-height: 90vh;
  border: 0;
  border-radius: 14px;
  background: transparent;
  box-shadow: 0 4px 20px #0004;
}
.image-viewer::backdrop {
  background: #080b0eaa;
  -webkit-backdrop-filter: blur(2px);
  backdrop-filter: blur(2px);
  cursor: zoom-out;
}
.image-viewer button.icon {
  display: block;
  width: auto;
  height: auto;
  cursor: zoom-out;
  background: transparent;
}
.image-viewer img {
  display: block;
  max-width: 94vw;
  max-height: 90vh;
}
</style>
