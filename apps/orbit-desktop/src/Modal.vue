<script setup lang="ts">
import { ref, onMounted } from 'vue'
import { IconX } from '@tabler/icons-vue'
defineProps<{ title: string; busy?: boolean }>()
const emit = defineEmits<{ close: [] }>()
const dialog = ref<HTMLDialogElement>()
onMounted(() => dialog.value?.showModal())
</script>
<template>
  <dialog ref="dialog" @cancel.prevent="!busy && emit('close')" @click.self="!busy && emit('close')">
    <section>
      <h2 class="row">
        <span class="grow cut">{{ title }}</span
        ><button class="icon" title="关闭" :disabled="busy" @click="emit('close')"><IconX /></button>
      </h2>
      <slot />
    </section>
  </dialog>
</template>
