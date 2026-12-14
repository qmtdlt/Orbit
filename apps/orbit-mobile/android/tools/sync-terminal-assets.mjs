// Run manually after updating the desktop xterm dependencies. Android ships
// the resulting scripts directly and does not need Node or a network at build time.
import { copyFileSync, readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const desktop = createRequire(new URL('../../../orbit-desktop/package.json', import.meta.url))
const { transformSync } = desktop('esbuild')
const assets = fileURLToPath(new URL('../app/src/main/assets/terminal/', import.meta.url))

for (const name of ['xterm', 'addon-fit']) {
  const entry = desktop.resolve(`@xterm/${name}`)
  const root = dirname(dirname(entry))
  // Keep the UMD exports (Terminal and FitAddon) on the WebView's window.
  const { code } = transformSync(readFileSync(entry, 'utf8'), {
    target: 'chrome69',
    define: { globalThis: 'window' },
    minify: true,
  })
  writeFileSync(join(assets, `${name}.js`), code)
  copyFileSync(join(root, 'LICENSE'), join(assets, `${name}-LICENSE`))
  if (name === 'xterm') copyFileSync(join(root, 'css/xterm.css'), join(assets, 'xterm.css'))
}
