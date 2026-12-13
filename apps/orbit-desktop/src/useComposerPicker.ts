import { ref, watch } from 'vue'

export function useComposerPicker(isOpen: () => boolean, dismiss: () => void, back: () => void) {
  const root = ref<HTMLElement>()
  const trigger = ref<HTMLButtonElement>()
  function outside(event: Event) {
    if (!root.value?.contains(event.target as Node)) dismiss()
  }
  function escape(event: KeyboardEvent) {
    if (event.key !== 'Escape' || event.isComposing) return
    event.preventDefault()
    event.stopPropagation()
    back()
  }
  watch(isOpen, (open, _, cleanup) => {
    if (!open) return
    document.addEventListener('pointerdown', outside, true)
    document.addEventListener('focusin', outside)
    document.addEventListener('keydown', escape, true)
    cleanup(() => {
      document.removeEventListener('pointerdown', outside, true)
      document.removeEventListener('focusin', outside)
      document.removeEventListener('keydown', escape, true)
    })
  })
  return { root, trigger }
}
