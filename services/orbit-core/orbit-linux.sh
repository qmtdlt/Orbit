#!/usr/bin/env bash
# Orbit Core launcher managed by orbit-linux.sh
set -euo pipefail

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

usage='用法：orbit [restart|stop] 或 bash orbit-linux.sh --install'
(( $# <= 1 )) || fail "$usage"
action=${1-restart}
case $action in
    --install)
        target="$HOME/.local/bin/orbit"
        existing=$(command -v orbit || true)
        [[ -z $existing || $existing == "$target" ]] || fail "已有其他 orbit 命令，未覆盖 $existing"
        if [[ -e $target || -L $target ]]; then
            if [[ ! -f $target || -L $target || ! -O $target ]] ||
                [[ $(sed -n '2p;2q' "$target") != '# Orbit Core launcher managed by orbit-linux.sh' ]]; then
                fail "已有其他文件，未覆盖 $target"
            fi
        fi
        mkdir -p -- "$HOME/.local/bin"
        tmp=$(mktemp "$target.XXXXXX")
        trap 'rm -f -- "$tmp"' EXIT
        install -m 755 -- "${BASH_SOURCE[0]}" "$tmp"
        mv -Tf -- "$tmp" "$target"
        printf '已安装 %s\n' "$target"
        if [[ :$PATH: != *":$HOME/.local/bin:"* ]]; then
            printf '%s\n' '当前终端请先执行 export PATH="$HOME/.local/bin:$PATH"'
        fi
        exit 0
        ;;
    restart|stop|-Stop) ;;
    *) fail "$usage" ;;
esac

unit=orbit-core.service
exec 9>"${XDG_RUNTIME_DIR:-/run/user/$UID}/orbit-core-command.lock"
flock -n 9 || fail '另一个 orbit 命令正在执行，请稍后再试。'

if [[ $action != restart ]]; then
    systemctl --user stop "$unit"
    printf 'Orbit Core 已停止。\n'
    exit 0
fi

main_pid() {
    systemctl --user show "$unit" --property=MainPID --value
}

command -v curl >/dev/null || fail '缺少 curl，无法检查 Orbit Core 是否就绪。'
previous=$(main_pid)
systemctl --user restart "$unit"

# A successful restart job can finish before Core has bound its HTTP listener.
deadline=$((SECONDS + 12))
while (( SECONDS < deadline )); do
    current=$(main_pid)
    if [[ $current =~ ^[1-9][0-9]*$ && $current != "$previous" ]] &&
        status=$(curl -q --noproxy '*' -s -o /dev/null -w '%{http_code}' --max-time 1 http://127.0.0.1:47821/orbit/ready) &&
        [[ $status == 204 ]] && systemctl --user is-active --quiet "$unit" &&
        [[ $(main_pid) == "$current" ]]; then
        printf 'Orbit Core 已就绪（PID %s）。\n' "$current"
        exit 0
    fi
    sleep 0.2
done
fail "Orbit Core 未就绪，请运行 journalctl --user -u $unit -n 30 查看日志。"
