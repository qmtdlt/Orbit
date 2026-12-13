<script setup lang="ts">
import { ref, onBeforeUnmount, nextTick } from 'vue'
import jsQR from 'jsqr'
defineProps<{ label: string }>()
const value = defineModel<string>({ required: true })
const video = ref<HTMLVideoElement>(),
  camera = ref(false),
  error = ref('')
let stream: MediaStream | undefined,
  timer = 0
function stop() {
  clearInterval(timer)
  stream?.getTracks().forEach((t) => t.stop())
  camera.value = false
}
onBeforeUnmount(stop)
function scan(image: CanvasImageSource, w: number, h: number) {
  if (!w || !h) return false
  const cv = document.createElement('canvas'),
    scale = Math.min(1, 1800 / Math.max(w, h))
  cv.width = w * scale
  cv.height = h * scale
  const ctx = cv.getContext('2d')!
  ctx.drawImage(image, 0, 0, cv.width, cv.height)
  const result = jsQR(ctx.getImageData(0, 0, cv.width, cv.height).data, cv.width, cv.height)
  if (!result) return false
  value.value = result.data.trim()
  error.value = ''
  stop()
  return true
}
async function photo(e: Event) {
  const target = e.target as HTMLInputElement,
    file = target.files?.[0]
  target.value = ''
  if (!file) return
  try {
    const bitmap = await createImageBitmap(file)
    if (!scan(bitmap, bitmap.width, bitmap.height)) error.value = '未识别到二维码'
    bitmap.close()
  } catch {
    error.value = '无法读取二维码图片'
  }
}
async function toggle() {
  if (camera.value) return stop()
  camera.value = true
  error.value = ''
  try {
    stream = await navigator.mediaDevices.getUserMedia({ video: true })
    await nextTick()
    if (!video.value) return stop()
    video.value.srcObject = stream
    timer = window.setInterval(() => {
      const v = video.value
      if (v) scan(v, v.videoWidth, v.videoHeight)
    }, 350)
  } catch {
    stop()
    error.value = '相机不可用，请导入二维码图片或粘贴链接'
  }
}
</script>
<template>
  <label
    >{{ label
    }}<input
      v-model.trim="value"
      type="password"
      placeholder="粘贴 orbit://workspace/… 链接"
      autocomplete="off"
      autofocus
  /></label>
  <div class="row">
    <button class="secondary" @click="toggle">{{ camera ? '停止扫描' : '扫码' }}</button
    ><button class="secondary" @click="($refs.file as HTMLInputElement).click()">从图片识别</button
    ><input hidden style="display: none" type="file" accept="image/*" ref="file" @change="photo" />
  </div>
  <video v-if="camera" ref="video" autoplay playsinline muted style="width: 100%"></video>
  <p role="alert" class="alert" v-if="error">{{ error }}</p>
</template>
<style scoped>
.row,
video {
  margin-top: 12px;
}
video {
  border-radius: 8px;
  max-height: 220px;
  background: black;
}
</style>
