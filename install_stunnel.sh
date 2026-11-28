#!/usr/bin/env bash
# ==============================================================================
# Debian Stunnel (stunnel4) 交互式一键安装与管理脚本
# 适用系统: Debian 10 / 11 / 12 / 13 及 Ubuntu 衍生版
# ==============================================================================

set -uo pipefail

CONFIG_FILE="/etc/stunnel/stunnel.conf"
DEFAULT_FILE="/etc/default/stunnel4"
CERT_FILE="/etc/stunnel/stunnel.pem"
LOG_DIR="/var/log/stunnel4"
LOG_FILE="${LOG_DIR}/stunnel.log"
SCRIPT_URL="https://raw.githubusercontent.com/GogogogoDAI/Stunnel_ins/refs/heads/main/install_stunnel.sh"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

info()    { echo -e "${BLUE}[INFO]${NC} $*"; }
success() { echo -e "${GREEN}[OK]${NC} $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }

check_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        error "请使用 root 权限运行此脚本 (例如: sudo bash $0)"
        exit 1
    fi
}

check_debian() {
    if [[ ! -f /etc/debian_version ]] || ! command -v apt-get >/dev/null 2>&1; then
        error "本脚本仅支持 Debian / Ubuntu (基于 apt-get 的系统)。"
        exit 1
    fi
}

is_valid_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 ))
}

is_valid_service_name() {
    local name="$1"
    [[ "$name" =~ ^[a-zA-Z0-9_-]+$ ]]
}

prompt_default() {
    local prompt_msg="$1"
    local default_val="$2"
    local input_val=""
    if ! read -r -p "${prompt_msg} [默认: ${default_val}]: " input_val; then
        echo "" >&2
        exit 1
    fi
    echo "${input_val:-$default_val}"
}

prompt_port() {
    local prompt_msg="$1"
    local default_val="$2"
    local port=""
    while true; do
        port="$(prompt_default "$prompt_msg" "$default_val")"
        if is_valid_port "$port"; then
            echo "$port"
            return 0
        fi
        warn "端口无效，请输入 1-65535 之间的整数。"
    done
}

install_dependencies() {
    info "正在更新软件包索引并安装 stunnel4 与 openssl..."
    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get update -y; then
        error "apt-get update 失败，请检查网络或软件源配置。"
        return 1
    fi
    if ! apt-get install -y stunnel4 openssl ca-certificates; then
        error "安装 stunnel4 失败。"
        return 1
    fi
    success "stunnel4 与依赖安装完成。"
}

enable_stunnel_default() {
    # Debian 上 /etc/default/stunnel4 默认 ENABLED=0，必须改为 1 才能正常启动
    if [[ -f "$DEFAULT_FILE" ]]; then
        if grep -qE '^ENABLED=' "$DEFAULT_FILE"; then
            sed -i 's/^ENABLED=.*/ENABLED=1/' "$DEFAULT_FILE"
        else
            echo "ENABLED=1" >> "$DEFAULT_FILE"
        fi
        success "已启用 ${DEFAULT_FILE} (ENABLED=1)。"
    fi
}

setup_directories() {
    mkdir -p /etc/stunnel "$LOG_DIR"
    if id -u stunnel4 >/dev/null 2>&1; then
        chown -R stunnel4:stunnel4 "$LOG_DIR"
        mkdir -p /var/run/stunnel4
        chown -R stunnel4:stunnel4 /var/run/stunnel4
        if [[ -d /etc/tmpfiles.d ]]; then
            echo "d /run/stunnel4 0750 stunnel4 stunnel4 -" > /etc/tmpfiles.d/stunnel4.conf
            systemd-tmpfiles --create /etc/tmpfiles.d/stunnel4.conf >/dev/null 2>&1 || true
        fi
    fi
}

generate_self_signed_cert() {
    local cn
    local days
    cn="$(prompt_default "请输入证书域名/IP (Common Name / SAN)" "stunnel.local")"
    days="$(prompt_default "请输入证书有效期 (天)" "3650")"
    while ! [[ "$days" =~ ^[0-9]+$ ]] || (( days < 1 )); do
        warn "天数无效，请输入正整数。"
        days="$(prompt_default "请输入证书有效期 (天)" "3650")"
    done

    local san_ext=""
    if [[ "$cn" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        san_ext="IP:${cn}"
    else
        san_ext="DNS:${cn}"
    fi

    local tmp_key tmp_crt
    tmp_key="$(mktemp)"
    tmp_crt="$(mktemp)"

    info "正在生成自签名 ECDSA (P-256) TLS 证书..."
    if ! openssl req -x509 -nodes -days "$days" \
        -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -keyout "$tmp_key" -out "$tmp_crt" \
        -subj "/CN=${cn}" \
        -addext "subjectAltName=${san_ext}" 2>/dev/null; then
        # 兼容较旧版本 OpenSSL (-addext 不可用时回退)
        openssl req -x509 -nodes -days "$days" \
            -newkey rsa:2048 \
            -keyout "$tmp_key" -out "$tmp_crt" \
            -subj "/CN=${cn}"
    fi

    cat "$tmp_key" "$tmp_crt" > "$CERT_FILE"
    rm -f "$tmp_key" "$tmp_crt"
    chmod 600 "$CERT_FILE"
    if id -u stunnel4 >/dev/null 2>&1; then
        chown stunnel4:stunnel4 "$CERT_FILE"
    fi
    success "自签名证书已生成并保存至: ${CERT_FILE}"
}

write_global_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        local backup="${CONFIG_FILE}.bak.$(date +%Y%m%d%H%M%S)"
        cp "$CONFIG_FILE" "$backup"
        info "已备份原配置到: ${backup}"
    fi

    local uid_lines=""
    if id -u stunnel4 >/dev/null 2>&1; then
        uid_lines=$'setuid = stunnel4\nsetgid = stunnel4\npid = /var/run/stunnel4/stunnel.pid'
    else
        uid_lines="pid = /var/run/stunnel.pid"
    fi

    local tls_lines=""
    local stunnel_ver=""
    stunnel_ver="$(stunnel4 -version 2>&1 | sed -nE 's/.*stunnel ([0-9]+\.[0-9]+).*/\1/p' | head -n1 || true)"
    if [[ -n "$stunnel_ver" ]] && dpkg --compare-versions "$stunnel_ver" ge "5.49" 2>/dev/null; then
        tls_lines="sslVersionMin = TLSv1.2"
    else
        tls_lines=$'sslVersion = TLSv1.2\noptions = NO_SSLv2\noptions = NO_SSLv3\noptions = NO_TLSv1\noptions = NO_TLSv1_1'
    fi

    cat > "$CONFIG_FILE" <<EOF
; Generated by install_stunnel.sh
${uid_lines}
output = ${LOG_FILE}
debug = notice

; TLS 安全强化设置
${tls_lines}
EOF
    chmod 644 "$CONFIG_FILE"
    success "已初始化全局配置: ${CONFIG_FILE}"
}

remove_service_block() {
    local svc_name="$1"
    if [[ ! -f "$CONFIG_FILE" ]]; then
        return 0
    fi
    awk -v target="[$svc_name]" '
        BEGIN { skip = 0 }
        /^[[:space:]]*\[.*\][[:space:]]*$/ {
            line = $0
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
            if (line == target) {
                skip = 1
                next
            } else {
                skip = 0
            }
        }
        skip == 0 { print }
    ' "$CONFIG_FILE" > "${CONFIG_FILE}.tmp" && mv "${CONFIG_FILE}.tmp" "$CONFIG_FILE"
}

list_configured_services() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        return 0
    fi
    sed -nE 's/^[[:space:]]*\[([^]]+)\][[:space:]]*$/\1/p' "$CONFIG_FILE"
}

configure_service_interactive() {
    local svc_name mode_choice accept_addr connect_addr
    echo ""
    echo -e "${CYAN}--- 配置 Stunnel 转发服务 ---${NC}"

    while true; do
        svc_name="$(prompt_default "请输入服务名称 (仅限字母、数字、下划线、短横线)" "https-tunnel")"
        if is_valid_service_name "$svc_name"; then
            break
        fi
        warn "服务名称格式不合法。"
    done

    if [[ -f "$CONFIG_FILE" ]] && grep -qFx "[${svc_name}]" "$CONFIG_FILE"; then
        warn "配置中已存在 [${svc_name}]。"
        local overwrite
        overwrite="$(prompt_default "是否覆盖该服务配置? (y/n)" "y")"
        if [[ ! "$overwrite" =~ ^[Yy]$ ]]; then
            info "已取消添加/修改。"
            return 1
        fi
        remove_service_block "$svc_name"
    fi

    echo "请选择运行模式:"
    echo "  1) 服务端模式 (Server): 接收外部 TLS 加密连接 -> 转发到本地明文端口"
    echo "  2) 客户端模式 (Client): 接收本地明文连接 -> 通过 TLS 转发到远程服务端"
    read -r -p "请输入选项 [1/2, 默认 1]: " mode_choice
    mode_choice="${mode_choice:-1}"

    local service_block=""
    if [[ "$mode_choice" == "2" ]]; then
        # 客户端模式
        local local_port remote_host remote_port verify_choice
        local_port="$(prompt_port "请输入本地监听端口 (accept)" "8080")"
        local bind_ip
        bind_ip="$(prompt_default "请输入本地监听地址 (仅本机填 127.0.0.1，全网卡填 0.0.0.0)" "127.0.0.1")"
        accept_addr="${bind_ip}:${local_port}"

        while true; do
            read -r -p "请输入远程 Stunnel 服务端地址 (IP 或域名): " remote_host
            [[ -n "$remote_host" ]] && break
            warn "远程地址不能为空。"
        done
        remote_port="$(prompt_port "请输入远程 Stunnel 服务端端口" "443")"
        connect_addr="${remote_host}:${remote_port}"

        echo "是否校验证书链 (自签名证书通常选 n)?"
        verify_choice="$(prompt_default "启用系统 CA 证书校验? (y/n)" "n")"

        service_block=$'\n'"[${svc_name}]"$'\n'
        service_block+="client = yes"$'\n'
        service_block+="accept = ${accept_addr}"$'\n'
        service_block+="connect = ${connect_addr}"$'\n'
        if [[ "$verify_choice" =~ ^[Yy]$ ]]; then
            service_block+="verifyChain = yes"$'\n'
            service_block+="CApath = /etc/ssl/certs"$'\n'
            service_block+="checkHost = ${remote_host}"$'\n'
        fi
    else
        # 服务端模式
        local listen_port target_addr cert_choice cert_path key_path
        listen_port="$(prompt_port "请输入服务端对外 TLS 监听端口 (accept)" "443")"
        accept_addr="0.0.0.0:${listen_port}"
        target_addr="$(prompt_default "请输入后端明文目标地址 (host:port)" "127.0.0.1:80")"

        echo "请选择 TLS 证书来源:"
        echo "  1) 自动生成自签名证书 (${CERT_FILE})"
        echo "  2) 使用已有证书与私钥 (如 Let's Encrypt)"
        read -r -p "请输入选项 [1/2, 默认 1]: " cert_choice
        cert_choice="${cert_choice:-1}"

        service_block=$'\n'"[${svc_name}]"$'\n'
        service_block+="client = no"$'\n'
        service_block+="accept = ${accept_addr}"$'\n'
        service_block+="connect = ${target_addr}"$'\n'

        if [[ "$cert_choice" == "2" ]]; then
            while true; do
                read -r -p "请输入证书文件路径 (如 /etc/letsencrypt/live/example.com/fullchain.pem): " cert_path
                [[ -f "$cert_path" ]] && break
                warn "文件不存在: ${cert_path}"
            done
            while true; do
                read -r -p "请输入私钥文件路径 (如 /etc/letsencrypt/live/example.com/privkey.pem): " key_path
                [[ -f "$key_path" ]] && break
                warn "文件不存在: ${key_path}"
            done
            service_block+="cert = ${cert_path}"$'\n'
            service_block+="key = ${key_path}"$'\n'
        else
            if [[ -f "$CERT_FILE" ]]; then
                local regen
                regen="$(prompt_default "检测到已有证书 ${CERT_FILE}，是否重新生成? (y/n)" "n")"
                if [[ "$regen" =~ ^[Yy]$ ]]; then
                    generate_self_signed_cert
                fi
            else
                generate_self_signed_cert
            fi
            service_block+="cert = ${CERT_FILE}"$'\n'
        fi

        offer_ufw_allow "$listen_port"
    fi

    printf "%s" "$service_block" >> "$CONFIG_FILE"
    success "已写入服务 [${svc_name}] 配置。"
}

offer_ufw_allow() {
    local port="$1"
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        local allow_ufw
        allow_ufw="$(prompt_default "检测到 UFW 防火墙已开启，是否放行 TCP 端口 ${port}? (y/n)" "y")"
        if [[ "$allow_ufw" =~ ^[Yy]$ ]]; then
            ufw allow "${port}/tcp" && success "已放行端口 ${port}/tcp。"
        fi
    fi
}

restart_and_verify() {
    if [[ ! -f "$CONFIG_FILE" ]] || [[ -z "$(list_configured_services)" ]]; then
        warn "当前配置中没有任何 [服务] 段，stunnel4 无法启动，请先添加转发服务。"
        return 1
    fi

    if grep -qE '^[[:space:]]*options[[:space:]]*=[[:space:]]*NO_TLSv1\.1' "$CONFIG_FILE"; then
        warn "检测到旧配置中的无效选项 NO_TLSv1.1，正在自动替换为 sslVersionMin = TLSv1.2..."
        sed -i '/^[[:space:]]*sslVersion[[:space:]]*=/d; /^[[:space:]]*options[[:space:]]*=[[:space:]]*NO_SSLv/d; /^[[:space:]]*options[[:space:]]*=[[:space:]]*NO_TLSv/d' "$CONFIG_FILE"
        awk '
            BEGIN { added = 0 }
            !added && /^[[:space:]]*\[/ {
                print "sslVersionMin = TLSv1.2"
                print ""
                added = 1
            }
            { print }
            END {
                if (!added) print "sslVersionMin = TLSv1.2"
            }
        ' "$CONFIG_FILE" > "${CONFIG_FILE}.tmp" && mv "${CONFIG_FILE}.tmp" "$CONFIG_FILE"
    fi

    info "正在启用并重启 stunnel4 服务..."
    systemctl daemon-reload >/dev/null 2>&1 || true
    if ! systemctl enable stunnel4 >/dev/null 2>&1; then
        warn "设置开机自启 (systemctl enable stunnel4) 失败，请手动检查。"
    fi

    if systemctl restart stunnel4; then
        sleep 1
        if systemctl is-active --quiet stunnel4; then
            success "stunnel4 服务启动成功并正在运行！"
            if command -v ss >/dev/null 2>&1; then
                echo -e "${CYAN}当前 Stunnel 监听端口:${NC}"
                ss -tulnp | grep -i stunnel || true
            fi
            return 0
        fi
    fi

    error "stunnel4 启动失败，请查看最近日志:"
    journalctl -u stunnel4 -n 20 --no-pager 2>/dev/null || tail -n 20 "$LOG_FILE" 2>/dev/null || true
    return 1
}

full_install_flow() {
    install_dependencies || return 1
    enable_stunnel_default
    setup_directories
    write_global_config

    while true; do
        configure_service_interactive || true
        local more
        more="$(prompt_default "是否继续添加另一个转发服务? (y/n)" "n")"
        [[ "$more" =~ ^[Yy]$ ]] || break
    done

    restart_and_verify
}

add_service_flow() {
    if ! command -v stunnel4 >/dev/null 2>&1; then
        warn "尚未安装 stunnel4，请先执行选项 1 进行安装。"
        return 1
    fi
    if [[ ! -f "$CONFIG_FILE" ]]; then
        setup_directories
        write_global_config
    fi
    configure_service_interactive && restart_and_verify
}

delete_service_flow() {
    local services=()
    while IFS= read -r svc; do
        [[ -n "$svc" ]] && services+=("$svc")
    done < <(list_configured_services)

    if (( ${#services[@]} == 0 )); then
        warn "当前配置中没有任何可删除的转发服务。"
        return 0
    fi

    echo ""
    echo -e "${CYAN}--- 删除 Stunnel 转发服务 ---${NC}"
    local i
    for i in "${!services[@]}"; do
        echo "  $((i + 1))) ${services[$i]}"
    done
    echo "  0) 取消"

    local idx
    read -r -p "请选择要删除的服务序号 [0-${#services[@]}]: " idx || return 0
    if [[ "$idx" == "0" ]] || [[ -z "$idx" ]]; then
        info "已取消删除。"
        return 0
    fi
    if ! [[ "$idx" =~ ^[0-9]+$ ]] || (( idx < 1 || idx > ${#services[@]} )); then
        warn "无效序号。"
        return 1
    fi

    local target_svc="${services[$((idx - 1))]}"
    local confirm
    confirm="$(prompt_default "确认删除服务 [${target_svc}]? (y/n)" "n")"
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        info "已取消删除。"
        return 0
    fi

    remove_service_block "$target_svc"
    success "已删除服务 [${target_svc}]。"

    if [[ -n "$(list_configured_services)" ]]; then
        restart_and_verify
    else
        warn "已无剩余转发服务，正在停止 stunnel4..."
        systemctl stop stunnel4 2>/dev/null || true
    fi
}

cert_manage_flow() {
    echo ""
    echo -e "${CYAN}=== TLS 自签名证书管理 (${CERT_FILE}) ===${NC}"
    if [[ -f "$CERT_FILE" ]]; then
        openssl x509 -in "$CERT_FILE" -noout -subject -issuer -dates -ext subjectAltName 2>/dev/null || \
            openssl x509 -in "$CERT_FILE" -noout -subject -issuer -dates 2>/dev/null || \
            warn "无法解析证书内容。"
    else
        warn "尚未生成默认自签名证书 (${CERT_FILE})。"
    fi

    echo ""
    local regen
    regen="$(prompt_default "是否立即重新生成自签名证书并重启服务? (y/n)" "n")"
    if [[ "$regen" =~ ^[Yy]$ ]]; then
        setup_directories
        generate_self_signed_cert
        if [[ -n "$(list_configured_services)" ]]; then
            restart_and_verify
        fi
    fi
}

self_update_flow() {
    local script_path="${BASH_SOURCE[0]}"
    if command -v readlink >/dev/null 2>&1; then
        script_path="$(readlink -f "$script_path" 2>/dev/null || echo "$script_path")"
    fi

    local tmp_file
    tmp_file="$(mktemp)"
    info "正在从 GitHub 获取最新脚本..."

    if command -v curl >/dev/null 2>&1; then
        if ! curl -fsSL "$SCRIPT_URL" -o "$tmp_file"; then
            rm -f "$tmp_file"
            error "下载脚本失败，请检查网络连接。"
            return 1
        fi
    elif command -v wget >/dev/null 2>&1; then
        if ! wget -qO "$tmp_file" "$SCRIPT_URL"; then
            rm -f "$tmp_file"
            error "下载脚本失败，请检查网络连接。"
            return 1
        fi
    else
        rm -f "$tmp_file"
        error "系统未安装 curl 或 wget，无法在线更新。"
        return 1
    fi

    if [[ ! -s "$tmp_file" ]] || ! head -n 1 "$tmp_file" | grep -q '^#!/usr/bin/env bash'; then
        rm -f "$tmp_file"
        error "下载内容校验失败，已中止更新。"
        return 1
    fi

    if [[ -f "$script_path" ]] && cmp -s "$tmp_file" "$script_path"; then
        rm -f "$tmp_file"
        success "当前脚本已是最新版本。"
        return 0
    fi

    chmod +x "$tmp_file"
    if mv "$tmp_file" "$script_path"; then
        success "脚本已更新，正在重新启动..."
        exec "$script_path"
    else
        rm -f "$tmp_file"
        error "写入脚本文件失败: ${script_path}"
        return 1
    fi
}

show_status() {
    echo ""
    echo -e "${CYAN}=== Stunnel 运行状态 ===${NC}"
    if systemctl list-unit-files | grep -q '^stunnel4'; then
        systemctl status stunnel4 --no-pager -l || true
    else
        warn "未检测到 stunnel4 系统服务。"
    fi

    echo ""
    echo -e "${CYAN}=== 当前配置文件 (${CONFIG_FILE}) ===${NC}"
    if [[ -f "$CONFIG_FILE" ]]; then
        cat "$CONFIG_FILE"
    else
        warn "配置文件不存在。"
    fi
}

manage_service_flow() {
    echo ""
    echo "  1) 启动 / 重启 stunnel4"
    echo "  2) 停止 stunnel4"
    echo "  3) 查看实时日志 (Ctrl+C 退出)"
    read -r -p "请选择 [1-3]: " act
    case "$act" in
        1) restart_and_verify ;;
        2) systemctl stop stunnel4 && success "stunnel4 已停止。" ;;
        3)
            if [[ -f "$LOG_FILE" ]]; then
                tail -f "$LOG_FILE"
            else
                journalctl -u stunnel4 -f
            fi
            ;;
        *) warn "无效选项。" ;;
    esac
}

uninstall_flow() {
    echo ""
    warn "即将停止并卸载 stunnel4。"
    local confirm
    confirm="$(prompt_default "确认继续卸载? (y/n)" "n")"
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        info "已取消卸载。"
        return 0
    fi

    systemctl stop stunnel4 2>/dev/null || true
    systemctl disable stunnel4 2>/dev/null || true

    local purge_cfg
    purge_cfg="$(prompt_default "是否同时删除 /etc/stunnel 配置文件与证书? (y/n)" "n")"
    if [[ "$purge_cfg" =~ ^[Yy]$ ]]; then
        apt-get purge -y stunnel4
        rm -rf /etc/stunnel "$LOG_DIR"
        success "已彻底卸载 stunnel4 并清理配置与证书。"
    else
        apt-get remove -y stunnel4
        success "已卸载 stunnel4（保留了 /etc/stunnel 配置）。"
    fi
    apt-get autoremove -y >/dev/null 2>&1 || true
}

main_menu() {
    check_root
    check_debian

    while true; do
        echo ""
        echo -e "${GREEN}=========================================${NC}"
        echo -e "${GREEN}   Debian Stunnel 交互式安装与管理脚本   ${NC}"
        echo -e "${GREEN}=========================================${NC}"
        echo "  1) 一键安装并配置 Stunnel (初始化)"
        echo "  2) 添加 / 修改转发服务"
        echo "  3) 删除转发服务"
        echo "  4) 查看运行状态与当前配置"
        echo "  5) 服务控制 (重启 / 停止 / 看日志)"
        echo "  6) 证书管理 (查看 / 重签自签名证书)"
        echo "  7) 更新脚本 (从 GitHub 拉取最新版)"
        echo "  8) 卸载 Stunnel"
        echo "  0) 退出"
        echo ""
        read -r -p "请输入选项 [0-8]: " choice || exit 0
        case "$choice" in
            1) full_install_flow ;;
            2) add_service_flow ;;
            3) delete_service_flow ;;
            4) show_status ;;
            5) manage_service_flow ;;
            6) cert_manage_flow ;;
            7) self_update_flow ;;
            8) uninstall_flow ;;
            0) exit 0 ;;
            *) warn "无效输入，请输入 0-8。" ;;
        esac
    done
}

main_menu "$@"
