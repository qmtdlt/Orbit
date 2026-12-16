// The static links and checksums belong to the last complete release. Switch
// them together only when the manifest covers every installer on this page.
async function loadDownloads() {
  const response = await fetch('https://raw.githubusercontent.com/qmtdlt/Orbit/orbit-downloads/downloads.json', {
    cache: 'no-cache',
    credentials: 'omit',
  })
  if (!response.ok) return

  const manifest = await response.json()
  const links = document.querySelectorAll('#downloads .packages a:not(.ios-source)')
  if (manifest?.schemaVersion !== 1 || !manifest.packages ||
      Object.keys(manifest.packages).length !== links.length) return

  const releases = 'https://github.com/qmtdlt/Orbit/releases'
  const versionPattern = /^(?:0|[1-9]\d{0,2})(?:\.(?:0|[1-9]\d{0,2})){2}$/
  const downloads = new Map()
  for (const link of links) {
    // The checked-in HTML defines the allowed filenames, including letter case.
    const name = link.href.split('/').pop()
    if (link.href !== `${releases}/latest/download/${name}` || downloads.has(name)) return
    const entry = manifest.packages[name]
    if (typeof entry?.version !== 'string' || !versionPattern.test(entry.version) ||
        entry.url !== `${releases}/download/v${entry.version}/${name}` ||
        typeof entry.sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(entry.sha256)) return
    downloads.set(name, { link, entry })
  }

  const lines = Array.from(downloads, ([name, { entry }]) => `${entry.sha256}  ${name}\n`)
  const checksums = document.getElementById('download-checksums')
  checksums.href = URL.createObjectURL(new Blob(lines, { type: 'text/plain;charset=utf-8' }))
  checksums.download = 'SHA256SUMS.txt'
  for (const { link, entry } of downloads.values()) {
    const version = document.createElement('span')
    version.className = 'package-version'
    version.textContent = 'v' + entry.version
    link.querySelector('span').append(version)
    link.setAttribute('aria-label', link.getAttribute('aria-label') + ' 版本 ' + entry.version)
    link.href = entry.url
  }
  document.getElementById('download-fallback').hidden = true
}

loadDownloads().catch(() => {
  // Keep the complete release available if the manifest cannot be read.
})
