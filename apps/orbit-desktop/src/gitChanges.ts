export const sectionNames = { staged: '已暂存', unstaged: '未暂存', untracked: '未跟踪' }
export interface GitFile {
  section: keyof typeof sectionNames
  status: string
  path: string
  added: number
  removed: number
  note?: string
}

export interface GitListing {
  branch: string
  files: GitFile[]
  partial?: boolean
}

export interface GitPreview {
  diff: string
  note?: string
}

export function summarize(files: GitFile[]) {
  const paths = new Set<string>()
  let added = 0,
    removed = 0,
    incomplete = false
  for (const file of files) {
    paths.add(file.path)
    added += file.added
    removed += file.removed
    if (file.note) incomplete = true
  }
  return { count: paths.size, added, removed, incomplete }
}

// Limit DOM nodes even for generated files containing hundreds of thousands of lines.
export function diffRows(text: string) {
  const limit = 4000
  const lines = text
    .replace(/\r\n/g, '\n')
    .replace(/\n$/, '')
    .split('\n', limit + 1)
  let before = 0,
    after = 0,
    inHunk = false
  const rows = lines.slice(0, limit).map((line) => {
    const start = line.match(/^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/)
    let kind = '',
      number: number | undefined
    if (start) {
      before = Number(start[1])
      after = Number(start[2])
      inHunk = true
      kind = 'hunk'
    } else if (line.startsWith('diff --git ') || (!inHunk && /^(---|\+\+\+) /.test(line))) {
      inHunk = false
      kind = 'meta'
    } else if (line.startsWith('+')) {
      kind = 'add'
      if (inHunk) number = after++
    } else if (line.startsWith('-')) {
      kind = 'del'
      if (inHunk) number = before++
    } else if (inHunk && line.startsWith(' ')) {
      before++
      number = after++
    } else if (!inHunk) {
      kind = 'meta'
    }
    return { line, kind, number }
  })
  return { rows, clipped: lines.length > limit, numbered: rows.some((row) => row.number !== undefined) }
}
