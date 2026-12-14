<script lang="ts">
import index from '../../../packages/orbit-motion/assets/codex-status/index.json'

export type MotionID = keyof typeof index

// Vite emits local asset URLs. Only the poster and the currently visible sheet are decoded.
const images = import.meta.glob<string>('../../../packages/orbit-motion/assets/codex-status/*.png', {
  eager: true,
  import: 'default',
  query: '?url',
})
const url = (id: MotionID | 'posters') => images[`../../../packages/orbit-motion/assets/codex-status/${id}.png`]
const posterRows = Math.floor(Math.max(...Object.values(index).map((entry) => entry.poster)) / 5) + 1
const position = (frame: number, columns: number, rows: number) =>
  `translate(${(-(frame % columns) * 100) / columns}%, ${(-Math.floor(frame / columns) * 100) / rows}%)`
</script>

<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'

const props = defineProps<{
  motion: MotionID
  small?: boolean
  still?: boolean
  planCompleted?: number
}>()
const viewport = ref<HTMLSpanElement>()
const sheet = ref<HTMLSpanElement>()
const reduced = window.matchMedia('(prefers-reduced-motion: reduce)')
const enabled = ref(false)
const inView = ref(false)
let observer: IntersectionObserver | undefined
let played = false

function updateMotion() {
  enabled.value = !document.hidden && !reduced.matches
}
onMounted(() => {
  updateMotion()
  document.addEventListener('visibilitychange', updateMotion)
  reduced.addEventListener('change', updateMotion)
  observer = new IntersectionObserver(([entry]) => (inView.value = entry.isIntersecting))
  if (viewport.value) observer.observe(viewport.value)
})
onBeforeUnmount(() => {
  observer?.disconnect()
  document.removeEventListener('visibilitychange', updateMotion)
  reduced.removeEventListener('change', updateMotion)
})

watch(
  [() => props.motion, () => props.planCompleted, sheet, enabled, inView, () => props.still],
  async ([id, count, node, allowed, visible, still], [previous, lastCount], cleanup) => {
    if (!node) return
    // The plan instance is keyed by turn. Mounting, re-entering the viewport and
    // changing the total alone never count as progress, even with the same artwork.
    const advanced = count != null && lastCount != null && count > lastCount
    if (previous !== id || advanced) played = false
    const { poster, frames, loop } = index[id]
    function showPoster() {
      if (!node) return
      node.style.setProperty('--sheet', `url("${url('posters')}")`)
      node.style.width = '500%'
      node.style.height = posterRows * 100 + '%'
      node.style.transform = position(poster, 5, posterRows)
    }
    showPoster()
    if (!allowed || !visible || played || still) return
    if (count != null && !advanced) return

    let cancelled = false
    let animation: Animation | undefined
    cleanup(() => {
      cancelled = true
      animation?.cancel()
    })
    const image = new Image()
    image.src = url(id)
    try {
      await image.decode()
    } catch {
      return // Keep the static pose if this sheet cannot be decoded.
    }
    if (cancelled) return
    node.style.setProperty('--sheet', `url("${url(id)}")`)
    const rows = Math.ceil(frames / 10)
    node.style.width = '1000%'
    node.style.height = rows * 100 + '%'
    // Animate a clipped layer, not the chat's layout or reactive state. Hold the final
    // frame for a full tick, including on sheets whose last row is only partly filled.
    const poses = Array.from({ length: frames + 1 }, (_, i) => ({
      transform: position(Math.min(i, frames - 1), 10, rows),
      easing: 'steps(1, end)',
    }))
    animation = node.animate(poses, { duration: (frames * 1000) / 24, iterations: loop ? Infinity : 1 })
    if (!loop) {
      played = true
      animation.onfinish = () => {
        if (!cancelled) showPoster()
      }
    }
  },
)
</script>

<template>
  <span ref="viewport" class="codex-motion" :class="{ small }" aria-hidden="true">
    <span ref="sheet"></span>
  </span>
</template>

<style scoped>
.codex-motion {
  position: relative;
  display: inline-block;
  width: 50px;
  height: 40px;
  flex: none;
  overflow: hidden;
  contain: strict;
}
.codex-motion.small {
  width: calc(100px / 3);
  height: calc(80px / 3);
}
.codex-motion > span {
  position: absolute;
  top: 0;
  left: 0;
  background: currentColor;
  -webkit-mask: var(--sheet) 0 0 / 100% 100% no-repeat;
  mask: var(--sheet) 0 0 / 100% 100% no-repeat;
}
</style>
