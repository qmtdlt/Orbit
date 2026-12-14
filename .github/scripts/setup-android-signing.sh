#!/bin/bash
# macOS only. Run once for the first public APK.
set -euo pipefail
set +x
umask 077
repo=qmtdlt/Orbit
key="$HOME/.config/orbit/android-release.p12"
service=qmtdlt.Orbit.android-release
account=orbit

# Check for existing keys before writing anything.
names=$(gh secret list -R "$repo" --json name --jq '.[].name')
if grep -Eq '^ANDROID_KEYSTORE_(BASE64|PASSWORD)$' <<< "$names" ||
   [[ -e "$key" || -L "$key" ]] ||
   security find-generic-password -s "$service" -a "$account" >/dev/null 2>&1; then
  echo '发现已有签名配置，已停止。请核对原密钥，勿重复生成。' >&2
  exit 1
fi
mkdir -p "$(dirname "$key")"
password=$(openssl rand -hex 32)
# Store the password in the login keychain without exposing it in process arguments.
printf '%s' "$password" | /usr/bin/swift -e '
import Foundation
import Security
let data = FileHandle.standardInput.readDataToEndOfFile()
guard data.count == 64 else { exit(1) }
let item: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "qmtdlt.Orbit.android-release",
    kSecAttrAccount as String: "orbit",
    kSecValueData as String: data
]
let result = SecItemAdd(item as CFDictionary, nil)
guard result == errSecSuccess else {
    print("Keychain error \(result)")
    exit(1)
}
'
tool="/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/keytool"
[[ -x "$tool" ]] || tool=keytool
ORBIT_PASS="$password" "$tool" -genkeypair -storetype PKCS12 -keystore "$key" \
  -storepass:env ORBIT_PASS -alias orbit -keyalg RSA -keysize 3072 -validity 10000 \
  -dname 'CN=Orbit Android, O=qmtdlt'
chmod 600 "$key"
ORBIT_PASS="$password" "$tool" -list -keystore "$key" -alias orbit -storepass:env ORBIT_PASS
base64 < "$key" | gh secret set ANDROID_KEYSTORE_BASE64 -R "$repo"
printf '%s' "$password" | gh secret set ANDROID_KEYSTORE_PASSWORD -R "$repo"
unset password
names=$(gh secret list -R "$repo" --json name --jq '.[].name')
grep -Fx ANDROID_KEYSTORE_BASE64 <<< "$names"
grep -Fx ANDROID_KEYSTORE_PASSWORD <<< "$names"
