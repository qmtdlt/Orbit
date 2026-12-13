import { shallowRef } from 'vue'
export const question = shallowRef<{
  title: string
  detail: string
  button: string
  answer: (value: boolean) => void
}>()
export function confirmAction(title: string, detail: string, button = '确认') {
  if (question.value) return Promise.resolve(false)
  return new Promise<boolean>((resolve) => {
    question.value = {
      title,
      detail,
      button,
      answer: (value) => {
        question.value = undefined
        resolve(value)
      },
    }
  })
}
