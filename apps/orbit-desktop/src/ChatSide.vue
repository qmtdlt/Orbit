<script setup lang="ts">
import { nextTick, ref, watch } from 'vue'
import {
  IconArrowUp,
  IconChevronDown,
  IconMessageQuestion,
  IconPlayerStopFilled,
  IconTrash,
} from '@tabler/icons-vue'
import type { Host } from './workspace'
import type { SideAction, SideConversation } from './useChatCommands'
import MessageBody from './MessageBody.vue'

const props = defineProps<{
  host: Host
  path: string
  antigravity: boolean
  conversation?: SideConversation
  busy: boolean
  problem: string
}>()
const draft = defineModel<string>({ required: true })
const emit = defineEmits<{ collapse: []; action: [action: SideAction] }>()
const input = ref<HTMLTextAreaElement>()
const scroll = ref<HTMLElement>()
let follow = true
function remember() {
  const el = scroll.value
  if (el) follow = el.scrollHeight - el.scrollTop - el.clientHeight < 40
}
function send() {
  if (!draft.value.trim() || props.busy || props.conversation?.running) return
  follow = true
  emit('action', 'ask')
}
function enter(event: KeyboardEvent) {
  if (event.shiftKey || event.isComposing || event.keyCode === 229) return
  event.preventDefault()
  send()
}
function collapse(event: KeyboardEvent) {
  if (event.isComposing || event.keyCode === 229) return
  event.preventDefault()
  emit('collapse')
}
watch(
  () => props.conversation,
  async () => {
    if (!props.conversation?.messages?.length) follow = true
    await nextTick()
    if (follow && scroll.value) scroll.value.scrollTop = scroll.value.scrollHeight
  },
  { immediate: true },
)
watch(input, (el) => el?.focus({ preventScroll: true }), { flush: 'post' })
</script>

<template>
  <section
    class="side-chat"
    aria-label="旁问"
    @keydown.esc="collapse"
    @dragenter.stop.prevent
    @dragleave.stop
    @dragover.stop.prevent
    @drop.stop.prevent
  >
    <div class="row side-heading">
      <IconMessageQuestion />
      <strong>旁问</strong>
      <small class="grow cut" role="status">{{ conversation?.running ? '正在回答…' : '独立于主对话' }}</small>
      <button
        v-if="conversation?.requestId && !conversation.running"
        class="icon"
        title="清空旁问，重新开始"
        aria-label="清空旁问，重新开始"
        :disabled="busy"
        @click="emit('action', 'clear')"
      >
        <IconTrash />
      </button>
      <button class="icon" title="收起旁问（Esc）" aria-label="收起旁问" @click="emit('collapse')">
        <IconChevronDown />
      </button>
    </div>
    <small v-if="antigravity" class="side-note">Antigravity 可能保留分支记录，清空仅重置面板。</small>
    <div class="side-messages" ref="scroll" @scroll="remember">
      <article v-for="(message, i) in conversation?.messages" :key="i">
        <MessageBody :host="host" :path="path" :row="{ ...message, id: 'side/' + i }" />
      </article>
      <p v-if="!conversation?.messages?.length && !problem" class="muted">
        {{ busy ? '正在连接…' : '可以就主对话中的内容提问，回答会留在这里。' }}
      </p>
    </div>
    <div v-if="problem || conversation?.error" class="side-problem row" role="alert">
      <span class="grow">{{ problem || conversation?.error }}</span>
      <button v-if="problem" :disabled="busy" @click="emit('action', 'read')">重新同步</button>
    </div>
    <form class="row side-input" @submit.prevent="send">
      <textarea
        ref="input"
        v-model="draft"
        aria-label="旁问内容"
        :placeholder="conversation?.messages?.length ? '继续追问…' : '顺便问一下…'"
        rows="2"
        @keydown.enter="enter"
      ></textarea>
      <button
        v-if="conversation?.running"
        type="button"
        class="icon send"
        :disabled="busy"
        title="停止旁问"
        aria-label="停止旁问"
        @click="emit('action', 'cancel')"
      >
        <IconPlayerStopFilled />
      </button>
      <button
        v-else
        type="submit"
        class="icon send"
        :disabled="busy || !draft.trim()"
        title="发送旁问"
        aria-label="发送旁问"
      >
        <IconArrowUp />
      </button>
    </form>
  </section>
</template>

<style scoped>
.side-chat {
  position: absolute;
  z-index: 2;
  top: 12px;
  right: 14px;
  display: flex;
  flex-direction: column;
  width: min(480px, calc(100% - 28px));
  max-height: min(55%, 560px);
  background: var(--bg);
  border: 1px solid var(--stroke);
  border-radius: 18px;
  box-shadow:
    0 8px 28px var(--shadow),
    0 1px 4px var(--shadow);
  padding: 10px;
  gap: 8px;
  overflow: auto;
  scrollbar-gutter: stable;
}
.side-heading {
  padding-left: 6px;
  gap: 5px;
}
.side-heading > svg {
  color: var(--purple);
}
.side-note {
  margin: 0 6px;
}
.side-messages {
  padding: 0 6px;
  overflow: auto;
  overflow-wrap: anywhere;
  overscroll-behavior: contain;
  min-height: 40px;
  line-height: 1.65;
}
.side-input {
  align-items: end;
  padding: 8px;
  border: 1px solid var(--line);
  border-radius: 13px;
}
.side-input:focus-within {
  border-color: var(--purple);
}
.side-input textarea {
  flex: 1;
  color: var(--text);
  font: inherit;
  resize: none;
  min-width: 0;
  border: none;
  outline: none;
  background: none;
}
.side-problem {
  padding: 5px;
  font-size: 13px;
  color: var(--red);
  overflow-wrap: anywhere;
}
.side-problem button {
  color: var(--purple);
}
</style>
