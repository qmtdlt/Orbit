const deviceNames = {
  mac: 'Mac',
  windows: 'Windows',
  linux: 'Linux',
  iphone: 'iPhone',
  ipad: 'iPad',
  android: 'Android 手机',
  androidTablet: 'Android 平板',
}
type DeviceKind = keyof typeof deviceNames
type DesktopKind = 'mac' | 'windows' | 'linux'
export const deviceLabels = { ...deviceNames, computer: '电脑', client: '客户端' }
export type DeviceIconKind = keyof typeof deviceLabels

export function knownDeviceKind(kind?: string) {
  return typeof kind === 'string' && Object.hasOwn(deviceNames, kind) ? (kind as DeviceKind) : undefined
}

function desktopKind(): DesktopKind | undefined {
  const platform = `${globalThis.navigator?.platform || ''} ${globalThis.navigator?.userAgent || ''}`
  if (/^Mac|Macintosh/i.test(platform)) return 'mac'
  if (/^Win|Windows/i.test(platform)) return 'windows'
  if (/Linux/i.test(platform)) return 'linux'
}
export const localKind = desktopKind()
export const defaultClientName = 'Orbit · ' + (localKind ? deviceNames[localKind] : '桌面端')

// Names are a display fallback for older rosters and never establish a device's identity.
function namedComputer(name: string): DesktopKind | undefined {
  if (/(?:^|[^a-z])i?mac(?:os|book(?:air|pro)?|mini|pro|studio)?(?![a-z])/i.test(name)) return 'mac'
  if (/(?:^|[^a-z])win(?:dows)?(?![a-z])/i.test(name)) return 'windows'
  if (/linux|ubuntu/i.test(name)) return 'linux'
}

export function computerKind(os: string | undefined, name: string): DeviceIconKind {
  os = os?.trim()
  if (!os) return namedComputer(name) ?? 'computer'
  if (/^(darwin|macos|mac)$/i.test(os)) return 'mac'
  if (/^(windows|win|win32)$/i.test(os)) return 'windows'
  if (/^(linux|ubuntu)$/i.test(os)) return 'linux'
  return 'computer'
}

export function clientKind(kind?: string, name = '', local = false): DeviceIconKind {
  const reported = (local && localKind) || knownDeviceKind(kind)
  if (reported) return reported
  if (/iphone/i.test(name)) return 'iphone'
  if (/ipad/i.test(name)) return 'ipad'
  if (/android|安卓/i.test(name)) return /tablet|平板/i.test(name) ? 'androidTablet' : 'android'
  if (/^DT190[12]A$/i.test(name.trim())) return 'android'
  return namedComputer(name) ?? 'client'
}
