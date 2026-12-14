<script setup lang="ts">
import { computed, ref, watch, nextTick } from 'vue'
import DOMPurify from 'dompurify'
import { IconX, IconLink, IconTerminal2 } from '@tabler/icons-vue'
import Modal from './Modal.vue'
import TerminalPane from './TerminalPane.vue'
import { active, api, artifacts, panel, shellTabs, shellId, openShell, closeShell, notify } from './workspace'

const path = ref(''),
  file = ref(''),
  loading = ref(false)
const content = computed(() => artifacts.get(active.value?.key || ''))
const html = computed(() => {
  const raw = file.value || content.value?.html
  if (!raw || panel.value !== 'preview') return ''
  const safe = DOMPurify.sanitize(raw, {
    WHOLE_DOCUMENT: true,
    FORBID_TAGS: [
      'base',
      'meta',
      'link',
      'form',
      'iframe',
      'object',
      'embed',
      'audio',
      'video',
      'source',
      'portal',
    ],
    FORBID_ATTR: ['href', 'xlink:href', 'srcset', 'action', 'formaction', 'target', 'ping'],
    ALLOW_DATA_ATTR: false,
    ALLOWED_URI_REGEXP: /^data:image\/(png|gif|jpeg|webp);base64,/i,
  })
  return (
    `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">` +
    safe
  )
})
let revision = 0
function resetPreview() {
  revision++
  file.value = ''
  path.value = ''
  loading.value = false
}
watch(active, resetPreview)
async function load() {
  const tab = active.value
  if (!tab || !path.value.trim()) return
  const key = ++revision
  loading.value = true
  file.value = ''
  try {
    const result = await api<string>(tab.host, 'projects/' + tab.project.id + '/html-preview', {
      path: path.value.trim(),
    })
    if (key === revision) file.value = result
  } catch (e) {
    notify(e)
  } finally {
    if (key === revision) loading.value = false
  }
}
function showTerminal() {
  if (!shellTabs.value.length) openShell()
  else panel.value = 'shell'
}
watch([shellId, panel], async () => {
  await nextTick()
  if (panel.value === 'shell')
    document.querySelector('.shell-tabs .chosen')?.scrollIntoView({ inline: 'nearest', block: 'nearest' })
})
const closing = ref('')
function confirmClose() {
  closeShell(closing.value)
  closing.value = ''
}
</script>
<template>
  <section id="panel" v-show="panel">
    <slot />
    <Modal v-if="closing" title="结束终端会话？" @close="closing = ''">
      <p>
        {{ shellTabs.find((t) => t.id === closing)?.name }}
        中运行的程序可能会中断。如需保留会话，可以隐藏右侧面板。
      </p>
      <div class="row">
        <span class="grow"></span>
        <button @click="closing = ''">保留会话</button>
        <button class="danger" @click="confirmClose">结束并关闭</button>
      </div>
    </Modal>
    <div class="row" id="panelNav">
      <button :class="{ active: panel === 'diff' }" @click="panel = 'diff'">更改</button>
      <button :class="{ active: panel === 'preview' }" @click="panel = 'preview'">预览</button>
      <button :class="{ active: panel === 'shell' }" @click="showTerminal">终端</button>
      <div class="grow"></div>
      <button class="icon" title="隐藏面板，保留终端" @click="panel = ''"><IconX /></button>
    </div>
    <div class="shell-tabs" v-show="panel === 'shell'">
      <div v-for="s in shellTabs" :key="s.id" class="row" :class="{ chosen: shellId === s.id }">
        <button :title="s.cwd" @click="shellId = s.id">
          <IconLink v-if="s.remote" /><IconTerminal2 v-else />{{ s.name }}
        </button>
        <button class="icon" :title="'关闭 ' + s.name" @click="closing = s.id"><IconX /></button>
      </div>
    </div>
    <TerminalPane
      v-for="s in shellTabs"
      :key="s.id"
      :remote="s.remote"
      :cwd="s.cwd"
      :visible="panel === 'shell' && shellId === s.id"
    />
    <div id="panelBody" v-if="panel === 'diff'">
      <strong>回复中的代码更改</strong>
      <pre
        v-if="content?.diff"
      ><span v-for="(line,index) in content.diff.split('\n')" :key="index" :class="{add:line.startsWith('+'),del:line.startsWith('-')}">{{line||' '}}</span></pre>
      <p v-else>最近一条回复中没有 Diff 代码块。</p>
    </div>
    <div v-if="panel === 'preview'" class="preview">
      <form v-if="active" @submit.prevent="load" class="row">
        <input class="grow" placeholder="项目内的 HTML 路径" v-model="path" />
        <button :disabled="loading">{{ loading ? '读取中…' : '打开' }}</button>
        <button type="button" v-if="file" @click="resetPreview">返回</button>
      </form>
      <iframe
        v-if="html"
        title="静态 HTML 预览"
        sandbox=""
        referrerpolicy="no-referrer"
        :srcdoc="html"
      ></iframe>
      <p v-else>可预览回复中的 HTML 代码块，或打开当前项目中的 HTML 文件。脚本和外部资源已禁用。</p>
    </div>
  </section>
</template>
<style scoped>
.preview {
  display: flex;
  flex: 1;
  flex-direction: column;
  min-height: 0;
}
.preview form,
.preview p {
  padding: 14px;
  font-size: 13px;
  color: var(--second);
}
.preview iframe {
  border: 0;
  flex: 1;
  background: #fff;
}
</style>
