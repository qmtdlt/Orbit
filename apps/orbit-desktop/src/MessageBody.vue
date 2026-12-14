<script setup lang="ts">
import { copyText } from './clipboard'
import MarkdownIt from 'markdown-it'
import { computed } from 'vue'
import { reading, speak } from './preferences'
import { IconCopy, IconPaperclip, IconShare, IconVolume, IconPlayerStop } from '@tabler/icons-vue'
import { type Host, notify } from './workspace'
import type { Message } from './session'
import MessageImage from './MessageImage.vue'
import { isImageUpload } from './drafts'
const props = defineProps<{ host: Host; row: Message; path: string }>()
const html = computed(() => markdown.render(props.row.text || ''))
const uploads = computed(() => props.row.local?.files ?? props.row.uploads)
const pictures = computed(() => uploads.value?.filter(isImageUpload) ?? props.row.images ?? [])
const fileNames = computed(
  () => uploads.value?.filter((f) => !isImageUpload(f)).map((f) => f.name) ?? props.row.files ?? [],
)
const speechId = computed(() => props.host.id + '/' + props.path.split('/')[1] + '/' + props.row.id)
function code(e: MouseEvent) {
  const target = (e.target as HTMLElement).closest('.copy-code')
  if (target) void copy(target.parentElement?.querySelector('code')?.textContent || '')
}
async function share() {
  const text = props.row.text
  if (!navigator.share) return copy(text)
  try {
    await navigator.share({ text })
  } catch (e) {
    if ((e as Error).name !== 'AbortError') await copy(text)
  }
}
async function copy(text: string) {
  try {
    await copyText(text)
    notify('已复制')
  } catch (e) {
    notify(e)
  }
}
</script>
<script lang="ts">
// No raw HTML, automatic navigation, or external image requests from a reply.
const markdown = new MarkdownIt({ html: false, breaks: true, linkify: false })
markdown.disable(['image', 'link', 'autolink'])
for (const name of ['fence', 'code_block']) {
  const render = markdown.renderer.rules[name]!
  markdown.renderer.rules[name] = (...args) =>
    '<div class="code-wrapper"><button class="copy-code">复制代码</button>' + render(...args) + '</div>'
}
</script>
<template>
  <div v-if="row.role === 'user'" class="user-message">
    <MessageImage v-for="(source, i) in pictures" :key="i" :host="host" :path="path" :source="source" user />
    <div v-for="(name, i) in fileNames" :key="'file-' + i" class="row sent-file">
      <IconPaperclip /><span>{{ name }}</span>
    </div>
    <div v-if="row.text?.trim()" class="question">{{ row.text }}</div>
  </div>
  <template v-else>
    <div class="prose" v-html="html" @click="code"></div>
    <div v-if="row.files?.length" class="assistant-files">
      <div v-for="(name, i) in row.files" :key="i" class="row sent-file">
        <IconPaperclip /><span>{{ name }}</span>
      </div>
    </div>
    <MessageImage v-for="id in row.images" :key="id" :host="host" :path="path" :source="id" :user="false" />
  </template>
  <div v-if="row.role === 'assistant' && row.text" class="reply-actions">
    <button class="icon" title="复制回复" @click="copy(row.text)">
      <IconCopy />
    </button>
    <button
      class="icon"
      :title="reading === speechId ? '停止朗读' : '朗读回复'"
      @click="speak(speechId, row.text)"
    >
      <IconPlayerStop v-if="reading === speechId" /><IconVolume v-else />
    </button>
    <button class="icon" title="分享回复" @click="share"><IconShare /></button>
  </div>
</template>
<style>
.code-wrapper {
  position: relative;
}
.copy-code {
  position: absolute;
  top: 7px;
  right: 8px;
  font-size: 12px;
  background: var(--bg);
  border: 1px solid var(--line);
  border-radius: 6px;
  color: var(--second);
  padding: 2px 8px;
  line-height: 1.5;
}
.copy-code:hover {
  background: var(--hover);
  color: var(--text);
}
.code-wrapper pre {
  padding-top: 32px;
}
.prose {
  overflow-wrap: anywhere;
}
.prose pre,
.prose table {
  display: block;
  overflow: auto;
  font-size: 13px;
  line-height: 1.65;
}
.prose pre {
  background: var(--side);
  border: 1px solid var(--line);
  border-radius: 12px;
  padding: 14px 18px;
}
.prose th,
.prose td {
  padding: 6px 12px;
  border-bottom: 1px solid var(--line);
}
.prose :not(pre) > code {
  font-size: 0.91em;
  background: var(--side);
  padding: 2px 5px;
  border-radius: 5px;
}
.prose :is(h1, h2, h3) {
  font-size: 1.15em;
  margin: 16px 0 6px;
}
.prose :is(ol, ul) {
  padding-left: 1.5em;
}
.assistant-files {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-top: 8px;
}
.reply-actions {
  display: flex;
  align-items: center;
  gap: 2px;
  margin: 4px 0 0 -6px;
}
.reply-actions .icon {
  color: var(--dim);
}
.reply-actions .icon:hover {
  color: var(--text);
}
</style>
