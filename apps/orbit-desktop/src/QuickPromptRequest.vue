<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, reactive, ref, watch } from 'vue'
import Modal from './Modal.vue'
import { question } from './confirm'
import { preferences } from './preferences'
import { answerPull, incomingPulls } from './quickPromptPull'
import { notify } from './workspace'

const foreground = ref(false)
function checkFocus() {
  foreground.value = !document.hidden && document.hasFocus()
}
onMounted(() => {
  checkFocus()
  window.addEventListener('focus', checkFocus)
  window.addEventListener('blur', checkFocus)
  document.addEventListener('visibilitychange', checkFocus)
})
onBeforeUnmount(() => {
  window.removeEventListener('focus', checkFocus)
  window.removeEventListener('blur', checkFocus)
  document.removeEventListener('visibilitychange', checkFocus)
})
const answered = reactive(new Map<string, number>())
const request = computed(() => {
  for (const item of incomingPulls.value.values()) if (!answered.has(item.token)) return item
})
watch(
  () => request.value?.token,
  (token, _, cleanup) => {
    if (!token) return
    const timer = window.setTimeout(() => answered.set(token, Date.now()), 120000)
    cleanup(() => clearTimeout(timer))
  },
)
function answer(allow: boolean) {
  const current = request.value
  if (!current || !foreground.value || question.value) return
  for (const [key, at] of answered) if (Date.now() - at > 120000) answered.delete(key)
  answered.set(current.token, Date.now())
  void answerPull(current.token, allow ? preferences.prompts : undefined)
    .then(() => {
      if (allow) notify('已发送本次快捷提示词副本')
    })
    .catch(notify)
}
</script>

<template>
  <Modal
    v-if="request && !question && foreground"
    :key="request.token"
    title="允许拉取快捷提示词？"
    @close="answer(false)"
  >
    <p>「{{ request.name }}」请求复制本机的 {{ preferences.prompts.length }} 条快捷提示词，包括标题和正文。</p>
    <p>只发送这一次，之后两端各自编辑。</p>
    <div class="row">
      <span class="grow"></span>
      <button @click="answer(false)">拒绝</button>
      <button class="primary" @click="answer(true)">允许本次拉取</button>
    </div>
  </Modal>
</template>
