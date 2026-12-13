# Sourced by runtime.sh. Only a build-pinned archive may be installed.
dependency_root="$HOME/Library/Application Support/Netinfo VPN/Dependencies"
bundle="$dependency_root/runtime-1"
release="$resources/Dependencies-SHA256.txt"
source_file="$resources/Dependencies-URL.txt"
max_archive_bytes=1073741824

runtime_present() {
    local dir="${1:-$bundle}"
    [[ -f "$dir/version" && "$(cat "$dir/version")" == 1 &&
       -x "$dir/bin/docker" && -x "$dir/bin/colima" && -x "$dir/bin/limactl" &&
       -x "$dir/python/bin/python3.13" &&
       -f "$dir/base.img.gz" && -f "$dir/netinfo-vpn-image.tar.gz" &&
       -f "$dir/share/lima/lima-guestagent.Linux-aarch64.gz" ]]
}
fallback() {
    echo "$1"
    echo '请选择团队提供的 Netinfo-Dependencies-1-arm64.zip，然后继续准备。'
    exit 20
}
install_archive() {
    local archive=$1 expected actual
    expected=$(awk 'NR==1 {print $1}' "$release")
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || { echo '发布校验信息无效。'; exit 1; }
    actual=$(shasum -a 256 < "$archive")
    [[ "${actual%% *}" == "$expected" ]] || { echo '依赖包校验失败，请重新获取对应版本。'; exit 1; }
    echo '校验通过，正在安装依赖…'
    ditto -x -k "$archive" "$stage/extracted"
    runtime_present "$stage/extracted/runtime-1" || { echo '依赖包组件不完整。'; exit 1; }
    # Atomic directory replacement within the same volume. An incomplete old copy is kept on failure.
    if [[ -e "$bundle" ]]; then
        mv "$bundle" "$stage/previous"
    fi
    if ! mv "$stage/extracted/runtime-1" "$bundle"; then
        if [[ -e "$stage/previous" ]]; then mv "$stage/previous" "$bundle"; fi
        exit 1
    fi
}
ensure_dependencies() {
    runtime_present && return 0
    local archive="${1:-}" url= stats code bytes speed
    mkdir -p "$dependency_root"
    stage=$(mktemp -d "$dependency_root/.install.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    if [[ -z "$archive" ]]; then
        if [[ -f "$source_file" ]]; then url=$(cat "$source_file"); fi
        [[ "$url" == https://* ]] || fallback '此版本尚未配置在线依赖下载地址。'
        echo '正在检测依赖下载站…'
        stats=$(curl -qfsSL --proto '=https' --proto-redir '=https' --connect-timeout 4 \
            --max-time 10 --range 0-262143 --max-filesize 262144 -o /dev/null \
            -w '%{http_code} %{size_download} %{speed_download}' "$url") ||
            fallback '下载站暂时无法完成测速。'
        read -r code bytes speed <<< "$stats"
        [[ "$code" == 206 && "$bytes" == 262144 ]] &&
            awk -v speed="$speed" 'BEGIN {exit !(speed >= 524288)}' ||
            fallback '下载速度不足 512 KB/s，建议使用离线依赖包。'
        echo '正在下载依赖包…'
        archive="$stage/dependencies.zip"
        curl -qfL --proto '=https' --proto-redir '=https' --connect-timeout 6 \
            --max-time 1200 --speed-limit 131072 --speed-time 20 \
            --max-filesize "$max_archive_bytes" -o "$archive" "$url" ||
            fallback '在线下载未完成。'
    fi
    [[ -f "$archive" ]] || fallback '找不到所选的依赖包。'
    install_archive "$archive"
}
