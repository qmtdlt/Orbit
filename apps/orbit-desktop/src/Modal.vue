<script setup lang="ts">
import { ref, onMounted } from 'vue'
import { IconX } from '@tabler/icons-vue'
defineProps<{ title: string; badge?: string; busy?: boolean }>()
const emit = defineEmits<{ close: [] }>()
const dialog = ref<HTMLDialogElement>()
onMounted(() => {
  dialog.value?.showModal()
  if (document.activeElement?.closest('.modal-close')) {
    dialog.value?.focus({ preventScroll: true })
  }
})
</script>
<template>
  <dialog ref="dialog" tabindex="-1" @cancel.prevent="!busy && emit('close')" @click.self="!busy && emit('close')">
    <section>
      <h2 class="row modal-head">
        <span class="row modal-title grow">
          <span class="cut">{{ title }}</span>
          <span v-if="badge" class="modal-badge">{{ badge }}</span>
        </span>
        <slot name="tools" />
        <button class="icon modal-close" title="关闭" :disabled="busy" @click="emit('close')"><IconX /></button>
      </h2>
      <div class="modal-body">
        <slot />
      </div>
    </section>
  </dialog>
</template>
