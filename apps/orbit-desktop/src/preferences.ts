import { ref, reactive, watch } from 'vue'
import {
  isPermissionGranted,
  requestPermission,
  sendNotification,
  onAction,
} from '@tauri-apps/plugin-notification'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { conversations, openChat, notify, indicators, selection, type Tab } from './workspace'

export interface Prompt {
  id: string
  title: string
  text: string
}
export const preferences = reactive({
  delivery: 'steer',
  alerts: false,
  details: false,
  autoRead: false,
  voice: '',
  rate: 1,
  dictation: 'auto',
  prompts: [
    {
      id: 'manual',
      title: '手动测试',
      text: '修改完成后告诉我改了什么。测试由我手动运行，只有我明确要求时才运行测试。',
    },
    { id: 'analysis', title: '先分析', text: '先分析问题并给出建议，等我确认后再修改代码。' },
    { id: 'push', title: '提交推送', text: '请提交本次改动，并推送到当前分支。' },
  ] as Prompt[],
  promptBackup: undefined as Prompt[] | undefined,
  ...(JSON.parse(localStorage.orbitPreferences || '{}') as Partial<{
    delivery: string
    alerts: boolean
    details: boolean
    autoRead: boolean
    voice: string
    rate: number
    dictation: string
    prompts: Prompt[]
    promptBackup: Prompt[]
  }>),
})
watch(preferences, (p) => (localStorage.orbitPreferences = JSON.stringify(p)))
export function replacePrompts(prompts: Prompt[]) {
  // Commit the replacement and its rollback copy in one storage operation.
  // A quota error must leave both the visible and persisted lists untouched.
  const promptBackup = preferences.prompts
  localStorage.setItem('orbitPreferences', JSON.stringify({ ...preferences, prompts, promptBackup }))
  Object.assign(preferences, { prompts, promptBackup })
}
export async function alerts(enabled: boolean) {
  if (enabled && !(await isPermissionGranted()) && (await requestPermission()) !== 'granted')
    throw Error('请在系统设置中允许 Orbit 发送通知')
  preferences.alerts = enabled
}
export const voices = ref<SpeechSynthesisVoice[]>([])
function refreshVoices() {
  voices.value = window.speechSynthesis?.getVoices() || []
}
refreshVoices()
window.speechSynthesis?.addEventListener('voiceschanged', refreshVoices)
export const reading = ref('')
export function silence() {
  reading.value = ''
  window.speechSynthesis?.cancel()
}
export function speak(id: string, text: string) {
  const stop = reading.value === id
  silence()
  if (stop) return
  if (!window.speechSynthesis) return notify('当前系统未提供朗读引擎')
  const message = new SpeechSynthesisUtterance(
    text.replace(/`{3}[\s\S]*?`{3}/g, ' 代码块 ').replace(/[*#_`]/g, ''),
  )
  message.lang = 'zh-CN'
  message.voice = voices.value.find((v) => v.voiceURI === preferences.voice) || null
  message.rate = preferences.rate
  reading.value = id
  message.onend = message.onerror = () => {
    if (reading.value === id) reading.value = ''
  }
  window.speechSynthesis.speak(message)
}
export function subscribe() {
  void onAction(async (event) => {
    if (event.actionId !== 'tap') return
    const target = conversations.value.find((t) => t.key === event.notification?.extra?.chat)
    if (!target) return
    openChat(target)
    const w = getCurrentWindow()
    await w.unminimize()
    await w.setFocus()
  }).catch(notify)
}
export function completed(tab: Tab, text: string) {
  const focused = selection.value === tab.key && document.hasFocus() && !document.hidden
  if (focused) {
    delete indicators[tab.key]
    if (preferences.autoRead && text) speak(tab.key, text)
    return
  }
  indicators[tab.key] = 'unread'
  if (preferences.alerts)
    sendNotification({
      title: preferences.details ? tab.host.name + ' · ' + tab.session.title : 'Orbit',
      body: preferences.details && text ? text.slice(0, 128) : '有一条新回复',
      extra: { chat: tab.key },
    })
}
