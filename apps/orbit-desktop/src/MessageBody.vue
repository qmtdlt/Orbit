<script setup lang="ts">
import MarkdownIt from 'markdown-it'
import { computed, ref } from 'vue'
import { reading, speak } from './preferences'
import { load, save } from './store'
import { IconCopy, IconPaperclip, IconShare, IconVolume, IconPlayerStop } from '@tabler/icons-vue'
import { api, type Host, notify } from './workspace'
import type { Message } from './session'
const props = defineProps<{ host: Host; row: Message; path: string }>()
const images = ref<Record<string, string>>({})
const html = computed(() => markdown.render(props.row.text || ''))
async function image(id: string) {
  try {
    const key = 'image/' + props.path + id
    let data = await load<string>(props.host.id, key)
    if (!data) {
      data = await api<string>(props.host, props.path + 'images/' + id)
      void save(props.host.id, key, data).catch(notify)
    }
    const mime = data.startsWith('/9j') ? 'jpeg' : data.startsWith('R0l') ? 'gif' : 'png'
    images.value[id] = 'data:image/' + mime + ';base64,' + data
  } catch (e) {
    notify(e)
  }
}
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
    await navigator.clipboard.writeText(text)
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
  <div v-if="row.role === 'user'" class="question">{{ row.text }}</div>
  <div v-else class="prose" v-html="html" @click="code"></div>
  <div v-for="f in row.files" :key="f" class="row"><IconPaperclip />{{ f }}</div>
  <div v-for="id in row.images" :key="id">
    <img v-if="images[id]" :src="images[id]" alt="消息附件" class="picture" />
    <button v-else @click="image(id)">查看图片</button>
  </div>
  <button
    v-if="row.role === 'assistant' && row.text"
    class="icon copy"
    title="复制回复"
    @click="copy(row.text)"
  >
    <IconCopy />
  </button>
  <template v-if="row.role === 'assistant' && row.text">
    <button class="icon" title="朗读或停止" @click="speak(speechId, row.text)">
      <IconPlayerStop v-if="reading === speechId" /><IconVolume v-else />
    </button>
    <button class="icon" title="分享回复，系统不支持时复制文字" @click="share"><IconShare /></button>
  </template>
</template>
<style>
.code-wrapper {
  position: relative;
}
.copy-code {
  position: absolute;
  top: 4px;
  right: 8px;
  font-size: 12px;
  background: var(--side);
  color: var(--dim);
  padding: 4px;
}
.code-wrapper pre {
  padding-top: 34px;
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
.picture {
  max-width: 100%;
  max-height: 370px;
  border-radius: 12px;
}
.copy {
  color: var(--dim);
  margin-left: -6px;
}
</style>
