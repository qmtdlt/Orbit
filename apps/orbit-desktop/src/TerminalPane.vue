<script setup lang="ts">
import { copyText } from './clipboard'
import { onMounted, onBeforeUnmount, ref, watch, nextTick } from 'vue'
import { Channel, invoke } from '@tauri-apps/api/core'
import { Terminal } from '@xterm/xterm'
import { FitAddon } from '@xterm/addon-fit'
import '@xterm/xterm/css/xterm.css'
import { type Device, notify } from './workspace'

const props = defineProps<{ remote?: Device; cwd?: string; visible: boolean }>()
const surface = ref<HTMLElement>()
const route = ref('正在打开…')
const ended = ref(false)
const term = new Terminal({
  fontFamily: 'Menlo, Consolas, monospace',
  fontSize: 13,
  lineHeight: 1.25,
  scrollback: 5000,
  cursorBlink: true,
  theme: { background: '#20212a', foreground: '#e4e5ef', cursor: '#c8bdff' },
})
const fit = new FitAddon()
let id = '',
  disposed = false,
  epoch = 0,
  resize: ResizeObserver
function sendSize() {
  if (id && !ended.value) void invoke('resize', { id, cols: term.cols, rows: term.rows }).catch(notify)
}
function measure() {
  if (surface.value?.clientWidth && surface.value?.clientHeight) fit.fit()
}
async function start() {
  const serial = ++epoch
  id = ''
  ended.value = false
  route.value = '正在打开…'
  term.reset()
  term.clear()
  measure()
  const output = new Channel<ArrayBuffer>()
  output.onmessage = (chunk) => {
    if (disposed || serial !== epoch) return
    if (chunk.byteLength) term.write(new Uint8Array(chunk))
    else {
      ended.value = true
      route.value = '已退出'
    }
  }
  try {
    const [key, label] = await invoke<[string, string]>('start', {
      remote: props.remote ?? null,
      cwd: props.cwd ?? null,
      cols: term.cols,
      rows: term.rows,
      output,
    })
    if (disposed || serial !== epoch) {
      await invoke('close', { id: key })
      return
    }
    id = key
    if (!ended.value) route.value = label
    sendSize()
    if (props.visible) term.focus()
  } catch (e) {
    if (!disposed) {
      ended.value = true
      route.value = '打开失败'
      term.writeln(String(e))
    }
  }
}
onMounted(() => {
  term.loadAddon(fit)
  term.open(surface.value!)
  term.onData((data) => {
    if (id && !ended.value) void invoke('write', { id, data }).catch(notify)
  })
  term.onResize(sendSize)
  term.attachCustomKeyEventHandler((e) => {
    if (e.type === 'keydown' && e.ctrlKey && e.shiftKey && e.code === 'KeyC' && term.hasSelection()) {
      void copyText(term.getSelection()).catch(notify)
      return false
    }
    return true
  })
  resize = new ResizeObserver(measure)
  resize.observe(surface.value!)
  void start()
})
watch(
  () => props.visible,
  async (visible) => {
    if (visible) {
      await nextTick()
      measure()
      term.focus()
    }
  },
)
onBeforeUnmount(() => {
  disposed = true
  resize.disconnect()
  if (id) void invoke('close', { id }).catch(notify)
  term.dispose()
})
</script>
<template>
  <div class="terminal" v-show="visible">
    <div class="row shell-caption">
      <strong>{{ remote ? remote.user + '@' + remote.name : '本地终端' }}</strong>
      <span class="grow cut">{{ remote ? 'SSH · ' : '' }}{{ route }}</span>
      <button v-if="ended" @click="start">重新打开</button>
    </div>
    <div ref="surface" class="xterm-host"></div>
  </div>
</template>
<style scoped>
.terminal {
  background: #20212a;
  color: #e3e3ed;
  display: flex;
  flex-direction: column;
  flex: 1;
  min-height: 0;
}
.xterm-host {
  flex: 1;
  min-height: 0;
  padding: 12px 8px 8px 12px;
  overflow: hidden;
}
.xterm-host :deep(.xterm) {
  height: 100%;
}
</style>
