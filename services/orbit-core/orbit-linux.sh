#!/usr/bin/env bash
# Orbit Core launcher managed by orbit-linux.sh
set -euo pipefail

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

usage='用法：orbit 更新并启动，orbit restart 仅重启，orbit stop 停止，bash orbit-linux.sh --install 安装命令'
(( $# <= 1 )) || fail "$usage"
action=${1-update}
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
    update|restart|stop|-Stop) ;;
    *) fail "$usage" ;;
esac

unit=orbit-core.service
exec 9>"${XDG_RUNTIME_DIR:-/run/user/$UID}/orbit-core-command.lock"
flock -n 9 || fail '另一个 orbit 命令正在执行，请稍后再试。'

if [[ $action == stop || $action == -Stop ]]; then
    systemctl --user stop "$unit"
    printf 'Orbit Core 已停止。\n'
    exit 0
fi

main_pid() {
    systemctl --user show "$unit" --property=MainPID --value
}

restart_core() {
    local expected=${1:-} previous pid status deadline
    previous=$(main_pid) || return 1
    systemctl --user restart "$unit" || return 1
    deadline=$((SECONDS + 15))
    while (( SECONDS < deadline )); do
        pid=$(main_pid) || return 1
        if [[ $pid =~ ^[1-9][0-9]*$ && $pid != "$previous" ]] &&
            [[ -z $expected || /proc/$pid/exe -ef $expected ]] &&
            status=$(curl -q --noproxy '*' -s -o /dev/null -w '%{http_code}' --max-time 1 http://127.0.0.1:47821/orbit/ready) &&
            [[ $status == 204 ]] && systemctl --user is-active --quiet "$unit" &&
            [[ $(main_pid) == "$pid" ]]; then
            printf 'Orbit Core 已就绪（PID %s）。\n' "$pid"
            return 0
        fi
        sleep 0.2
    done
    return 1
}

command -v curl >/dev/null || fail '缺少 curl，无法检查 Orbit Core 是否就绪。'
if [[ $action == restart ]]; then
    restart_core || fail "重启失败，请运行 journalctl --user -u $unit -n 30 查看日志。"
    exit 0
fi

base="$HOME/.local/share/orbit-core"
repo="$HOME/Orbit"
current="$base/current"
[[ -L $current && -x $current/orbit-core ]] || fail "找不到现有版本 $current/orbit-core。"
start=$(systemctl --user show "$unit" --property=ExecStart --value)
[[ $start == *"path=$current/orbit-core ;"* ]] || fail '服务启动路径与 current 不匹配，未切换版本。'
command -v go >/dev/null || fail '找不到 Go，请检查当前用户的 PATH。'
[[ -d $repo/.git && -f $repo/services/orbit-core/go.mod ]] || fail "找不到 $repo 源码。只重启请用 orbit restart。"
cd "$repo"
[[ $(git branch --show-current) == main ]] || fail 'Orbit 源码不在 main 分支，已保留现场。'
changes=$(git status --porcelain)
[[ -z $changes ]] || fail "请先处理 $repo 中的未提交改动。只重启请用 orbit restart。"

printf '正在同步 Orbit main…\n'
GIT_TERMINAL_PROMPT=0 git fetch --quiet --no-tags origin main ||
    fail '拉取失败，原服务未变。只重启请用 orbit restart。'
revision=$(git rev-parse --verify 'FETCH_HEAD^{commit}')
git merge-base --is-ancestor HEAD "$revision" || fail '本地有未推送的提交或分支已分叉，未覆盖本地代码。'
git merge --quiet --ff-only "$revision"

old=$(readlink "$current")
stage=$(mktemp -d "$base/releases/.build.XXXXXXXX")
pending=''
switch_release() {
    ln -s -- "$1" "$stage/link" && mv -Tf -- "$stage/link" "$current"
}

cleanup() {
    local result=$?
    set +e
    trap - EXIT
    trap '' INT TERM HUP PIPE
    if [[ -n $pending && $(readlink "$current") == "$pending" ]]; then
        printf '新版未能就绪，正在恢复上一版本…\n' >&2
        if switch_release "$old"; then
            systemctl --user reset-failed "$unit" 2>/dev/null || :
            restart_core "$current/orbit-core" || printf '旧版也未能启动，请检查服务日志。\n' >&2
        else
            printf '恢复版本链接失败，旧版本仍在 %s。\n' "$old" >&2
        fi
    fi
    rm -f -- "$stage/link" "$stage/release/orbit-core"
    if [[ -d $stage/release ]]; then rmdir -- "$stage/release"; fi
    rmdir -- "$stage"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

printf '正在构建 Orbit Core %s…\n' "${revision:0:12}"
cd services/orbit-core
if [[ -z ${GOPROXY:-} && -f $base/goproxy ]]; then
    GOPROXY=$(<"$base/goproxy")
    export GOPROXY
fi
mkdir -m 700 -- "$stage/release"
GOWORK=off go build -mod=readonly -trimpath -o "$stage/release/orbit-core" ./cmd/orbit-core ||
    fail '构建失败，原服务未变。'

# Never overwrite the running binary. A repeated build of the same version reuses its release.
digest=$(sha256sum "$stage/release/orbit-core")
target="releases/git-${revision:0:12}-${digest:0:12}"
if [[ -e $base/$target ]]; then
    cmp -s "$stage/release/orbit-core" "$base/$target/orbit-core" || fail '已有版本与新构建不一致，未切换。'
else
    mv -T -- "$stage/release" "$base/$target"
fi
[[ $(readlink "$current") == "$old" ]] || fail '构建期间当前版本已变更，未切换。'
if [[ $old != "$target" ]]; then
    pending=$target
    switch_release "$target"
fi
restart_core "$base/$target/orbit-core" || fail "启动失败，请运行 journalctl --user -u $unit -n 30 查看日志。"
pending=''
