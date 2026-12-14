import type { Prompt } from './preferences'

export function promptList(input: unknown): Pick<Prompt, 'title' | 'text'>[] {
  if (!Array.isArray(input)) throw Error('快捷提示词列表无效')
  const limit = '快捷提示词最多 1000 条，标题和正文合计不能超过 512 KiB'
  if (input.length > 1000) throw Error(limit)
  let size = 0
  const encoder = new TextEncoder()
  return input.map((item) => {
    const { title, text } = item ?? {}
    if (typeof title !== 'string' || !title.trim() || typeof text !== 'string' || !text.trim())
      throw Error('快捷提示词的标题和正文不能为空')
    size += encoder.encode(title).length + encoder.encode(text).length
    if (size > 512 * 1024) throw Error(limit)
    return { title, text }
  })
}
