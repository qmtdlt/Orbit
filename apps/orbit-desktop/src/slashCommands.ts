import type { Agent } from './workspace'

export const commandNames = ['compact', 'btw', 'goal', 'plan', 'review', 'status'] as const
export type CommandName = (typeof commandNames)[number]
export type GoalAction = 'pause' | 'resume' | 'clear'

export interface SlashCommand {
  name: CommandName
  text: string
  control?: GoalAction
}

export function parseCommand(input: string): SlashCommand | undefined {
  const value = input.trim()
  const match = /^\/\s*([a-z]+)(?=\s|$)/i.exec(value)
  if (!match) return
  const name = commandNames.find((c) => c === match[1].toLowerCase())
  if (!name) return
  const text = value.slice(match[0].length).trim()
  const control =
    name === 'goal' && /^(pause|resume|clear)$/i.test(text) ? (text.toLowerCase() as GoalAction) : undefined
  return { name, text, control }
}

// Before a takeover these are suggestions only. Never substitute defaults for
// the adapter's explicit (possibly empty) command list.
export function availableCommands(agent: Agent, advertised?: string[]) {
  return commandNames.filter((name) =>
    advertised ? advertised.includes(name) : agent === 'Codex' || (name !== 'review' && name !== 'status'),
  )
}

export function commandIssue(command: SlashCommand, agent: Agent, hasFiles: boolean) {
  if (hasFiles && !(command.name === 'plan' && command.text))
    return command.name === 'plan' ? '请补充计划内容或移除附件' : '这条命令仅支持文字，请先移除附件'
  if (command.name === 'compact' && agent === 'Codex' && command.text)
    return 'Codex 的 /compact 不能附带正文，请在压缩后另发消息'
  if (command.name === 'status' && command.text) return '/status 不需要附带正文'
  if (command.name === 'goal' && agent === 'Codex' && command.text.length > 4000)
    return '目标最多 4000 个字符'
  if (command.control && agent === 'Antigravity') return '当前助手不支持此操作，请直接告诉助手要停止目标'
}
