#!/bin/sh
set -eu

# Cargo also invokes the runner for tests and benchmarks. Only sign Orbit's debug binary.
case "$1" in
    */debug/orbit-desktop) ;;
    *) exec "$@" ;;
esac

# Avoid choosing a different team based on Keychain ordering.
requested=${ORBIT_DEV_SIGNING_IDENTITY:-}
identity=$(/usr/bin/security find-identity -v -p codesigning | /usr/bin/awk -v requested="$requested" '
    /"Apple Development: / && (requested == "" || toupper(requested) == toupper($2)) {
        hash = $2
        count++
    }
    END { if (count == 1) print hash }
')

if [ -z "$identity" ]; then
    if [ -n "$requested" ]; then
        echo "ORBIT_DEV_SIGNING_IDENTITY 未匹配有效的 Apple Development 证书，请检查 SHA-1 指纹。" >&2
        exit 1
    fi
    echo "Orbit 未找到唯一的 Apple Development 证书。重新编译后钥匙串可能再次请求授权，可设置 ORBIT_DEV_SIGNING_IDENTITY 指定证书。" >&2
    exec "$@"
fi

# Reuse the signature until Cargo replaces the binary or the developer changes certificates.
identifier=com.qmtdlt.orbit.desktop.dev
requirement="identifier \"$identifier\" and certificate leaf = H\"$identity\""
if ! /usr/bin/codesign --verify -R="$requirement" "$1" 2>/dev/null; then
    /usr/bin/codesign --force --sign "$identity" --timestamp=none --identifier "$identifier" "$1"
fi

exec "$@"
