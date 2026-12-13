import { notify } from './workspace'
interface Recognition {
  lang: string
  processLocally?: boolean
  continuous: boolean
  start: () => void
  stop: () => void
  abort: () => void
  onresult: (e: { results: ArrayLike<ArrayLike<{ transcript: string }>>; resultIndex: number }) => void
  onerror: () => void
  onend: () => void
}
export function localDictation(append: (text: string) => void, done: () => void) {
  const w = window as unknown as Record<string, new () => Recognition>
  const Engine = w.SpeechRecognition || w.webkitSpeechRecognition
  const fallback = navigator.platform.startsWith('Mac')
    ? '本机离线识别不可用，可用系统听写快捷键输入'
    : '本机离线识别不可用，可按 Win + H 输入'
  if (!Engine) {
    notify(fallback)
    return
  }
  try {
    const engine = new Engine()
    if (!('processLocally' in engine)) {
      notify(fallback)
      return
    }
    engine.lang = 'zh-CN'
    engine.processLocally = true
    engine.continuous = true
    engine.onresult = (e) => {
      for (let i = e.resultIndex; i < e.results.length; i++) append(e.results[i][0].transcript)
    }
    engine.onerror = () => notify(fallback)
    engine.onend = done
    engine.start()
    return engine
  } catch {
    notify(fallback)
  }
}
