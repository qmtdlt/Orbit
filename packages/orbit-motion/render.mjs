// Offline artwork export only. Builds consume the checked-in PNGs directly.
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { crc32, deflateSync } from 'node:zlib'
import { catalog, variants, accepted } from './src/catalog.mjs'
import { scenes } from './src/scenes.mjs'
import { planClips } from './src/plan.mjs'

const chrome = process.env.CHROME_BIN || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : 'chromium')
const out = new URL('./assets/codex-status/', import.meta.url)
const index = {}
const sheets = []
const posters = []
const fps = 24

for (const { id, still, duration, loop, posterOf, draw: clip } of [...catalog, ...variants, ...planClips]) {
  const draw = clip || scenes[id] || (await import('./src/' + (accepted[id] ? 'accepted/' : '') + id + '.mjs')).draw
  const frames = Math.round(duration * fps)
  const poster = posterOf ? index[posterOf].poster : posters.length
  index[id] = { frames, poster, loop }
  if (!posterOf) posters.push(draw(still, true))
  sheets.push({ id, columns: 10, frames: Array.from({ length: frames }, (_, i) =>
    draw(loop ? i / fps : duration * i / (frames - 1), true)) })
}
sheets.push({ id: 'posters', columns: 5, frames: posters })

// White strokes add coverage; black strokes cut it away, just like the original SVG mask.
function render({ columns, frames }) {
  const canvas = document.createElement('canvas')
  canvas.width = 150 * columns
  canvas.height = 120 * Math.ceil(frames.length / columns)
  const ctx = canvas.getContext('2d', { willReadFrequently: true })
  ctx.lineJoin = ctx.lineCap = 'round'
  ctx.fillStyle = ctx.strokeStyle = 'white'
  for (const [i, layers] of frames.entries()) {
    ctx.save()
    ctx.translate((i % columns) * 150, Math.floor(i / columns) * 120)
    ctx.scale(150 / 160, 120 / 128)
    ctx.beginPath()
    ctx.rect(0, 0, 160, 128)
    ctx.clip()
    for (const { tag, attrs, fill, stroke, ink } of layers) {
      const path = new Path2D(attrs.d || '')
      if (tag === 'circle') path.arc(attrs.cx, attrs.cy, attrs.r, 0, Math.PI * 2)
      if (fill !== 'none') {
        ctx.globalCompositeOperation = fill === 'black' ? 'destination-out' : 'source-over'
        ctx.fill(path)
      }
      if (stroke > 0 && ink !== 'none') {
        ctx.globalCompositeOperation = ink === 'black' ? 'destination-out' : 'source-over'
        ctx.lineWidth = stroke
        ctx.stroke(path)
      }
    }
    ctx.restore()
  }
  // Only transmit coverage. RGB is always white wherever there is ink.
  const rgba = ctx.getImageData(0, 0, canvas.width, canvas.height).data
  const alpha = new Uint8Array(rgba.length / 4)
  for (let i = 0; i < alpha.length; ++i) alpha[i] = rgba[4 * i + 3]
  let bytes = ''
  for (let i = 0; i < alpha.length; i += 32768)
    bytes += String.fromCharCode(...alpha.subarray(i, i + 32768))
  return btoa(bytes)
}

// Indexed PNG: every palette entry is white. The native decoder gets coverage
// from tRNS, preserving every antialiased edge at its original alpha value.
function chunk(name, payload = Buffer.alloc(0)) {
  const bytes = Buffer.alloc(12 + payload.length)
  bytes.writeUInt32BE(payload.length)
  bytes.write(name, 4, 'ascii')
  payload.copy(bytes, 8)
  bytes.writeUInt32BE(crc32(bytes.subarray(4, -4)), bytes.length - 4)
  return bytes
}

const signature = Buffer.from('89504e470d0a1a0a', 'hex')
const palette = chunk('PLTE', Buffer.alloc(3 * 256, 255))
const transparency = chunk('tRNS', Buffer.from(Array.from({ length: 256 }, (_, i) => i)))
function encode({ id, columns, frames }, alpha) {
  const width = columns * 150
  const height = Math.ceil(frames.length / columns) * 120
  if (alpha.length !== width * height) throw Error('Unexpected mask size for ' + id)
  const header = Buffer.alloc(13)
  header.writeUInt32BE(width)
  header.writeUInt32BE(height, 4)
  header[8] = 8
  header[9] = 3
  // PNG filter 0 preserves long identical runs of transparent pixels.
  const rows = Buffer.alloc((width + 1) * height)
  const nonempty = new Uint8Array(frames.length)
  for (let y = 0; y < height; ++y) {
    const start = y * width
    const dst = y * (width + 1) + 1
    alpha.copy(rows, dst, start, start + width)
    for (let x = 0; x < width; ++x)
      if (alpha[start + x] === 255) nonempty[Math.floor(y / 120) * columns + Math.floor(x / 150)] = 1
  }
  const missing = nonempty.indexOf(0)
  if (missing !== -1) throw Error(`Empty frame in ${id} at ${missing}`)
  return Buffer.concat([signature, chunk('IHDR', header), palette, transparency,
    chunk('IDAT', deflateSync(rows, { level: 9 })), chunk('IEND')])
}

const tmp = mkdtempSync(join(tmpdir(), 'orbit-status-'))
try {
  const file = join(tmp, 'render.html')
  writeFileSync(file, '<!doctype html><body><script>const frames=' + JSON.stringify(sheets) +
    ';document.body.textContent=JSON.stringify(frames.map(' + render.toString() + '))</script>')
  const html = execFileSync(chrome, ['--headless', '--disable-gpu', '--disable-accelerated-2d-canvas',
    '--disable-extensions', '--disable-background-networking',
    '--no-first-run', '--user-data-dir=' + join(tmp, 'profile'), '--dump-dom', pathToFileURL(file).href],
    { encoding: 'utf8', maxBuffer: 128 << 20, timeout: 120000 })
  const data = html.match(/<body>(\["[A-Za-z0-9+/=",]+\])<\/body>/)?.[1]
  if (!data) throw Error('Chrome did not return the alpha masks')
  const masks = JSON.parse(data)
  if (masks.length !== sheets.length) throw Error('Incomplete export')
  // Check all frames before replacing any of the existing sheets.
  const images = sheets.map((sheet, i) => encode(sheet, Buffer.from(masks[i], 'base64')))
  mkdirSync(out, {recursive:true})
  for (const [i, { id }] of sheets.entries()) writeFileSync(new URL(id + '.png', out), images[i])
  writeFileSync(new URL('index.json', out), JSON.stringify(index, null, 2) + '\n')
} finally {
  rmSync(tmp, {recursive:true, force:true})
}
