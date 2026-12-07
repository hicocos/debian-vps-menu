#!/usr/bin/env bash
# ==============================================================================
# Debian VPS 综合运维管理脚本
# 文件名: debian12menu.sh
# 快捷指令: /usr/local/bin/13
# ==============================================================================

# ---------- 全局常量与配置 ----------
SCRIPT_VERSION="1.5.4"
SHORTCUT_PATH="/usr/local/bin/13"
UPDATE_URL="https://raw.githubusercontent.com/hicocos/debian-vps-menu/refs/heads/main/debian12menu.sh"
REBOOT_CRON_TAG="# debian12menu-auto-reboot"
PREVIEW_MODE=0
DEBIAN_VERSION=""
_SSH_ACTIVE_BACKUP_DIR=""
_SSH_ABORT=0

# ---------- 终端颜色定义 ----------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
PLAIN='\033[0m'

# ---------- 通用辅助函数 ----------
pause_and_continue() {
    echo ""
    read -rp "按回车键继续..." _ || true
}

# 安全读取菜单选项：自动剔除 Windows CRLF 残留的 \r 与首尾空格，遇到 EOF 时返回非 0 防止死循环
read_menu_choice() {
    local prompt="$1"
    local __out_var="$2"
    local raw_input=""
    if ! read -rp "$prompt" raw_input; then
        return 1
    fi
    raw_input="${raw_input//$'\r'/}"
    raw_input="${raw_input#"${raw_input%%[![:space:]]*}"}"
    raw_input="${raw_input%"${raw_input##*[![:space:]]}"}"
    printf -v "$__out_var" '%s' "$raw_input"
    return 0
}

# 打印命令行帮助信息
show_help() {
    cat <<EOF
用法: $(basename "$0") [选项]

Debian VPS 综合运维管理脚本 (v${SCRIPT_VERSION})

选项:
  -p, --preview   强制启用纯菜单 UI 预览模式（仅模拟提示，不修改本机系统）
  -v, --version   显示当前脚本版本号并退出
  -h, --help      显示本帮助信息并退出

说明:
  支持 Debian 12 和 Debian 13。其他系统自动进入预览模式。
EOF
}

# 根据系统版本和参数选择运行模式
init_runtime_mode() {
    local arg
    for arg in "$@"; do
        case "$arg" in
            --help|-h)
                show_help
                exit 0
                ;;
            --version|-v)
                echo "debian12menu.sh v${SCRIPT_VERSION}"
                exit 0
                ;;
            --preview|-p)
                PREVIEW_MODE=1
                ;;
            *)
                echo -e "${YELLOW}提示：已忽略未知参数 '${arg}'（使用 --help 查看支持的参数）。${PLAIN}"
                ;;
        esac
    done

    local ID="" VERSION_ID=""
    if [[ -r /etc/os-release ]]; then
        . /etc/os-release
        case "$ID:$VERSION_ID" in
            debian:12|debian:13) DEBIAN_VERSION="$VERSION_ID" ;;
        esac
    fi

    if [[ "$PREVIEW_MODE" -eq 0 && -z "$DEBIAN_VERSION" ]]; then
        PREVIEW_MODE=1
        echo -e "${YELLOW}当前系统已进入预览模式。实际运维操作支持 Debian 12 和 Debian 13。${PLAIN}"
    elif [[ "$PREVIEW_MODE" -eq 1 ]]; then
        echo -e "${YELLOW}【本地预览模式】已通过 --preview 参数启用纯菜单 UI 预览模式（仅模拟提示，不修改系统）。${PLAIN}"
    fi
}

# 预览模式调度封装：预览模式下只打印模拟提示，正式环境下执行真实函数
run_or_preview() {
    local label="$1"
    local fn="$2"
    if [[ "$PREVIEW_MODE" -eq 1 ]]; then
        echo -e "${YELLOW}【预览模式】模拟执行：${label}${PLAIN}"
        return 0
    fi
    "$fn"
}

require_root() {
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        echo -e "${RED}错误：此操作需要 root 权限，请使用 root 用户或 sudo 运行脚本。${PLAIN}"
        return 1
    fi
    return 0
}

# 远程脚本统一执行器：下载到临时文件 -> 非空与 bash -n 校验 -> 独立子 Shell 透传参数执行 -> 自动清理
run_remote_script() {
    local label="$1"
    local url="$2"
    shift 2

    local tmp
    tmp="$(mktemp /tmp/debian12menu_remote.XXXXXX.sh)" || {
        echo -e "${RED}${label}：创建临时文件失败。${PLAIN}"
        return 1
    }

    if command -v curl >/dev/null 2>&1; then
        if ! curl -fsSL "$url" -o "$tmp" || [[ ! -s "$tmp" ]]; then
            echo -e "${RED}${label}：脚本下载失败或内容为空（请检查网络/地址），已中止。${PLAIN}"
            rm -f "$tmp"
            return 1
        fi
    elif command -v wget >/dev/null 2>&1; then
        if ! wget -qO "$tmp" "$url" || [[ ! -s "$tmp" ]]; then
            echo -e "${RED}${label}：脚本下载失败或内容为空（请检查网络/地址），已中止。${PLAIN}"
            rm -f "$tmp"
            return 1
        fi
    else
        echo -e "${RED}${label}：缺少依赖命令 curl / wget，请先执行 [2.2 安装常用依赖]。${PLAIN}"
        rm -f "$tmp"
        return 1
    fi

    if ! bash -n "$tmp" 2>/dev/null; then
        echo -e "${RED}${label}：下载的脚本未通过 bash -n 语法校验（可能为错误页面或下载不完整），已中止。${PLAIN}"
        rm -f "$tmp"
        return 1
    fi

    (
        bash "$tmp" "$@"
    )
    local rc=$?
    rm -f "$tmp"
    return $rc
}

is_valid_ipv4() {
    local ip="$1"
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local IFS='.'
    local -a octets
    read -ra octets <<< "$ip"
    local o
    for o in "${octets[@]}"; do
        # 拒绝类似 01、001 的前导零
        if [[ ${#o} -gt 1 && "$o" == 0* ]]; then
            return 1
        fi
        if (( o < 0 || o > 255 )); then
            return 1
        fi
    done
    return 0
}

is_valid_ipv4_cidr() {
    local cidr="$1"
    [[ "$cidr" =~ ^([^/]+)/([0-9]|[12][0-9]|3[0-2])$ ]] || return 1
    is_valid_ipv4 "${BASH_REMATCH[1]}"
}

# 严格判定软件包是否处于已安装状态（排除 deinstall ok config-files 等残留记录）
is_pkg_installed() {
    [[ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" == "install ok installed" ]]
}

# 读取 glibc 实际生效的系统时区（优先 /etc/localtime 软链，兼容 posix/ 与 right/ 子目录）
get_current_timezone() {
    local localtime_real=""
    if [[ -e /etc/localtime ]]; then
        localtime_real="$(readlink -f /etc/localtime 2>/dev/null || true)"
        if [[ "$localtime_real" == */zoneinfo/* ]]; then
            local tz="${localtime_real#*/zoneinfo/}"
            tz="${tz#posix/}"
            tz="${tz#right/}"
            echo "$tz"
            return 0
        fi
    fi
    return 1
}

# 让独立规则文件在开机时由 nftables 加载
ensure_nftables_main_conf() {
    local main_conf=/etc/nftables.conf
    if [[ -f "$main_conf" ]] && grep -qE '^[[:space:]]*include[[:space:]]+"/etc/nftables\.d/\*\.nft"' "$main_conf"; then
        return 0
    fi
    printf '\ninclude "/etc/nftables.d/*.nft"\n' >> "$main_conf"
}

# 应用专属表，失败时还原原来的规则文件。
apply_nftables_rule() (
    local rule_file="$1"
    local work_dir
    mkdir -p /etc/nftables.d || return 1
    work_dir="$(mktemp -d /etc/nftables.d/.debian-vps-menu.XXXXXX)" || return 1
    trap 'rm -rf -- "$work_dir"' EXIT

    cat > "$work_dir/rule" || return 1
    nft -c -f "$work_dir/rule" || return 1

    exec 9>/run/lock/debian-vps-menu-nftables.lock || return 1
    flock 9 || return 1
    if [[ -e "$rule_file" || -L "$rule_file" ]]; then
        cp -a -- "$rule_file" "$work_dir/previous" || return 1
    fi
    ensure_nftables_main_conf || return 1
    mv -fT -- "$work_dir/rule" "$rule_file" || return 1

    if ! nft -c -f /etc/nftables.conf || ! nft -f "$rule_file"; then
        if [[ -e "$work_dir/previous" || -L "$work_dir/previous" ]]; then
            mv -fT -- "$work_dir/previous" "$rule_file"
        else
            rm -f -- "$rule_file"
        fi
        return 1
    fi

    # 启动 Debian 默认的 nftables 服务会载入含 flush ruleset 的主配置。
    if command -v systemctl >/dev/null 2>&1; then
        systemctl enable nftables >/dev/null 2>&1 \
            || echo -e "${YELLOW}警告：当前规则已加载，但设置 nftables 开机自启失败。${PLAIN}"
    fi
)

# 优先使用 reload 重载 SSH 配置（不中断监听），不支持或失败时回退 restart
reload_or_restart_ssh_service() {
    if command -v systemctl >/dev/null 2>&1; then
        systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null \
            || systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null
    else
        service ssh reload 2>/dev/null || service sshd reload 2>/dev/null \
            || service ssh restart 2>/dev/null || service sshd restart 2>/dev/null
    fi
}

# 两阶段 SSH 修改的中断信号自动回滚处理器（置位 _SSH_ABORT，避免外层函数二次回滚）
ssh_trap_rollback() {
    trap - INT TERM HUP
    _SSH_ABORT=1
    if [[ -n "$_SSH_ACTIVE_BACKUP_DIR" && -d "$_SSH_ACTIVE_BACKUP_DIR" ]]; then
        echo ""
        echo -e "${YELLOW}检测到中断信号，正在自动还原 SSH 配置文件...${PLAIN}"
        restore_ssh_configs "$_SSH_ACTIVE_BACKUP_DIR"
        reload_or_restart_ssh_service
        rm -rf "$_SSH_ACTIVE_BACKUP_DIR"
        _SSH_ACTIVE_BACKUP_DIR=""
        echo -e "${GREEN}已自动回滚 SSH 配置并清理临时备份。${PLAIN}"
    fi
}

backup_ssh_configs() {
    local backup_dir
    backup_dir="$(mktemp -d /tmp/debian12menu_ssh_bak.XXXXXX)" || return 1

    if [[ -f /etc/ssh/sshd_config ]]; then
        cp -a /etc/ssh/sshd_config "$backup_dir/sshd_config" || { rm -rf "$backup_dir"; return 1; }
    fi

    if [[ -d /etc/ssh/sshd_config.d ]]; then
        cp -a /etc/ssh/sshd_config.d "$backup_dir/sshd_config.d" || { rm -rf "$backup_dir"; return 1; }
    fi

    echo "$backup_dir"
}

restore_ssh_configs() {
    local backup_dir="$1"
    [[ -n "$backup_dir" && -d "$backup_dir" ]] || return 1

    if [[ -f "$backup_dir/sshd_config" ]]; then
        cp -a "$backup_dir/sshd_config" /etc/ssh/sshd_config
    fi

    if [[ -d "$backup_dir/sshd_config.d" ]]; then
        mkdir -p /etc/ssh/sshd_config.d
        rm -f /etc/ssh/sshd_config.d/*.conf
        cp -a "$backup_dir/sshd_config.d/." /etc/ssh/sshd_config.d/
    fi
}

# 将多行配置插入 /etc/ssh/sshd_config 的全局区（第一个 Match 块之前）
insert_sshd_global_lines() {
    local lines_block="$1"
    local tmp_file
    tmp_file="$(mktemp)" || return 1

    SSHD_BLOCK="$lines_block" awk '
        BEGIN { inserted = 0 }
        !inserted && /^[[:space:]]*[Mm][Aa][Tt][Cc][Hh][[:space:]]+/ {
            print ENVIRON["SSHD_BLOCK"]
            inserted = 1
        }
        { print }
        END {
            if (!inserted) {
                print ENVIRON["SSHD_BLOCK"]
            }
        }
    ' /etc/ssh/sshd_config > "$tmp_file" && cat "$tmp_file" > /etc/ssh/sshd_config
    local rc=$?
    rm -f "$tmp_file"
    return $rc
}

# 统一清理主配置及 .d/*.conf 中的 Port 项，并写入指定端口列表
set_ssh_ports() {
    local ports=("$@")
    local port_lines=""
    local p

    for p in "${ports[@]}"; do
        if [[ -z "$port_lines" ]]; then
            port_lines="Port ${p}"
        else
            port_lines="${port_lines}"$'\n'"Port ${p}"
        fi
    done

    sed -i -E '/^[[:space:]]*[Pp][Oo][Rr][Tt][[:space:]]+/d' /etc/ssh/sshd_config
    if [[ -d /etc/ssh/sshd_config.d ]]; then
        local conf
        for conf in /etc/ssh/sshd_config.d/*.conf; do
            [[ -f "$conf" ]] || continue
            sed -i -E '/^[[:space:]]*[Pp][Oo][Rr][Tt][[:space:]]+/d' "$conf"
        done
    fi

    insert_sshd_global_lines "$port_lines"
}

# 统一覆盖主配置及 .d/*.conf 中的 PasswordAuthentication / PubkeyAuthentication
set_ssh_auth_options() {
    local pass_val="$1"
    local pubkey_val="$2"
    local auth_lines
    auth_lines="PasswordAuthentication ${pass_val}"$'\n'"PubkeyAuthentication ${pubkey_val}"

    sed -i -E '/^[[:space:]]*([Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd][Aa][Uu][Tt][Hh][Ee][Nn][Tt][Ii][Cc][Aa][Tt][Ii][Oo][Nn]|[Pp][Uu][Bb][Kk][Ee][Yy][Aa][Uu][Tt][Hh][Ee][Nn][Tt][Ii][Cc][Aa][Tt][Ii][Oo][Nn])[[:space:]]+/d' /etc/ssh/sshd_config
    if [[ -d /etc/ssh/sshd_config.d ]]; then
        local conf
        for conf in /etc/ssh/sshd_config.d/*.conf; do
            [[ -f "$conf" ]] || continue
            sed -i -E '/^[[:space:]]*([Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd][Aa][Uu][Tt][Hh][Ee][Nn][Tt][Ii][Cc][Aa][Tt][Ii][Oo][Nn]|[Pp][Uu][Bb][Kk][Ee][Yy][Aa][Uu][Tt][Hh][Ee][Nn][Tt][Ii][Cc][Aa][Tt][Ii][Oo][Nn])[[:space:]]+/d' "$conf"
        done
    fi

    insert_sshd_global_lines "$auth_lines"
}

# 统一覆盖主配置及 .d/*.conf 中的 PermitRootLogin
set_ssh_root_login() {
    local val="$1"

    sed -i -E '/^[[:space:]]*[Pp][Ee][Rr][Mm][Ii][Tt][Rr][Oo][Oo][Tt][Ll][Oo][Gg][Ii][Nn][[:space:]]+/d' /etc/ssh/sshd_config
    if [[ -d /etc/ssh/sshd_config.d ]]; then
        local conf
        for conf in /etc/ssh/sshd_config.d/*.conf; do
            [[ -f "$conf" ]] || continue
            sed -i -E '/^[[:space:]]*[Pp][Ee][Rr][Mm][Ii][Tt][Rr][Oo][Oo][Tt][Ll][Oo][Gg][Ii][Nn][[:space:]]+/d' "$conf"
        done
    fi

    insert_sshd_global_lines "PermitRootLogin ${val}"
}

# 根据 sshd -T 实际生效配置，全面追踪公钥认证来源（支持动态命令、CA 证书、自定义 AuthorizedKeysFile、su/sudo 与本地登录用户）
detect_ssh_authorized_keys() {
    local sshd_dump
    sshd_dump="$(sshd -T 2>/dev/null || true)"
    if [[ -z "$sshd_dump" ]]; then
        echo -e "${YELLOW}警告：无法读取 sshd 生效配置（sshd -T 失败），将按默认 AuthorizedKeysFile 路径检查。${PLAIN}"
    fi

    # 0. 检查 AuthenticationMethods 是否显式排除了 publickey（仅提示不阻断）
    local auth_methods
    auth_methods="$(awk 'tolower($1)=="authenticationmethods" {$1=""; sub(/^[[:space:]]+/, ""); print; exit}' <<< "$sshd_dump")"
    if [[ -n "$auth_methods" && "${auth_methods,,}" != "any" && "${auth_methods,,}" != *publickey* ]]; then
        echo -e "${YELLOW}提示：检测到 sshd 配置了 AuthenticationMethods=${auth_methods}（未包含 publickey），关闭密码前请确认密钥登录可正常通过。${PLAIN}"
    fi

    # 1. 检查动态公钥命令与 SSH CA 证书认证
    local ak_cmd ca_keys
    ak_cmd="$(awk 'tolower($1)=="authorizedkeyscommand" {print $2; exit}' <<< "$sshd_dump")"
    ca_keys="$(awk 'tolower($1)=="trustedusercakeys" {print $2; exit}' <<< "$sshd_dump")"

    if [[ -n "$ak_cmd" && "${ak_cmd,,}" != "none" ]]; then
        echo -e "${GREEN}已检测到 sshd 启用动态公钥认证 (AuthorizedKeysCommand=${ak_cmd})。${PLAIN}"
        return 0
    fi
    if [[ -n "$ca_keys" && "${ca_keys,,}" != "none" ]]; then
        echo -e "${GREEN}已检测到 sshd 启用 SSH CA 证书认证 (TrustedUserCAKeys=${ca_keys})。${PLAIN}"
        return 0
    fi

    # 2. 提取 sshd 实际生效的 AuthorizedKeysFile 模板列表（兼容单行空格分隔与多行输出，特判 none）
    local -a ak_templates=()
    local ak_explicit_none=0
    local tpl
    while IFS= read -r tpl; do
        [[ -n "$tpl" ]] || continue
        if [[ "${tpl,,}" == "none" ]]; then
            ak_explicit_none=1
            continue
        fi
        ak_templates+=("$tpl")
    done < <(awk 'tolower($1)=="authorizedkeysfile" {for (i=2; i<=NF; i++) print $i}' <<< "$sshd_dump")

    if [[ ${#ak_templates[@]} -eq 0 && $ak_explicit_none -eq 0 ]]; then
        ak_templates=(".ssh/authorized_keys" ".ssh/authorized_keys2")
    fi

    # 3. 收集可能用于 SSH 登录的用户（区分核心用户：root / SUDO_USER / logname / who am i）
    local -a candidate_users=("root")
    local -A critical_users=(["root"]=1)

    if [[ -n "${SUDO_USER:-}" ]]; then
        candidate_users+=("$SUDO_USER")
        critical_users["$SUDO_USER"]=1
    fi

    local login_user=""
    login_user="$(logname 2>/dev/null || true)"
    if [[ -n "$login_user" ]]; then
        candidate_users+=("$login_user")
        critical_users["$login_user"]=1
    fi

    local who_user=""
    who_user="$(who am i 2>/dev/null | awk '{print $1}' || true)"
    if [[ -n "$who_user" ]]; then
        candidate_users+=("$who_user")
        critical_users["$who_user"]=1
    fi

    if [[ -r /etc/passwd ]]; then
        local pw_user
        while IFS= read -r pw_user; do
            [[ -n "$pw_user" ]] && candidate_users+=("$pw_user")
        done < <(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false|sync)$/ {print $1}' /etc/passwd)
    fi

    # 4. 去重并按 OpenSSH 占位符规则（%h / %u / %%）展开所有候选公钥文件路径
    local -A seen_users=()
    local -A seen_paths=()
    local -a checked_paths=()
    local -a found_paths=()
    local -a found_users=()
    local critical_hit=0
    local u home_dir expanded_path

    if [[ ${#ak_templates[@]} -gt 0 ]]; then
        for u in "${candidate_users[@]}"; do
            [[ -n "$u" ]] || continue
            [[ -n "${seen_users[$u]:-}" ]] && continue
            seen_users["$u"]=1

            home_dir=""
            if command -v getent >/dev/null 2>&1; then
                home_dir="$(getent passwd "$u" 2>/dev/null | cut -d: -f6)"
            fi
            if [[ -z "$home_dir" && -r /etc/passwd ]]; then
                home_dir="$(awk -F: -v user="$u" '$1 == user {print $6; exit}' /etc/passwd)"
            fi
            [[ -n "$home_dir" ]] || continue

            for tpl in "${ak_templates[@]}"; do
                expanded_path="$tpl"
                # 先将 %% 替换为临时标记，避免与 %h/%u 展开冲突
                expanded_path="${expanded_path//%%/$'\001'}"
                expanded_path="${expanded_path//%h/$home_dir}"
                expanded_path="${expanded_path//%u/$u}"
                expanded_path="${expanded_path//$'\001'/%}"

                # 相对路径按 OpenSSH 规则相对于用户家目录解析
                if [[ "$expanded_path" != /* ]]; then
                    expanded_path="${home_dir%/}/${expanded_path}"
                fi

                [[ -n "${seen_paths[$expanded_path]:-}" ]] && continue
                seen_paths["$expanded_path"]=1
                checked_paths+=("$expanded_path")

                if [[ -f "$expanded_path" && -s "$expanded_path" ]] && grep -qE '^[[:space:]]*[^#[:space:]]' "$expanded_path"; then
                    found_paths+=("$expanded_path")
                    found_users+=("$u")
                    [[ -n "${critical_users[$u]:-}" ]] && critical_hit=1
                    echo -e "${GREEN}已检测到有效公钥文件：${expanded_path} (用户: ${u})${PLAIN}"
                fi
            done
        done
    fi

    if [[ ${#found_paths[@]} -gt 0 ]]; then
        if [[ $critical_hit -eq 0 ]]; then
            echo -e "${YELLOW}注意：以上命中的公钥均不属于 root 或当前登录用户（命中用户：${found_users[*]}）。${PLAIN}"
            echo -e "${YELLOW}关闭密码登录后，您将无法直接使用 root 密码登录，需使用上述用户密钥登录。${PLAIN}"
            local non_crit_confirm=""
            read_menu_choice "确认仍要继续关闭密码登录？输入 y/yes 继续，直接回车取消 [y/N]: " non_crit_confirm || non_crit_confirm=""
            case "${non_crit_confirm,,}" in
                y|yes) ;;
                *)
                    echo -e "${RED}已取消关闭密码登录。${PLAIN}"
                    return 1
                    ;;
            esac
        fi
        return 0
    fi

    if [[ ${#ak_templates[@]} -eq 0 && $ak_explicit_none -eq 1 ]]; then
        echo -e "${RED}警告：当前 sshd 配置了 AuthorizedKeysFile=none（已显式禁用文件公钥认证）。${PLAIN}"
    else
        echo -e "${RED}警告：已根据 sshd 配置 (AuthorizedKeysFile=${ak_templates[*]}) 检查以下路径，未发现有效的非空公钥：${PLAIN}"
        if [[ ${#checked_paths[@]} -eq 0 ]]; then
            echo -e "  ${YELLOW}（无可用家目录信息，未能展开任何待检查路径）${PLAIN}"
        else
            local cp_item
            for cp_item in "${checked_paths[@]}"; do
                echo -e "  ${YELLOW}- ${cp_item}${PLAIN}"
            done
        fi
    fi

    echo -e "${YELLOW}若您确认当前已通过其他方式（如特殊 PAM/硬件/外部认证）具备可用密钥登录，可强制进入【第一阶段双开测试】（失败可随时回退）。${PLAIN}"
    local force_confirm=""
    read_menu_choice "确认强制继续请输入 y/yes，直接回车取消 [y/N]: " force_confirm || force_confirm=""
    case "${force_confirm,,}" in
        y|yes)
            echo -e "${YELLOW}已由用户确认强制继续，进入第一阶段双开测试（请务必新开终端验证密钥登录）。${PLAIN}"
            return 0
            ;;
    esac

    echo -e "${RED}为防止 SSH 锁死，已取消关闭密码登录。请先配置好公钥后再试。${PLAIN}"
    return 1
}

# ==============================================================================
# 快捷指令自动注册和菜单更新
# ==============================================================================
menu_version() {
    # 只读固定格式的版本声明，不执行待检查文件。
    local line pattern='^SCRIPT_VERSION="([0-9]+\.[0-9]+\.[0-9]+)"$'
    line=$(grep -- '^SCRIPT_VERSION=' "$1") && [[ $line =~ $pattern ]] || return 1
    echo "${BASH_REMATCH[1]}"
}

fetch_menu_file() {
    local url="$1" output="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --proto '=https' --proto-redir '=https' -o "$output" "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget --max-redirect=0 -qO "$output" "$url"
    else
        echo '菜单更新需要 curl 或 wget。' >&2
        return 1
    fi
}

# 首次安装和更新共用发布步骤。返回 3 表示主动跳过，1 表示失败。
activate_shortcut() (
    local source="$1" mode="$2" dir="${SHORTCUT_PATH%/*}"
    local version installed="" answer="" stage reported pending=0
    exec 9<"$dir" && flock -nx 9 || { echo '无法锁定快捷命令目录，请稍后重试。' >&2; return 1; }
    if [[ "$mode" == install && -x "$SHORTCUT_PATH" ]]; then return 3; fi
    if [[ -L "$SHORTCUT_PATH" || ( -e "$SHORTCUT_PATH" && ! -f "$SHORTCUT_PATH" ) ]]; then
        echo "目标不是普通文件，已取消写入 $SHORTCUT_PATH。" >&2
        return 1
    fi
    if ! version=$(menu_version "$source") || [[ $(head -n 1 -- "$source") != '#!/usr/bin/env bash' ]] || ! bash -n "$source"; then
        echo '菜单脚本格式、版本或 Bash 语法无效。' >&2
        return 1
    fi
    if [[ -f "$SHORTCUT_PATH" ]]; then
        installed=$(menu_version "$SHORTCUT_PATH") || { echo '无法识别现有快捷命令，已保留原文件。' >&2; return 1; }
    fi
    if dpkg --compare-versions "$version" lt "$SCRIPT_VERSION" ||
        { [[ -n "$installed" ]] && dpkg --compare-versions "$version" lt "$installed"; }; then
        echo "已阻止降级到 v$version（运行版 $SCRIPT_VERSION，已安装 ${installed:-无}）。"
        return 3
    fi
    if [[ "$mode" == update ]]; then
        if [[ -x "$SHORTCUT_PATH" ]] && cmp -s -- "$source" "$SHORTCUT_PATH"; then
            echo "已安装的 v$version 与远端内容一致，无需更新。"
            return 3
        fi
        if [[ "$installed" == "$version" ]]; then
            echo "v$version 版本相同但文件内容不同，更新将覆盖本地修改。"
        else
            echo "已安装 ${installed:-无}，远端 v$version。"
        fi
        read_menu_choice "确认备份、更新并重启菜单？[y/N]: " answer || answer=""
        [[ "${answer,,}" == y ]] || { echo '已取消更新。'; return 3; }
    elif [[ -n "$installed" ]]; then
        echo "已保留现有文件 $SHORTCUT_PATH。需要修复时，请选菜单 9。"
        return 3
    fi

    stage=$(mktemp -d -- "$dir/.13.XXXXXXXX") || return 1
    finish_activation() {
        trap '' HUP INT TERM
        # mv 成功后暂存文件消失；失败或可捕获中断时才恢复。
        if (( pending )) && [[ ! -e "$stage/13" ]]; then
            if [[ -n "$installed" ]]; then
                if mv -fT -- "$SHORTCUT_PATH.bak" "$SHORTCUT_PATH"; then
                    echo "已恢复旧版 v$installed。" >&2
                else
                    echo "自动恢复失败，旧版仍在 $SHORTCUT_PATH.bak，请手工恢复。" >&2
                fi
            else
                rm -f -- "$SHORTCUT_PATH" || echo "清理失败，请检查 $SHORTCUT_PATH。" >&2
            fi
        fi
        rm -rf -- "$stage"
    }
    trap finish_activation EXIT
    trap 'exit 1' HUP INT TERM
    install -m 755 -- "$source" "$stage/13" || return 1
    if [[ -n "$installed" ]]; then
        cp -p -- "$SHORTCUT_PATH" "$stage/old" &&
            mv -fT -- "$stage/old" "$SHORTCUT_PATH.bak" || { echo '备份失败，已取消更新。' >&2; return 1; }
    fi
    pending=1
    mv -fT -- "$stage/13" "$SHORTCUT_PATH" || { echo '快捷命令替换失败。' >&2; return 1; }
    # 测试实际落盘路径；预览启动不会运行运维操作，也不会递归安装。
    if reported=$(timeout -k 1 5 "$SHORTCUT_PATH" --version) && [[ "$reported" == "debian12menu.sh v$version" ]] &&
        timeout -k 1 5 "$SHORTCUT_PATH" --preview <<< 0 >/dev/null; then
        pending=0
        echo "快捷命令 $SHORTCUT_PATH 已就绪（v$version）。"
        return 0
    fi

    echo "快捷命令启动自检失败。" >&2
    return 1
)

install_shortcut() {
    [[ "$PREVIEW_MODE" -eq 0 && ! -x "$SHORTCUT_PATH" ]] || return 0
    if [[ $EUID -ne 0 ]]; then
        echo "当前非 root 用户，跳过注册 $SHORTCUT_PATH。"
        return 0
    fi
    local self_path="${BASH_SOURCE[0]:-$0}"
    if [[ ! -f "$self_path" || "$self_path" == /dev/fd/* || "$self_path" == /proc/*/fd/* ]]; then
        echo '请从本地脚本或仓库启动器运行，以注册快捷命令。'
        return 0
    fi
    if activate_shortcut "$self_path" install; then return 0; else [[ $? -eq 3 ]]; fi
}

fetch_and_apply_update() (
    local work
    work=$(mktemp -d) || return 1
    trap 'rm -rf -- "$work"' EXIT
    fetch_menu_file "$UPDATE_URL.sha256" "$work/debian12menu.sh.sha256" &&
        fetch_menu_file "$UPDATE_URL" "$work/debian12menu.sh" || return 1
    # 只比较规范摘要行，不把远端清单中的路径交给 sha256sum 打开。
    if ! (cd -- "$work" && set -o pipefail && [[ -s debian12menu.sh ]] &&
        sha256sum debian12menu.sh | cmp -s -- debian12menu.sh.sha256 -); then
        echo '菜单 SHA-256 校验失败，已保留现有快捷命令。' >&2
        return 1
    fi
    activate_shortcut "$work/debian12menu.sh" update
)

update_self() {
    require_root || return 1
    echo '正在检查 GitHub 上的菜单版本。'
    if fetch_and_apply_update; then
        exec "$SHORTCUT_PATH"
    else
        [[ $? -eq 3 ]]
    fi
}

# ==============================================================================
# 1. 检测类 - 功能实现
# 说明：所有第三方测速/检测脚本均使用独立子 Shell 隔离执行
# ==============================================================================

# 1.1 IP质量、解锁（三级子菜单）
check_ip_quality_checkplace() {
    require_root || return 1
    echo -e "${CYAN}[1.1.1] 正在运行 IP质量体检脚本(IPv4、IPv6)...${PLAIN}"
    run_remote_script "1.1.1 IP质量体检脚本(IPv4、IPv6)" "https://Check.Place" -I
}

check_ip_quality_iplense() {
    require_root || return 1
    echo -e "${CYAN}[1.1.2] 正在运行 iplense 检测 (IPv4)...${PLAIN}"
    run_remote_script "1.1.2 iplense 检测 (IPv4)" "https://iplense.cc/cli" -l zh -4
}

check_ip_quality() {
    while true; do
        echo ""
        echo -e "${CYAN}========================================${PLAIN}"
        echo -e "${CYAN}          1.1 IP质量、解锁 菜单         ${PLAIN}"
        echo -e "${CYAN}========================================${PLAIN}"
        echo "  1. IP质量体检脚本(IPv4、IPv6)"
        echo "  2. iplense 检测 (IPv4)"
        echo "----------------------------------------"
        echo "  0. 返回检测类菜单"
        echo -e "${CYAN}========================================${PLAIN}"
        local ip_choice=""
        read_menu_choice "请输入选项 [0-2]: " ip_choice || return 0

        case "$ip_choice" in
            1)
                run_or_preview "1.1.1 IP质量体检脚本(IPv4、IPv6)" check_ip_quality_checkplace
                pause_and_continue
                ;;
            2)
                run_or_preview "1.1.2 iplense 检测 (IPv4)" check_ip_quality_iplense
                pause_and_continue
                ;;
            0)
                return 0
                ;;
            *)
                echo -e "${RED}无效输入，请输入 0-2 之间的数字。${PLAIN}"
                ;;
        esac
    done
}

# 1.2 融合怪测试
check_ecs() {
    require_root || return 1
    echo -e "${CYAN}[1.2] 正在运行融合怪测试 (ecs.sh)...${PLAIN}"
    run_remote_script "1.2 融合怪测试" "https://gitlab.com/spiritysdx/za/-/raw/main/ecs.sh"
}

# 1.3 NQ 测试
check_nq() {
    require_root || return 1
    echo -e "${CYAN}[1.3] 正在运行 NodeQuality (NQ) 测试...${PLAIN}"
    run_remote_script "1.3 NQ 测试" "https://run.NodeQuality.com"
}

# 1.4 TQ 测试
check_tq() {
    require_root || return 1
    echo -e "${CYAN}[1.4] 正在运行 TcpQuality (TQ) 测试...${PLAIN}"
    run_remote_script "1.4 TQ 测试" "https://raw.githubusercontent.com/ibsgss/TcpQuality/main/runTcpQuality.sh"
}

# 1.5 指定区域测速（默认北京）
check_beijing_speed() {
    require_root || return 1
    echo -e "${CYAN}[1.5] 正在运行指定区域测速（默认北京）...${PLAIN}"
    run_remote_script "1.5 指定区域测速（默认北京）" "https://sq.yolo2.cc/run" -i
}

# ==============================================================================
# 2. 配置类 - 功能实现
# ==============================================================================

# 2.1 修改系统名称
config_change_hostname() {
    require_root || return 1

    local old_hostname=""
    old_hostname="$(hostname 2>/dev/null || true)"
    [[ -z "$old_hostname" && -f /etc/hostname ]] && old_hostname="$(tr -d '[:space:]' < /etc/hostname 2>/dev/null || true)"
    [[ -z "$old_hostname" ]] && old_hostname="未知"
    echo -e "${CYAN}[2.1] 当前系统名称 (Hostname): ${GREEN}${old_hostname}${PLAIN}"

    local NEW_HOSTNAME=""
    while true; do
        read_menu_choice "请输入新的系统名称 (仅限字母、数字、连字符 - 与点号 .，直接回车取消): " NEW_HOSTNAME || {
            echo -e "${YELLOW}已取消修改${PLAIN}"
            return 0
        }
        if [[ -z "$NEW_HOSTNAME" ]]; then
            echo -e "${YELLOW}已取消修改${PLAIN}"
            return 0
        fi

        # 合法性校验：仅允许 a-zA-Z0-9、连字符 - 与点号 .，不能以 - 或 . 开头/结尾，无连续 ..，总长 <= 253 且每段 <= 63
        local valid=1
        if (( ${#NEW_HOSTNAME} > 253 )) || [[ "$NEW_HOSTNAME" == *..* ]]; then
            valid=0
        elif [[ ! "$NEW_HOSTNAME" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
            valid=0
        else
            local IFS='.'
            local labels=() label=""
            read -ra labels <<< "$NEW_HOSTNAME"
            for label in "${labels[@]}"; do
                if [[ -z "$label" ]] || (( ${#label} > 63 )) || [[ "$label" == -* || "$label" == *- ]]; then
                    valid=0
                    break
                fi
            done
        fi

        if (( valid )); then
            break
        fi
        echo -e "${RED}输入无效：仅允许大小写字母、数字、连字符 - 和点号 .（不能含空格，不能以 - 或 . 开头/结尾），请重新输入或直接回车取消。${PLAIN}"
    done

    # 修改系统主机名并持久化
    if command -v hostnamectl >/dev/null 2>&1; then
        if ! hostnamectl set-hostname "$NEW_HOSTNAME"; then
            echo -e "${RED}错误：hostnamectl set-hostname 执行失败，请检查 systemd / dbus 状态。${PLAIN}"
            return 1
        fi
    else
        echo "$NEW_HOSTNAME" > /etc/hostname || {
            echo -e "${RED}错误：写入 /etc/hostname 失败。${PLAIN}"
            return 1
        }
        hostname "$NEW_HOSTNAME" 2>/dev/null || true
    fi

    # 同步更新 /etc/hosts，防止 sudo 出现 unable to resolve host 警告
    local host_entry="$NEW_HOSTNAME"
    if [[ "$NEW_HOSTNAME" == *.* ]]; then
        host_entry="${NEW_HOSTNAME} ${NEW_HOSTNAME%%.*}"
    fi

    if [[ ! -f /etc/hosts ]]; then
        printf '127.0.0.1 localhost\n127.0.1.1 %s\n' "$host_entry" > /etc/hosts
    else
        local hosts_bak="/etc/hosts.bak.$(date +%Y%m%d%H%M%S)"
        cp -a /etc/hosts "$hosts_bak" 2>/dev/null || true

        local tmp_hosts=""
        tmp_hosts="$(mktemp /tmp/debian12menu_hosts.XXXXXX 2>/dev/null)" || {
            echo -e "${YELLOW}警告：创建临时文件失败，请手动检查 /etc/hosts 中的主机名映射。${PLAIN}"
            echo -e "${GREEN}系统名称已成功修改为: ${NEW_HOSTNAME}（新开 SSH 会话或重新登录后命令行前缀即可生效）${PLAIN}"
            return 0
        }
        trap "rm -f $(printf '%q' "$tmp_hosts")" INT TERM HUP EXIT

        # 替换首条 127.0.1.1 映射并自动去重其余重复 127.0.1.1 行；无则追加（T01/T04）
        if ! HOST_ENTRY="$host_entry" awk '
            BEGIN { updated = 0 }
            /^[[:space:]]*127\.0\.1\.1[[:space:]]+/ {
                if (!updated) {
                    print "127.0.1.1 " ENVIRON["HOST_ENTRY"]
                    updated = 1
                }
                next
            }
            { print }
            END {
                if (!updated) {
                    print "127.0.1.1 " ENVIRON["HOST_ENTRY"]
                }
            }
        ' /etc/hosts > "$tmp_hosts" || [[ ! -s "$tmp_hosts" ]]; then
            echo -e "${RED}错误：生成新的 /etc/hosts 失败，已放弃写入以保护原文件。${PLAIN}"
            rm -f "$tmp_hosts"
            trap - INT TERM HUP EXIT
            return 1
        fi

        cat "$tmp_hosts" > /etc/hosts
        rm -f "$tmp_hosts"
        trap - INT TERM HUP EXIT
    fi

    echo -e "${GREEN}系统名称已成功修改为: ${NEW_HOSTNAME}（新开 SSH 会话或重新登录后命令行前缀即可生效）${PLAIN}"
}

# 2.2 安装常用依赖
config_install_deps() {
    require_root || return 1

    local pkgs=(curl wget bash sudo ca-certificates iperf3 tcpdump traceroute mtr-tiny nano tar cron)
    local missing_pkgs=()
    local pkg

    echo -e "${CYAN}[2.2] 正在检查常用依赖安装状态...${PLAIN}"
    for pkg in "${pkgs[@]}"; do
        local pkg_ok=0
        if is_pkg_installed "$pkg"; then
            pkg_ok=1
            # 对核心命令追加二进制级双保险校验
            case "$pkg" in
                curl|wget|bash)
                    command -v "$pkg" >/dev/null 2>&1 || pkg_ok=0
                    ;;
            esac
        fi

        if [[ $pkg_ok -eq 1 ]]; then
            echo -e "  ${GREEN}[跳过]${PLAIN} ${pkg} 已安装，跳过"
        else
            echo -e "  ${YELLOW}[缺失]${PLAIN} ${pkg} 未安装，加入待安装列表"
            missing_pkgs+=("$pkg")
        fi
    done

    if [[ ${#missing_pkgs[@]} -eq 0 ]]; then
        echo ""
        echo -e "${GREEN}所有常用依赖均已安装，跳过安装。${PLAIN}"
        return 0
    fi

    echo ""
    echo -e "${CYAN}待安装缺失依赖 (${#missing_pkgs[@]} 项)：${missing_pkgs[*]}${PLAIN}"
    echo -e "${CYAN}正在更新软件源并安装缺失依赖...${PLAIN}"
    if ! apt-get update; then
        echo -e "${RED}apt-get update 执行失败，请检查网络或软件源配置。${PLAIN}"
        return 1
    fi

    if ! DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing_pkgs[@]}"; then
        echo -e "${RED}依赖安装过程中出现错误。${PLAIN}"
        return 1
    fi

    echo ""
    echo -e "${CYAN}正在复检本次安装的依赖：${PLAIN}"
    for pkg in "${missing_pkgs[@]}"; do
        if is_pkg_installed "$pkg"; then
            case "$pkg" in
                curl|wget|bash)
                    if command -v "$pkg" >/dev/null 2>&1; then
                        echo -e "  ${GREEN}[OK]${PLAIN} ${pkg} 已安装 -> $(command -v "$pkg")"
                    else
                        echo -e "  ${RED}[异常]${PLAIN} ${pkg} 包记录存在但未找到可执行文件"
                    fi
                    ;;
                *)
                    echo -e "  ${GREEN}[OK]${PLAIN} ${pkg} 已安装"
                    ;;
            esac
        else
            echo -e "  ${RED}[失败]${PLAIN} ${pkg} 未检测到有效安装状态"
        fi
    done
}

# 2.3 修改 SSH 端口（两阶段双保险防锁死）
config_change_ssh_port() {
    require_root || return 1

    if ! command -v sshd >/dev/null 2>&1; then
        echo -e "${RED}错误：未找到 sshd 命令，请确认已安装 openssh-server。${PLAIN}"
        return 1
    fi

    local old_ports=()
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] && old_ports+=("$line")
    done < <(sshd -T 2>/dev/null | grep -i '^port ' | awk '{print $2}')

    if [[ ${#old_ports[@]} -eq 0 ]]; then
        echo -e "${RED}无法读取当前生效的 SSH 端口，请检查 sshd 配置状态。${PLAIN}"
        return 1
    fi

    echo -e "${CYAN}[2.3] 当前实际生效的 SSH 端口：${GREEN}${old_ports[*]}${PLAIN}"
    local new_port=""
    read_menu_choice "请输入新的 SSH 端口号 [1-65535]（直接回车取消）: " new_port || return 0
    if [[ -z "$new_port" ]]; then
        echo -e "${YELLOW}已取消修改 SSH 端口。${PLAIN}"
        return 0
    fi

    if [[ ! "$new_port" =~ ^[1-9][0-9]*$ ]] || (( new_port < 1 || new_port > 65535 )); then
        echo -e "${RED}输入无效：端口号必须为 1~65535 之间的纯数字。${PLAIN}"
        return 1
    fi

    local p
    for p in "${old_ports[@]}"; do
        if [[ "$new_port" == "$p" ]]; then
            echo -e "${RED}输入无效：新端口 ${new_port} 与当前生效端口相同。${PLAIN}"
            return 1
        fi
    done

    # 预检目标 TCP 端口是否已被其他进程占用
    if command -v ss >/dev/null 2>&1; then
        if ss -lnt 2>/dev/null | awk 'NR>1 {print $4}' | grep -qE "[:.]${new_port}\$"; then
            echo -e "${RED}错误：TCP 端口 ${new_port} 已被本机其他服务占用，已终止操作（未修改任何配置）。${PLAIN}"
            return 1
        fi
    fi

    # 备份原配置并注册中断信号自动回滚
    local backup_dir
    backup_dir="$(backup_ssh_configs)" || {
        echo -e "${RED}备份 SSH 配置文件失败，已终止操作。${PLAIN}"
        return 1
    }
    _SSH_ABORT=0
    _SSH_ACTIVE_BACKUP_DIR="$backup_dir"
    trap 'ssh_trap_rollback' INT TERM HUP

    # ---------- 第一阶段：双端口并行测试 ----------
    echo -e "${CYAN}第一阶段：正在开启新旧双端口并行监听 (${old_ports[*]} + ${new_port})...${PLAIN}"
    if ! set_ssh_ports "${old_ports[@]}" "$new_port"; then
        [[ "$_SSH_ABORT" -eq 1 ]] && return 130
        echo -e "${RED}写入 SSH 配置失败，正在自动回滚...${PLAIN}"
        restore_ssh_configs "$backup_dir"
        trap - INT TERM HUP
        rm -rf "$backup_dir"
        _SSH_ACTIVE_BACKUP_DIR=""
        return 1
    fi
    [[ "$_SSH_ABORT" -eq 1 ]] && return 130

    if ! sshd -t 2>&1; then
        [[ "$_SSH_ABORT" -eq 1 ]] && return 130
        echo -e "${RED}sshd -t 语法校验失败，正在自动回滚至原配置...${PLAIN}"
        restore_ssh_configs "$backup_dir"
        trap - INT TERM HUP
        rm -rf "$backup_dir"
        _SSH_ACTIVE_BACKUP_DIR=""
        return 1
    fi
    [[ "$_SSH_ABORT" -eq 1 ]] && return 130

    if ! reload_or_restart_ssh_service; then
        [[ "$_SSH_ABORT" -eq 1 ]] && return 130
        echo -e "${RED}重载/重启 SSH 服务失败，正在自动回滚至原配置...${PLAIN}"
        restore_ssh_configs "$backup_dir"
        reload_or_restart_ssh_service
        trap - INT TERM HUP
        rm -rf "$backup_dir"
        _SSH_ACTIVE_BACKUP_DIR=""
        return 1
    fi
    [[ "$_SSH_ABORT" -eq 1 ]] && return 130

    echo ""
    echo -e "${YELLOW}================================================================${PLAIN}"
    echo -e "${YELLOW}【重要提示】新端口 (${new_port}) 已临时开启，当前旧端口 (${old_ports[*]}) 仍保持连接。${PLAIN}"
    echo -e "${YELLOW}请不要关闭当前窗口，立即新开一个终端使用新端口测试 SSH 登录！${PLAIN}"
    echo -e "${YELLOW}（若配置了云厂商安全组或本机防火墙，请确保已放行端口 ${new_port}）${PLAIN}"
    echo -e "${YELLOW}================================================================${PLAIN}"
    echo ""

    # ---------- 第二阶段：人工确认与清理/回滚 ----------
    local confirm=""
    read_menu_choice "新端口测试登录是否成功？[y/N]: " confirm || confirm="N"
    [[ "$_SSH_ABORT" -eq 1 ]] && return 130

    case "$confirm" in
        y|Y)
            echo -e "${CYAN}第二阶段：正在清理旧端口，仅保留新端口 ${new_port}...${PLAIN}"
            if ! set_ssh_ports "$new_port" || ! sshd -t 2>&1 || ! reload_or_restart_ssh_service; then
                [[ "$_SSH_ABORT" -eq 1 ]] && return 130
                echo -e "${RED}收口阶段校验或重载失败，正在完整回滚至原配置...${PLAIN}"
                restore_ssh_configs "$backup_dir"
                reload_or_restart_ssh_service
                trap - INT TERM HUP
                rm -rf "$backup_dir"
                _SSH_ACTIVE_BACKUP_DIR=""
                return 1
            fi
            [[ "$_SSH_ABORT" -eq 1 ]] && return 130
            trap - INT TERM HUP
            rm -rf "$backup_dir"
            _SSH_ACTIVE_BACKUP_DIR=""
            echo -e "${GREEN}SSH 端口修改完成！当前最终生效端口：${PLAIN}"
            sshd -T 2>/dev/null | grep -i '^port '
            ;;
        *)
            echo -e "${YELLOW}正在从备份完整还原 SSH 配置文件...${PLAIN}"
            restore_ssh_configs "$backup_dir"
            reload_or_restart_ssh_service
            trap - INT TERM HUP
            rm -rf "$backup_dir"
            _SSH_ACTIVE_BACKUP_DIR=""
            echo -e "${GREEN}已取消操作并回退至原端口。${PLAIN}"
            sshd -T 2>/dev/null | grep -i '^port '
            ;;
    esac
}

# 2.4 修改 SSH 登陆方式（密码/密钥）（两阶段双保险防锁死）
config_toggle_ssh_auth() {
    require_root || return 1

    if ! command -v sshd >/dev/null 2>&1; then
        echo -e "${RED}错误：未找到 sshd 命令，请确认已安装 openssh-server。${PLAIN}"
        return 1
    fi

    echo -e "${CYAN}[2.4] 当前实际生效的 SSH 登录认证状态：${PLAIN}"
    sshd -T 2>/dev/null | grep -iE '^(permitrootlogin|passwordauthentication|pubkeyauthentication|kbdinteractiveauthentication) '
    echo ""
    echo "请选择目标登录模式："
    echo "  1. 切换为仅密钥登录（安全模式：先双开测试，确认后再关密码）"
    echo "  2. 仅开启密码登录（关闭密钥）"
    echo "  3. 同时开启密码 + 密钥登录"
    echo "  0. 返回上一级"
    local auth_choice=""
    read_menu_choice "请输入选项 [0-3]: " auth_choice || return 0

    local cur_root_login
    cur_root_login="$(sshd -T 2>/dev/null | awk 'tolower($1)=="permitrootlogin" {print tolower($2); exit}')"

    local target_pass=""
    local target_pubkey=""
    local target_root_login=""
    local need_two_stage=0

    case "$auth_choice" in
        1)
            target_pass="no"
            target_pubkey="yes"
            need_two_stage=1
            # 仅当当前为 yes 时收紧为 prohibit-password；若原为 no 则保持 no，绝不放松权限
            if [[ "$cur_root_login" == "yes" ]]; then
                target_root_login="prohibit-password"
                echo -e "${CYAN}提示：当前 PermitRootLogin 为 yes，确认收口时将同步收紧为 prohibit-password（仅允许 root 密钥登录）。${PLAIN}"
            fi
            ;;
        2)
            target_pass="yes"
            target_pubkey="no"
            need_two_stage=1
            ;;
        3)
            target_pass="yes"
            target_pubkey="yes"
            need_two_stage=0
            ;;
        0)
            return 0
            ;;
        *)
            echo -e "${RED}无效输入，操作已取消。${PLAIN}"
            return 1
            ;;
    esac

    # 若选择关闭密码登录，根据 sshd 实际生效配置追踪并校验可用公钥
    if [[ "$auth_choice" == "1" ]]; then
        detect_ssh_authorized_keys || return 1
    fi

    # 若开启密码登录（选项 2 或 3），检查当前 PermitRootLogin 是否会拦截 root 密码登录
    if [[ "$auth_choice" == "2" || "$auth_choice" == "3" ]]; then
        if [[ "$cur_root_login" != "yes" ]]; then
            echo -e "${YELLOW}提示：当前 PermitRootLogin 生效值为 '${cur_root_login:-prohibit-password}'，将阻止 root 用户使用密码登录。${PLAIN}"
            local root_pw_confirm=""
            read_menu_choice "是否一并将 PermitRootLogin 设为 yes 以允许 root 密码登录？[y/N]: " root_pw_confirm || root_pw_confirm="N"
            case "$root_pw_confirm" in
                y|Y)
                    target_root_login="yes"
                    ;;
            esac
        fi
    fi

    # 完整备份主配置及 .d/*.conf，并注册中断回滚
    local backup_dir
    backup_dir="$(backup_ssh_configs)" || {
        echo -e "${RED}备份 SSH 配置文件失败，已终止操作。${PLAIN}"
        return 1
    }
    _SSH_ABORT=0
    _SSH_ACTIVE_BACKUP_DIR="$backup_dir"
    trap 'ssh_trap_rollback' INT TERM HUP

    # 若选择 3（同时开启密码 + 密钥登录），无需关闭旧方式，直接生效
    if [[ $need_two_stage -eq 0 ]]; then
        echo -e "${CYAN}正在同时开启密码登录与密钥登录...${PLAIN}"
        local apply_ok=1
        set_ssh_auth_options "yes" "yes" || apply_ok=0
        if [[ $apply_ok -eq 1 && -n "$target_root_login" ]]; then
            set_ssh_root_login "$target_root_login" || apply_ok=0
        fi
        if [[ $apply_ok -eq 0 ]] || ! sshd -t 2>&1 || ! reload_or_restart_ssh_service; then
            [[ "$_SSH_ABORT" -eq 1 ]] && return 130
            echo -e "${RED}配置校验或重载失败，正在自动回滚...${PLAIN}"
            restore_ssh_configs "$backup_dir"
            reload_or_restart_ssh_service
            trap - INT TERM HUP
            rm -rf "$backup_dir"
            _SSH_ACTIVE_BACKUP_DIR=""
            return 1
        fi
        [[ "$_SSH_ABORT" -eq 1 ]] && return 130
        trap - INT TERM HUP
        rm -rf "$backup_dir"
        _SSH_ACTIVE_BACKUP_DIR=""
        echo -e "${GREEN}设置成功！当前最终生效状态：${PLAIN}"
        sshd -T 2>/dev/null | grep -iE '^(permitrootlogin|passwordauthentication|pubkeyauthentication) '
        return 0
    fi

    # ---------- 第一阶段：过渡双开 ----------
    echo -e "${CYAN}第一阶段：正在临时同时开启密码登录与密钥登录...${PLAIN}"
    local stage1_ok=1
    set_ssh_auth_options "yes" "yes" || stage1_ok=0
    if [[ $stage1_ok -eq 1 && "$target_root_login" == "yes" ]]; then
        set_ssh_root_login "yes" || stage1_ok=0
    fi
    if [[ $stage1_ok -eq 0 ]] || ! sshd -t 2>&1 || ! reload_or_restart_ssh_service; then
        [[ "$_SSH_ABORT" -eq 1 ]] && return 130
        echo -e "${RED}第一阶段配置校验或重载失败，正在自动回滚...${PLAIN}"
        restore_ssh_configs "$backup_dir"
        reload_or_restart_ssh_service
        trap - INT TERM HUP
        rm -rf "$backup_dir"
        _SSH_ACTIVE_BACKUP_DIR=""
        return 1
    fi
    [[ "$_SSH_ABORT" -eq 1 ]] && return 130

    echo ""
    echo -e "${YELLOW}================================================================${PLAIN}"
    echo -e "${YELLOW}【重要提示】目标登录方式已临时开启，原登录方式仍保留。${PLAIN}"
    echo -e "${YELLOW}请不要关闭当前窗口，新开终端测试新方式登录是否成功！${PLAIN}"
    echo -e "${YELLOW}================================================================${PLAIN}"
    echo ""

    # ---------- 第二阶段：人工确认与收口/回滚 ----------
    local confirm=""
    read_menu_choice "新登录方式测试是否成功？[y/N]: " confirm || confirm="N"
    [[ "$_SSH_ABORT" -eq 1 ]] && return 130

    case "$confirm" in
        y|Y)
            echo -e "${CYAN}第二阶段：正在收口配置 (PasswordAuthentication=${target_pass}, PubkeyAuthentication=${target_pubkey}${target_root_login:+, PermitRootLogin=${target_root_login}})...${PLAIN}"
            local stage2_ok=1
            set_ssh_auth_options "$target_pass" "$target_pubkey" || stage2_ok=0
            if [[ $stage2_ok -eq 1 && -n "$target_root_login" ]]; then
                set_ssh_root_login "$target_root_login" || stage2_ok=0
            fi
            if [[ $stage2_ok -eq 0 ]] || ! sshd -t 2>&1 || ! reload_or_restart_ssh_service; then
                [[ "$_SSH_ABORT" -eq 1 ]] && return 130
                echo -e "${RED}收口阶段校验或重载失败，正在完整回滚至原配置...${PLAIN}"
                restore_ssh_configs "$backup_dir"
                reload_or_restart_ssh_service
                trap - INT TERM HUP
                rm -rf "$backup_dir"
                _SSH_ACTIVE_BACKUP_DIR=""
                return 1
            fi
            [[ "$_SSH_ABORT" -eq 1 ]] && return 130
            trap - INT TERM HUP
            rm -rf "$backup_dir"
            _SSH_ACTIVE_BACKUP_DIR=""
            echo -e "${GREEN}SSH 登录认证方式修改完成！当前最终生效状态：${PLAIN}"
            sshd -T 2>/dev/null | grep -iE '^(permitrootlogin|passwordauthentication|pubkeyauthentication) '
            ;;
        *)
            echo -e "${YELLOW}正在从备份完整还原所有 SSH 配置文件...${PLAIN}"
            restore_ssh_configs "$backup_dir"
            reload_or_restart_ssh_service
            trap - INT TERM HUP
            rm -rf "$backup_dir"
            _SSH_ACTIVE_BACKUP_DIR=""
            echo -e "${GREEN}已取消操作并完全回退。${PLAIN}"
            sshd -T 2>/dev/null | grep -iE '^(permitrootlogin|passwordauthentication|pubkeyauthentication) '
            ;;
    esac
}

# 2.5 设定定时重启
config_scheduled_reboot() {
    require_root || return 1

    if [[ ! -f /etc/crontab ]]; then
        echo -e "${RED}未检测到 /etc/crontab，请确认系统已安装 cron 服务（apt-get install -y cron）。${PLAIN}"
        return 1
    fi

    echo -e "${CYAN}[2.5] 定时重启管理（默认以北京时间为准）：${PLAIN}"
    echo "  1. 设置定时重启（每日 / 每周 / 每月）"
    echo "  2. 查看当前定时重启任务"
    echo "  3. 清除定时重启任务"
    echo "  0. 返回上一级"
    local cron_choice=""
    read_menu_choice "请输入选项 [0-3]: " cron_choice || return 0

    case "$cron_choice" in
        1)
            echo ""
            echo -e "${CYAN}请选择定时重启周期：${PLAIN}"
            echo "  1. 每日定时重启"
            echo "  2. 每周定时重启"
            echo "  3. 每月定时重启"
            echo "  0. 取消返回"
            local freq_choice=""
            read_menu_choice "请输入周期选项 [0-3]: " freq_choice || return 0

            local cron_dom="*"
            local cron_dow="*"
            local desc_prefix=""

            case "$freq_choice" in
                1)
                    desc_prefix="每日"
                    ;;
                2)
                    echo "请选择每周几重启：1=周一, 2=周二, 3=周三, 4=周四, 5=周五, 6=周六, 7(或0)=周日"
                    local dow_input=""
                    read_menu_choice "请输入星期 [0-7]: " dow_input || return 0
                    if [[ ! "$dow_input" =~ ^[0-7]$ ]]; then
                        echo -e "${RED}输入无效：请输入 0-7 之间的数字（0 或 7 均表示周日）。${PLAIN}"
                        return 1
                    fi
                    local dow_norm="$dow_input"
                    [[ "$dow_norm" == "7" ]] && dow_norm="0"
                    cron_dow="$dow_norm"
                    local -a dow_names=("周日" "周一" "周二" "周三" "周四" "周五" "周六")
                    desc_prefix="每${dow_names[$dow_norm]}"
                    ;;
                3)
                    local dom_input=""
                    read_menu_choice "请输入每月几号重启 [1-31]: " dom_input || return 0
                    if [[ ! "$dom_input" =~ ^[1-9][0-9]*$ ]] || (( dom_input < 1 || dom_input > 31 )); then
                        echo -e "${RED}输入无效：日期必须为 1~31 之间的纯数字。${PLAIN}"
                        return 1
                    fi
                    if (( dom_input >= 29 )); then
                        echo -e "${YELLOW}提示：您选择了每月 ${dom_input} 号，在没有该日期的月份（如 2 月或小月）将自动跳过。${PLAIN}"
                    fi
                    cron_dom="$dom_input"
                    desc_prefix="每月 ${dom_input} 号"
                    ;;
                0)
                    echo -e "${YELLOW}已取消设置定时重启。${PLAIN}"
                    return 0
                    ;;
                *)
                    echo -e "${RED}无效输入，操作已取消。${PLAIN}"
                    return 1
                    ;;
            esac

            local reboot_time=""
            read_menu_choice "请输入北京时间重启时刻（HH:MM，例如 04:30）: " reboot_time || return 0
            if [[ ! "$reboot_time" =~ ^([01]?[0-9]|2[0-3]):([0-5][0-9])$ ]]; then
                echo -e "${RED}时间格式无效，请输入正确的 24 小时制 HH:MM 格式（00:00 ~ 23:59）。${PLAIN}"
                return 1
            fi

            local hour minute tmp_cron reboot_bin cron_line
            hour=$((10#${BASH_REMATCH[1]}))
            minute=$((10#${BASH_REMATCH[2]}))

            # 所有参数校验通过后，写入 crontab 前再检查系统时区（避免中途取消或输入错误产生时区副作用）
            # 说明：此处联动调用 2.6 config_set_timezone 同步系统时区
            local cur_tz="" tz_label="北京时间"
            cur_tz="$(get_current_timezone || true)"
            if [[ "$cur_tz" != "Asia/Shanghai" ]]; then
                echo ""
                echo -e "${YELLOW}提示：检测到当前系统时区为 '${cur_tz:-未知}'（非北京时间）。${PLAIN}"
                echo -e "${YELLOW}定时重启默认以北京时间为准；切换系统时区为 Asia/Shanghai 并重启 cron 可能会影响系统日志与其他定时任务的时间基准。${PLAIN}"
                local tz_confirm=""
                read_menu_choice "是否立即将系统时区切换为北京时间 (Asia/Shanghai)？默认回车切换，输入 n 保留当前时区 [Y/n]: " tz_confirm || tz_confirm="n"
                case "${tz_confirm,,}" in
                    ""|y|yes)
                        if ! config_set_timezone; then
                            echo -e "${RED}系统时区切换为北京时间失败，已中止设置定时重启。${PLAIN}"
                            return 1
                        fi
                        ;;
                    *)
                        tz_label="当前系统时区(${cur_tz:-未知})"
                        echo -e "${YELLOW}已保留当前系统时区，定时重启将按 ${tz_label} 执行。${PLAIN}"
                        ;;
                esac
            fi

            reboot_bin="$(command -v reboot 2>/dev/null || echo /usr/sbin/reboot)"
            cron_line="$(printf "%d %d %s * %s root %s %s" "$minute" "$hour" "$cron_dom" "$cron_dow" "$reboot_bin" "$REBOOT_CRON_TAG")"

            tmp_cron="$(mktemp)" || return 1
            grep -vF "$REBOOT_CRON_TAG" /etc/crontab > "$tmp_cron" || true
            printf "%s\n" "$cron_line" >> "$tmp_cron"
            cat "$tmp_cron" > /etc/crontab
            rm -f "$tmp_cron"

            if command -v systemctl >/dev/null 2>&1; then
                systemctl enable --now cron >/dev/null 2>&1 \
                    || echo -e "${YELLOW}警告：cron 服务启用或启动失败，定时重启可能不生效，请手动执行 systemctl status cron 检查。${PLAIN}"
            fi

            printf "${GREEN}已设置 %s %02d:%02d（%s）自动重启（旧标记任务已自动清理）。${PLAIN}\n" "$desc_prefix" "$hour" "$minute" "$tz_label"
            echo -e "${CYAN}写入规则：${cron_line}${PLAIN}"
            ;;
        2)
            local existing
            existing="$(grep -F "$REBOOT_CRON_TAG" /etc/crontab 2>/dev/null || true)"
            if [[ -n "$existing" ]]; then
                echo -e "${GREEN}当前定时重启任务（当前系统时间：$(date '+%Y-%m-%d %H:%M:%S %Z %z')）：${PLAIN}"
                echo "  $existing"
            else
                echo -e "${YELLOW}当前未设置定时重启任务。${PLAIN}"
            fi
            ;;
        3)
            if grep -qF "$REBOOT_CRON_TAG" /etc/crontab 2>/dev/null; then
                local tmp_cron
                tmp_cron="$(mktemp)" || return 1
                grep -vF "$REBOOT_CRON_TAG" /etc/crontab > "$tmp_cron" || true
                cat "$tmp_cron" > /etc/crontab
                rm -f "$tmp_cron"
                echo -e "${GREEN}已清除定时重启任务。${PLAIN}"
            else
                echo -e "${YELLOW}当前未发现由本脚本设置的定时重启任务，无需清除。${PLAIN}"
            fi
            ;;
        0)
            return 0
            ;;
        *)
            echo -e "${RED}无效输入，操作已取消。${PLAIN}"
            return 1
            ;;
    esac
}

# 2.6 修改系统时区（CST, +8）
# 注：2.5 config_scheduled_reboot 也会在需要校准北京时间时联动调用本函数
config_set_timezone() {
    require_root || return 1

    local target_tz="Asia/Shanghai"
    local zone_file="/usr/share/zoneinfo/${target_tz}"
    local cur_tz=""
    cur_tz="$(get_current_timezone || true)"

    # 若 /etc/localtime 为普通拷贝文件无法解析，再回退 timedatectl 仅用于展示
    local display_tz="$cur_tz"
    if [[ -z "$display_tz" ]] && command -v timedatectl >/dev/null 2>&1; then
        display_tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
    fi

    echo -e "${CYAN}[2.6] 当前系统时区：${GREEN}${display_tz:-未知}${PLAIN}"
    echo -e "${CYAN}当前系统时间：$(date '+%Y-%m-%d %H:%M:%S %Z (%z)')${PLAIN}"

    # 仅当 /etc/localtime 真实指向 Asia/Shanghai 且 /etc/timezone 无冲突时才直接跳过
    local etc_tz=""
    [[ -f /etc/timezone ]] && etc_tz="$(tr -d '[:space:]' < /etc/timezone 2>/dev/null || true)"
    if [[ "$cur_tz" == "$target_tz" && ( -z "$etc_tz" || "$etc_tz" == "$target_tz" ) ]]; then
        echo -e "${GREEN}当前系统时区已是北京时间 (${target_tz})，无需修改。${PLAIN}"
        return 0
    fi

    # 极简镜像若缺少时区文件，自动安装或重装 tzdata（兼容“包已装但文件被删”场景）并复验
    if [[ ! -f "$zone_file" ]]; then
        echo -e "${YELLOW}未检测到 ${zone_file}，正在安装/修复 tzdata...${PLAIN}"
        if ! apt-get update || ! DEBIAN_FRONTEND=noninteractive apt-get install --reinstall -y tzdata; then
            echo -e "${RED}tzdata 安装或修复失败，无法修改时区。${PLAIN}"
            return 1
        fi
    fi
    if [[ ! -f "$zone_file" ]]; then
        echo -e "${RED}错误：时区文件 ${zone_file} 仍然缺失，已中止修改。${PLAIN}"
        return 1
    fi

    echo -e "${CYAN}正在将系统时区修改为北京时间 (${target_tz})...${PLAIN}"
    if ! (command -v timedatectl >/dev/null 2>&1 && timedatectl set-timezone "$target_tz" 2>/dev/null); then
        # 无 systemd 容器环境显式分步兜底，避免 && 链半应用误报
        if ! ln -snf "$zone_file" /etc/localtime; then
            echo -e "${RED}创建 /etc/localtime 软链失败，请检查系统权限或文件系统状态。${PLAIN}"
            return 1
        fi
        if ! echo "$target_tz" > /etc/timezone 2>/dev/null; then
            echo -e "${YELLOW}警告：写入 /etc/timezone 失败，但 /etc/localtime 已更新。${PLAIN}"
        fi
    fi

    # 设置完成后复验 /etc/localtime 实际指向，防止悬空软链或静默未生效
    if [[ "$(readlink -f /etc/localtime 2>/dev/null || true)" != "$zone_file" ]]; then
        echo -e "${RED}时区复验失败：/etc/localtime 未正确指向 ${zone_file}。${PLAIN}"
        return 1
    fi

    # 若 cron 正在运行，重启以刷新其缓存的时区（确保 2.5 定时重启按北京时间触发）
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet cron 2>/dev/null; then
        if systemctl restart cron 2>/dev/null; then
            echo -e "${GREEN}已联动重启 cron 服务，定时任务将立即按北京时间生效。${PLAIN}"
        else
            echo -e "${YELLOW}警告：联动重启 cron 服务失败，请稍后手动执行 systemctl restart cron。${PLAIN}"
        fi
    fi

    echo ""
    echo -e "${GREEN}系统时区已成功修改为北京时间 (${target_tz})！${PLAIN}"
    echo -e "${GREEN}当前最新时间：$(date '+%Y-%m-%d %H:%M:%S %Z (%z)')${PLAIN}"
    if command -v timedatectl >/dev/null 2>&1; then
        LC_ALL=C timedatectl status 2>/dev/null | grep -iE 'Local time|Time zone' || true
    fi
}

# ==============================================================================
# 3. 系统类 - 功能实现
# ==============================================================================

# 3.3 查看系统状态
system_show_status() {
    local timezone
    timezone="$(get_current_timezone)" || timezone="$(date '+%Z %z')"

    printf '\n系统状态\n'
    printf '系统 Debian %s\n' "$DEBIAN_VERSION"
    printf '主机名 %s\n内核 %s\n时区 %s\n' "$(hostname)" "$(uname -r)" "$timezone"
    awk '
        /^MemTotal:/ { total = $2 }
        /^MemAvailable:/ { available = $2 }
        END { printf "内存可用 %.0f MiB / %.0f MiB\n", available / 1024, total / 1024 }
    ' /proc/meminfo
    printf '\n根文件系统\n'
    df -hP /

    if [[ -d /run/systemd/system ]]; then
        printf '\n服务状态\n'
        local unit state
        for unit in ssh.service ssh.socket cron.service nftables.service wg-quick@wg0.service; do
            state="$(systemctl is-active "$unit")" || true
            printf '%s %s\n' "$unit" "$state"
        done
    fi
}

# 3.1 Debian 漏洞修补与系统升级
system_patch_and_upgrade() {
    require_root || return 1

    echo -e "${CYAN}[3.1] 正在执行 Debian 系统与漏洞补丁升级...${PLAIN}"
    if ! apt-get update; then
        echo -e "${RED}apt-get update 执行失败，请检查网络或软件源配置。${PLAIN}"
        return 1
    fi

    if ! DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"; then
        echo -e "${RED}apt-get full-upgrade 执行失败。${PLAIN}"
        return 1
    fi

    if ! DEBIAN_FRONTEND=noninteractive apt-get autoremove -y; then
        echo -e "${YELLOW}apt-get autoremove 执行时出现警告，请留意上方输出。${PLAIN}"
    fi

    echo ""
    echo -e "${YELLOW}================================================================${PLAIN}"
    echo -e "${YELLOW}【提示】系统与内核补丁更新完成，建议立即重启以使新内核生效。${PLAIN}"
    echo -e "${YELLOW}================================================================${PLAIN}"
    local reboot_confirm=""
    read_menu_choice "是否立即重启服务器？[y/N]: " reboot_confirm || reboot_confirm="N"
    case "$reboot_confirm" in
        y|Y)
            echo -e "${GREEN}正在重启服务器...${PLAIN}"
            reboot
            ;;
        *)
            echo -e "${CYAN}已暂缓重启，返回菜单。请稍后择机手动重启。${PLAIN}"
            ;;
    esac
}

# 3.2 安装并配置 nftables 端口转发（兼容单/多公网 IP 的 UDP 端口跳跃）
system_nftables_forward() {
    require_root || return 1

    if ! command -v nft >/dev/null 2>&1; then
        echo -e "${CYAN}[3.2] 正在安装 nftables...${PLAIN}"
        if ! apt-get update || ! DEBIAN_FRONTEND=noninteractive apt-get install -y nftables; then
            echo -e "${RED}nftables 安装失败，请检查网络或软件源配置。${PLAIN}"
            return 1
        fi
    fi

    echo ""
    # 1. 输入入站跳跃端口范围
    local port_range=""
    read_menu_choice "请输入入站跳跃端口范围（格式如 60000-65000，直接回车取消）: " port_range || return 0
    if [[ -z "$port_range" ]]; then
        echo -e "${YELLOW}已取消配置。${PLAIN}"
        return 0
    fi

    if [[ ! "$port_range" =~ ^([1-9][0-9]*)-([1-9][0-9]*)$ ]]; then
        echo -e "${RED}格式无效：端口范围必须为 起始端口-结束端口（例如 60000-65000）。${PLAIN}"
        return 1
    fi

    local start_port="${BASH_REMATCH[1]}"
    local end_port="${BASH_REMATCH[2]}"
    if (( start_port < 1 || start_port > 65535 || end_port < 1 || end_port > 65535 || start_port >= end_port )); then
        echo -e "${RED}范围无效：端口均需在 1~65535 之间，且起始端口必须小于结束端口。${PLAIN}"
        return 1
    fi

    # 2. 输入本地监听目标端口
    local target_port=""
    read_menu_choice "请输入本地监听目标端口（格式如 1443）: " target_port || return 0
    if [[ ! "$target_port" =~ ^[1-9][0-9]*$ ]] || (( target_port < 1 || target_port > 65535 )); then
        echo -e "${RED}输入无效：目标端口必须为 1~65535 之间的纯数字。${PLAIN}"
        return 1
    fi

    # 3. 输入可选目标公网 IPv4
    local target_ip=""
    read_menu_choice "请输入需要绑定的目标公网 IPv4 地址（直接回车则默认对本机所有 IP 生效）: " target_ip || return 0
    local nat_rule=""
    if [[ -z "$target_ip" ]]; then
        nat_rule="udp dport ${start_port}-${end_port} counter redirect to :${target_port}"
        echo -e "${CYAN}将生成通用转发规则（对本机所有 IPv4/IPv6 生效）：${nat_rule}${PLAIN}"
    else
        if ! is_valid_ipv4 "$target_ip"; then
            echo -e "${RED}输入无效：${target_ip} 不是合法的 IPv4 地址。${PLAIN}"
            return 1
        fi
        nat_rule="ip daddr ${target_ip} udp dport ${start_port}-${end_port} counter redirect to :${target_port}"
        echo -e "${CYAN}将生成精准 IPv4 转发规则：${nat_rule}${PLAIN}"
    fi

    local rule_file="/etc/nftables.d/hy2_nat.nft"
    if ! apply_nftables_rule "$rule_file" <<EOF
# Managed by debian12menu.sh - UDP Port Hopping NAT
table inet hy2_nat
delete table inet hy2_nat

table inet hy2_nat {
    chain prerouting {
        type nat hook prerouting priority dstnat; policy accept;
        ${nat_rule}
    }
}
EOF
    then
        echo -e "${RED}应用 UDP 转发规则失败，请检查上方输出。${PLAIN}"
        return 1
    fi

    echo -e "${GREEN}nftables 端口转发配置成功并已立即生效！当前 table inet hy2_nat 规则如下：${PLAIN}"
    echo "----------------------------------------"
    nft list table inet hy2_nat
    echo "----------------------------------------"
}

# ==============================================================================
# 4. 常用软件类 - 功能实现
# 说明：所有第三方脚本均通过独立子进程调用，保留其原厂快捷指令（pf / singbox / x-ui）
# ==============================================================================

# 4.1 Realm 转发
software_realm() {
    require_root || return 1
    echo -e "${CYAN}[4.1] 正在调用 Realm (xwPF) 原厂安装脚本...${PLAIN}"
    if run_remote_script "4.1 Realm 转发" "https://raw.githubusercontent.com/zywe03/realm-xwPF/main/xwPF.sh" install; then
        echo ""
        echo -e "${YELLOW}================================================================${PLAIN}"
        echo -e "${YELLOW}【提示】Realm 安装/操作已结束。后续可直接在终端输入 pf 呼出 Realm 管理菜单。${PLAIN}"
        echo -e "${YELLOW}================================================================${PLAIN}"
    fi
}

# 4.2 Sing-box
software_singbox() {
    require_root || return 1
    echo -e "${CYAN}[4.2] 正在调用 Sing-box 原厂管理脚本...${PLAIN}"
    if run_remote_script "4.2 Sing-box" "https://raw.githubusercontent.com/SpeedupMaster/sing-box/main/sing-box.sh"; then
        echo ""
        echo -e "${YELLOW}================================================================${PLAIN}"
        echo -e "${YELLOW}【提示】Sing-box 操作已结束。后续可直接在终端输入 singbox 呼出 Sing-box 管理菜单。${PLAIN}"
        echo -e "${YELLOW}================================================================${PLAIN}"
    fi
}

# 4.3 3x-ui 安装（指定 v3.10.2）
software_3xui_install() {
    require_root || return 1
    echo -e "${CYAN}[4.3] 正在安装 3x-ui (v3.10.2)...${PLAIN}"
    if run_remote_script "4.3 3x-ui 安装" "https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh" v3.10.2; then
        echo ""
        echo -e "${YELLOW}================================================================${PLAIN}"
        echo -e "${YELLOW}【提示】3x-ui 安装/操作已结束。后续可直接在终端输入 x-ui 呼出 3x-ui 面板管理菜单。${PLAIN}"
        echo -e "${YELLOW}================================================================${PLAIN}"
    fi
}

# 4.4 3x-ui 修改监听 IP
software_3xui_listen_ip() {
    require_root || return 1

    if [[ ! -x /usr/local/x-ui/x-ui ]]; then
        echo -e "${RED}错误：未检测到 /usr/local/x-ui/x-ui，请先执行 [4.3 3x-ui 安装]。${PLAIN}"
        return 1
    fi

    echo -e "${CYAN}[4.4] 3x-ui 监听 IP 管理${PLAIN}"
    local xui_choice=""
    read_menu_choice "1 = 设置指定监听 IP, 2 = 清除监听 IP (恢复 0.0.0.0), 0 = 取消返回: " xui_choice || return 0

    case "$xui_choice" in
        1)
            local ip=""
            read_menu_choice "请输入要绑定的 IPv4 监听地址: " ip || return 0
            if ! is_valid_ipv4 "$ip"; then
                echo -e "${RED}输入无效：${ip} 不是合法的 IPv4 地址，操作已取消。${PLAIN}"
                return 1
            fi
            if ! /usr/local/x-ui/x-ui setting -listenIP "$ip"; then
                echo -e "${RED}设置监听 IP 失败。${PLAIN}"
                return 1
            fi
            echo -e "${GREEN}已将 3x-ui 监听 IP 设置为 ${ip}。${PLAIN}"
            ;;
        2)
            if ! /usr/local/x-ui/x-ui setting -listenIP 0.0.0.0; then
                echo -e "${RED}清除监听 IP 失败。${PLAIN}"
                return 1
            fi
            echo -e "${GREEN}已清除指定监听 IP，恢复为 0.0.0.0。${PLAIN}"
            ;;
        *)
            echo -e "${YELLOW}已取消操作并返回。${PLAIN}"
            return 0
            ;;
    esac

    echo -e "${CYAN}正在重启 x-ui 服务以使配置生效...${PLAIN}"
    if systemctl restart x-ui; then
        echo -e "${GREEN}x-ui 服务已重启，当前配置与运行状态：${PLAIN}"
        echo "----------------------------------------"
        /usr/local/x-ui/x-ui setting -show true 2>/dev/null || true
        echo "服务状态: $(systemctl is-active x-ui 2>/dev/null || echo unknown)"
        echo "----------------------------------------"
    else
        echo -e "${RED}重启 x-ui 服务失败，请运行 systemctl status x-ui 排查。${PLAIN}"
        return 1
    fi
}

# 4.5 IP 净化 - 中枢
software_ip_purify_hub() {
    require_root || return 1
    echo -e "${CYAN}[4.5] 正在调用 IP-Sentinel 中枢安装脚本...${PLAIN}"
    run_remote_script "4.5 IP 净化 - 中枢" "https://raw.githubusercontent.com/hotyue/IP-Sentinel/main/master/install_master.sh"
}

# 4.6 IP 净化 - 节点
software_ip_purify_node() {
    require_root || return 1
    echo -e "${CYAN}[4.6] 正在调用 IP-Sentinel 节点安装脚本...${PLAIN}"
    run_remote_script "4.6 IP 净化 - 节点" "https://raw.githubusercontent.com/hotyue/IP-Sentinel/main/install.sh"
}

# 4.7 WireGuard 隧道配置助手（辅助子函数）
wg_install_pkg() {
    require_root || return 1

    echo -e "${CYAN}正在安装 WireGuard (wireguard, wireguard-tools)...${PLAIN}"
    if ! apt-get update || ! DEBIAN_FRONTEND=noninteractive apt-get install -y wireguard wireguard-tools; then
        echo -e "${RED}WireGuard 安装失败，请检查网络或软件源。${PLAIN}"
        return 1
    fi

    if command -v wg >/dev/null 2>&1; then
        echo -e "${GREEN}WireGuard 安装成功：$(command -v wg) ($(wg --version 2>/dev/null))${PLAIN}"
    else
        echo -e "${RED}安装后未检测到 wg 命令，请检查系统环境。${PLAIN}"
        return 1
    fi
}

wg_generate_keypair() {
    if ! command -v wg >/dev/null 2>&1; then
        echo -e "${RED}错误：未检测到 wg 命令，请先选择 [1. 安装 WireGuard]。${PLAIN}"
        return 1
    fi

    local priv_key pub_key
    priv_key="$(wg genkey)" || { echo -e "${RED}生成私钥失败。${PLAIN}"; return 1; }
    pub_key="$(printf '%s' "$priv_key" | wg pubkey)" || { echo -e "${RED}派生公钥失败。${PLAIN}"; return 1; }

    echo ""
    echo -e "${GREEN}已生成新的 WireGuard 密钥对：${PLAIN}"
    echo "私钥 (PrivateKey - 填进本机配置): ${priv_key}"
    echo "公钥 (PublicKey  - 发给对端配置): ${pub_key}"
}

# 校验 WireGuard AllowedIPs（支持单个或多个逗号分隔的合法 IPv4/IPv6 CIDR 网段）
is_valid_wg_allowed_ips() {
    local raw="$1"
    [[ -n "$raw" ]] || return 1

    local IFS=','
    local items=()
    read -ra items <<< "$raw"
    (( ${#items[@]} > 0 )) || return 1
    # 拒绝末尾悬空逗号（如 "10.1.1.0/24,"）
    [[ "$raw" =~ ,[[:space:]]*$ ]] && return 1

    local item="" ip="" prefix=""
    for item in "${items[@]}"; do
        # 去除首尾空白
        item="${item#"${item%%[![:space:]]*}"}"
        item="${item%"${item##*[![:space:]]}"}"
        [[ -n "$item" ]] || return 1

        if is_valid_ipv4_cidr "$item"; then
            continue
        fi
        # 兼容合法 IPv6/CIDR（如 ::/0、fd00::/64）
        if [[ "$item" == *:* && "$item" == */* ]]; then
            ip="${item%/*}"
            prefix="${item#*/}"
            if [[ "$ip" =~ ^[0-9a-fA-F:]+$ && "$prefix" =~ ^[0-9]+$ ]] && (( prefix >= 0 && prefix <= 128 )); then
                continue
            fi
        fi
        return 1
    done
    return 0
}

# 向标准输出生成 WireGuard 配置文件底部的 NAT 状态注释块（根据 /etc/nftables.d/wg_nat.nft 实际状态）
emit_wg_nat_comment_block() {
    local nat_file="/etc/nftables.d/wg_nat.nft"
    if [[ -s "$nat_file" ]]; then
        echo "#---已配置nftables NAT 伪装，末节节点可通过本机访问公网---"
        awk '!/^[[:space:]]*#/ && NF { print "#" $0 }' "$nat_file"
    else
        echo "#---未配置 nftables NAT 伪装---"
        echo "#无"
    fi
    echo "#---NAT END---"
}

# 判断 AllowedIPs 中是否含有宽掩码（IPv4 非 /32 或 IPv6 非 /128），用于中心节点提醒
_wg_allowed_has_wide_prefix() {
    local raw="$1" item=""
    local IFS=','
    for item in $raw; do
        item="${item//[[:space:]]/}"
        [[ -z "$item" ]] && continue
        if [[ "$item" == *:* ]]; then
            [[ "${item##*/}" == "128" ]] || return 0
        else
            [[ "${item##*/}" == "32" ]] || return 0
        fi
    done
    return 1
}

# 解析 wg0.conf 中的全部 [Peer] 块，按出现顺序输出：start_line<TAB>end_line<TAB>desc<TAB>pubkey<TAB>allowed_ips
wg_collect_peers() {
    local wg_conf="${1:-/etc/wireguard/wg0.conf}"
    [[ -f "$wg_conf" ]] || return 0

    awk '
        { lines[NR] = $0 }
        END {
            n = NR
            for (i = 1; i <= n; i++) {
                if (lines[i] ~ /^[[:space:]]*\[Peer\][[:space:]]*$/) {
                    start = i
                    desc = ""
                    # 向上识别标准头注释 #-----------对端 <备注> 配置-----------
                    if (i > 1 && lines[i - 1] ~ /^#-+对端[[:space:]]+.+[[:space:]]+配置-+$/) {
                        start = i - 1
                        d = lines[i - 1]
                        sub(/^#-+对端[[:space:]]+/, "", d)
                        sub(/[[:space:]]+配置-+$/, "", d)
                        desc = d
                        if (start > 1 && lines[start - 1] ~ /^[[:space:]]*#[[:space:]]*$/) {
                            start = start - 1
                        }
                    }

                    pub = ""
                    allow = ""
                    end = n
                    for (j = i + 1; j <= n; j++) {
                        if (lines[j] ~ /^[[:space:]]*\[Peer\][[:space:]]*$/ ||
                            lines[j] ~ /^[[:space:]]*\[Interface\][[:space:]]*$/ ||
                            lines[j] ~ /^#-+对端[[:space:]]+.+[[:space:]]+配置-+$/ ||
                            lines[j] ~ /^#---未配置 nftables NAT 伪装---$/ ||
                            lines[j] ~ /^#---已配置nftables NAT 伪装/) {
                            end = j - 1
                            # 若紧邻下段边界前是一行单独的 # 分隔符，留给下一段（避免吞掉 NAT 块前导 #）
                            if (end > i && lines[end] ~ /^[[:space:]]*#[[:space:]]*$/) {
                                end = end - 1
                            }
                            break
                        }
                        if (lines[j] ~ /^[[:space:]]*PublicKey[[:space:]]*=/) {
                            v = lines[j]
                            sub(/^[[:space:]]*PublicKey[[:space:]]*=[[:space:]]*/, "", v)
                            sub(/[[:space:]]+$/, "", v)
                            pub = v
                        } else if (lines[j] ~ /^[[:space:]]*AllowedIPs[[:space:]]*=/) {
                            v = lines[j]
                            sub(/^[[:space:]]*AllowedIPs[[:space:]]*=[[:space:]]*/, "", v)
                            sub(/[[:space:]]+$/, "", v)
                            allow = v
                        }
                    }

                    if (desc == "") {
                        if (length(pub) >= 8) {
                            desc = substr(pub, 1, 8)
                        } else {
                            desc = "未知Peer"
                        }
                    }
                    printf "%d\t%d\t%s\t%s\t%s\n", start, end, desc, pub, allow
                    i = end
                }
            }
        }
    ' "$wg_conf"
}

# 清理多余历史备份，仅保留最近 N 个 wg0.conf.bak.*（默认保留 5 个，防止含私钥备份无限堆积）
_wg_prune_backups() {
    local wg_conf="${1:-/etc/wireguard/wg0.conf}"
    local keep="${2:-5}"
    local -a baks=()
    local f=""
    while IFS= read -r f; do
        [[ -n "$f" ]] && baks+=("$f")
    done < <(ls -1t "${wg_conf}".bak.[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9] 2>/dev/null || true)
    if (( ${#baks[@]} > keep )); then
        local idx
        for (( idx = keep; idx < ${#baks[@]}; idx++ )); do
            rm -f "${baks[$idx]}" 2>/dev/null || true
        done
    fi
}

# 安全双向同步 /etc/wireguard/wg0.conf 底部的 NAT 状态注释块（不截断用户后续追加的 [Peer] 等配置）
sync_wg_nat_comment_block() {
    local wg_conf="${1:-/etc/wireguard/wg0.conf}"
    local mode="${2:-verbose}"
    [[ -f "$wg_conf" ]] || return 1

    if [[ "$mode" != "quiet" ]]; then
        local wg_bak="${wg_conf}.bak.$(date +%Y%m%d%H%M%S)"
        if cp -a "$wg_conf" "$wg_bak" && chmod 600 "$wg_bak"; then
            echo -e "${YELLOW}已备份原 WireGuard 配置至：${wg_bak}${PLAIN}"
            _wg_prune_backups "$wg_conf" 5
        fi
    fi

    local tmp_wg="" nat_block="" _saved_traps=""
    tmp_wg="$(mktemp /etc/wireguard/.wg0.conf.sync.XXXXXX 2>/dev/null)" || {
        echo -e "${YELLOW}警告：创建临时文件失败，未能同步更新 ${wg_conf} 底部的 NAT 注释块。${PLAIN}"
        return 1
    }
    chmod 600 "$tmp_wg" 2>/dev/null || true
    # 保存既有 trap 并在函数结束时恢复，避免覆盖外层调用者的清理钩子（M02）
    _saved_traps="$(trap -p INT TERM HUP EXIT)"
    trap "rm -f $(printf '%q' "$tmp_wg")" INT TERM HUP EXIT
    nat_block="$(emit_wg_nat_comment_block)"

    # 仅替换 NAT 注释块区间（支持成对标记、无 END 标记旧文件及多块自动去重），绝不截断用户后续追加的 [Peer] 等配置
    NAT_BLOCK="$nat_block" awk '
        BEGIN { in_nat = 0; replaced = 0 }
        !in_nat && (/^#---未配置 nftables NAT 伪装---$/ || /^#---已配置nftables NAT 伪装，末节节点可通过本机访问公网---$/) {
            if (!replaced) {
                print ENVIRON["NAT_BLOCK"]
                replaced = 1
            }
            in_nat = 1
            next
        }
        in_nat {
            if (/^#---NAT END---$/) {
                in_nat = 0
                next
            }
            # 兼容不含 #---NAT END--- 的旧文件：遇到非注释行说明进入用户后续配置段，立即停止跳过并保留该行
            if ($0 !~ /^#/) {
                in_nat = 0
                print
            }
            next
        }
        { print }
        END {
            if (!replaced) {
                print "#"
                print ENVIRON["NAT_BLOCK"]
            }
        }
    ' "$wg_conf" > "$tmp_wg"

    # 同目录原子替换，避免中断导致截断（M04）
    chmod 600 "$tmp_wg"
    if ! mv -f "$tmp_wg" "$wg_conf"; then
        rm -f "$tmp_wg"
        trap - INT TERM HUP EXIT
        [[ -n "$_saved_traps" ]] && eval "$_saved_traps"
        return 1
    fi
    trap - INT TERM HUP EXIT
    [[ -n "$_saved_traps" ]] && eval "$_saved_traps"
    if [[ "$mode" != "quiet" ]]; then
        echo -e "${GREEN}已安全同步更新 ${wg_conf} 中的 NAT 状态注释块（保留其余全部配置）。${PLAIN}"
    fi
}

# 原子重写 wg0.conf（静默 .bak 备份 + 原子 mv 替换 + 同步 NAT 注释块 + wg-quick 语法自检回滚）
wg_rewrite_conf() {
    local wg_conf="$1"
    local src_tmp="$2"
    [[ -f "$src_tmp" ]] || return 1

    local wg_bak=""
    if [[ -f "$wg_conf" ]]; then
        wg_bak="${wg_conf}.bak.$(date +%Y%m%d%H%M%S)"
        if cp -a "$wg_conf" "$wg_bak" 2>/dev/null && chmod 600 "$wg_bak" 2>/dev/null; then
            _wg_prune_backups "$wg_conf" 5
        else
            echo -e "${RED}错误：备份原配置 ${wg_conf} 失败，为保证安全回滚已中止写入。${PLAIN}"
            return 1
        fi
    fi

    local atomic_tmp="${wg_conf}.new.$$"
    if ! cp -f "$src_tmp" "$atomic_tmp" || ! chmod 600 "$atomic_tmp" || ! mv -f "$atomic_tmp" "$wg_conf"; then
        rm -f "$atomic_tmp"
        return 1
    fi

    sync_wg_nat_comment_block "$wg_conf" "quiet" || true

    # 若系统存在 wg-quick，执行语法自检；失败则自动回滚至修改前备份（M05）
    if command -v wg-quick >/dev/null 2>&1; then
        if ! wg-quick strip wg0 >/dev/null 2>&1; then
            echo -e "${RED}错误：新配置未通过 wg-quick strip wg0 语法校验，正在自动回滚原配置...${PLAIN}"
            if [[ -n "$wg_bak" && -f "$wg_bak" ]]; then
                cp -a "$wg_bak" "$atomic_tmp" 2>/dev/null && chmod 600 "$atomic_tmp" 2>/dev/null && mv -f "$atomic_tmp" "$wg_conf" 2>/dev/null || true
            fi
            return 1
        fi
    fi
}

# 4.7.3 功能 3：中心服务端节点手动增加末节 Peer
wg_peer_add() {
    local wg_conf="/etc/wireguard/wg0.conf"
    if [[ ! -f "$wg_conf" ]]; then
        echo -e "${RED}错误：未检测到 ${wg_conf}，请先执行第 2 项完成中心节点配置。${PLAIN}"
        return 1
    fi
    if ! grep -qE '^#[[:space:]]*本机为.*中心' "$wg_conf"; then
        echo -e "${RED}错误：当前配置不是中心节点（末节节点不支持多 Peer），请先执行第 2 项完成中心节点配置。${PLAIN}"
        return 1
    fi

    local -a exist_pubs=() exist_allows=() exist_descs=()
    local _s _e _d _p _a
    while IFS=$'\t' read -r _s _e _d _p _a; do
        [[ -n "$_d" ]] && exist_descs+=("$_d")
        [[ -n "$_p" ]] && exist_pubs+=("$_p")
        [[ -n "$_a" ]] && exist_allows+=("$_a")
    done < <(wg_collect_peers "$wg_conf")
    # 自检基数直接统计 [Peer] 行数，避免缺 PublicKey 的手工异常 Peer 导致误判中止（M01）
    local orig_count=0
    orig_count="$(grep -cE '^[[:space:]]*\[Peer\][[:space:]]*$' "$wg_conf" || true)"

    local -a new_pubs=() new_allows=() new_descs=()
    local peer_pub="" peer_allowed="" PEER_LABEL=""
    local peer_idx="$orig_count"
    while true; do
        peer_idx=$((peer_idx + 1))
        # 生成默认标签时自动避让已存在的同名备注（R01）
        local _desc_hit=1 _ed=""
        while (( _desc_hit )); do
            _desc_hit=0
            for _ed in "${exist_descs[@]}" "${new_descs[@]}"; do
                if [[ "$_ed" == "末节${peer_idx}" ]]; then
                    _desc_hit=1
                    peer_idx=$((peer_idx + 1))
                    break
                fi
            done
        done

        # 1. 先输入末节描述（留空自动递增 末节N，并过滤制表符等控制字符）
        read_menu_choice "请输入该末节描述（如 某地末节，回车默认 末节${peer_idx}）: " PEER_LABEL || return 0
        PEER_LABEL="${PEER_LABEL//[$'\t\r\n']/ }"
        [[ -z "$PEER_LABEL" ]] && PEER_LABEL="末节${peer_idx}"

        # 2. 末节公钥（动态代入 PEER_LABEL，含格式与重复校验）
        while true; do
            read_menu_choice "请输入新增末节 ${PEER_LABEL} 的公钥 (PublicKey): " peer_pub || return 0
            if [[ "$peer_pub" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
                local _dup=0 e
                for e in "${exist_pubs[@]}" "${new_pubs[@]}"; do
                    [[ "$e" == "$peer_pub" ]] && _dup=1
                done
                if [[ $_dup -eq 1 ]]; then
                    echo -e "${YELLOW}该公钥已存在，请勿重复添加。${PLAIN}"
                    continue
                fi
                break
            fi
            echo -e "${RED}对端公钥格式无效：WireGuard 公钥应为 44 位 Base64 字符串（以 = 结尾）。${PLAIN}"
        done

        # 3. 末节 AllowedIPs（动态代入 PEER_LABEL，强制手输 + 宽掩码二次确认 + 重复校验）
        while true; do
            read_menu_choice "请输入新增末节 ${PEER_LABEL} 的WG内网地址 AllowedIPs（如 10.1.1.2/32）: " peer_allowed || return 0
            if [[ -z "$peer_allowed" ]]; then
                echo -e "${RED}AllowedIPs 不能为空，请输入该末节的 /32 地址（如 10.1.1.2/32）。${PLAIN}"
                continue
            fi
            if ! is_valid_wg_allowed_ips "$peer_allowed"; then
                echo -e "${RED}格式无效：请输入合法 CIDR（如 10.1.1.2/32），多个网段可用逗号分隔。${PLAIN}"
                continue
            fi

            if _wg_allowed_has_wide_prefix "$peer_allowed"; then
                echo -e "${YELLOW}提示：中心节点的每条 Peer 建议只写该末节的 /32；当前掩码更宽，可能覆盖其他末节并造成路由冲突。${PLAIN}"
                local _ack=""
                read_menu_choice "仍要继续？[y/N]: " _ack || _ack="N"
                case "${_ack,,}" in
                    y|yes) ;;
                    *) continue ;;
                esac
            fi

            local _d2=0 a
            for a in "${exist_allows[@]}" "${new_allows[@]}"; do
                [[ "$a" == "$peer_allowed" ]] && _d2=1
            done
            if [[ $_d2 -eq 1 ]]; then
                echo -e "${YELLOW}该 AllowedIPs 已存在，请勿重复添加。${PLAIN}"
                continue
            fi
            break
        done

        new_pubs+=("$peer_pub")
        new_allows+=("$peer_allowed")
        new_descs+=("$PEER_LABEL")

        local more=""
        read_menu_choice "是否继续添加其他末节节点？[y/N]: " more || more="N"
        case "${more,,}" in
            y|yes) continue ;;
            *) break ;;
        esac
    done

    local added_count="${#new_pubs[@]}"
    (( added_count > 0 )) || return 0

    local add_block="" i
    for i in "${!new_pubs[@]}"; do
        add_block+=$'#\n'
        add_block+="#-----------对端 ${new_descs[$i]} 配置-----------"$'\n'
        add_block+=$'[Peer]\n'
        add_block+="PublicKey = ${new_pubs[$i]}"$'\n'
        add_block+="AllowedIPs = ${new_allows[$i]}"$'\n'
    done

    local tmp_out=""
    tmp_out="$(mktemp /etc/wireguard/.wg0.conf.add.XXXXXX 2>/dev/null)" || {
        echo -e "${RED}错误：创建临时文件失败，操作已中止。${PLAIN}"
        return 1
    }
    chmod 600 "$tmp_out" 2>/dev/null || true
    trap "rm -f $(printf '%q' "$tmp_out")" INT TERM HUP EXIT

    # 将新 Peer 块插入到 NAT 注释块（及其前导 #）之前；若无 NAT 注释块则追加到文件末尾
    ADD_BLOCK="${add_block%$'\n'}" awk '
        { lines[NR] = $0 }
        END {
            n = NR
            ins = 0
            for (i = 1; i <= n; i++) {
                if (lines[i] ~ /^#---未配置 nftables NAT 伪装---$/ || lines[i] ~ /^#---已配置nftables NAT 伪装/) {
                    ins = i
                    if (ins > 1 && lines[ins - 1] ~ /^[[:space:]]*#[[:space:]]*$/) {
                        ins = ins - 1
                    }
                    break
                }
            }
            if (ins > 0) {
                for (i = 1; i < ins; i++) print lines[i]
                print ENVIRON["ADD_BLOCK"]
                for (i = ins; i <= n; i++) print lines[i]
            } else {
                for (i = 1; i <= n; i++) print lines[i]
                print ENVIRON["ADD_BLOCK"]
            }
        }
    ' "$wg_conf" > "$tmp_out"

    # 写入前自检：校验新文件 [Peer] 总数与头注释一致性
    local new_total=0 expected_total=$((orig_count + added_count))
    new_total="$(grep -cE '^[[:space:]]*\[Peer\][[:space:]]*$' "$tmp_out" || true)"
    if (( new_total != expected_total )); then
        echo -e "${RED}错误：写入前自检失败（预期 ${expected_total} 条 Peer，实际 ${new_total} 条），已取消写入以保护原配置。${PLAIN}"
        rm -f "$tmp_out"
        trap - INT TERM HUP EXIT
        return 1
    fi

    if ! wg_rewrite_conf "$wg_conf" "$tmp_out"; then
        echo -e "${RED}错误：写入 ${wg_conf} 失败。${PLAIN}"
        rm -f "$tmp_out"
        trap - INT TERM HUP EXIT
        return 1
    fi

    rm -f "$tmp_out"
    trap - INT TERM HUP EXIT
    echo -e "${GREEN}已添加 ${added_count} 条末节 Peer，当前共 ${new_total} 条${PLAIN}"
    echo -e "${CYAN}提示：如需立即生效，请执行第 4 项 [启动 / 重载 / 设开机自启]。${PLAIN}"
}

# 4.7.3 功能 4：中心服务端节点删除指定末节 Peer
wg_peer_del() {
    local wg_conf="/etc/wireguard/wg0.conf"
    if [[ ! -f "$wg_conf" ]]; then
        echo -e "${RED}错误：未检测到 ${wg_conf}，请先执行第 2 项完成中心节点配置。${PLAIN}"
        return 1
    fi
    if ! grep -qE '^#[[:space:]]*本机为.*中心' "$wg_conf"; then
        echo -e "${RED}错误：当前配置不是中心节点（末节节点不支持多 Peer），请先执行第 2 项完成中心节点配置。${PLAIN}"
        return 1
    fi

    local -a p_starts=() p_ends=() p_descs=() p_pubs=() p_allows=()
    local _s _e _d _p _a
    while IFS=$'\t' read -r _s _e _d _p _a; do
        [[ -n "$_s" ]] || continue
        p_starts+=("$_s")
        p_ends+=("$_e")
        p_descs+=("$_d")
        p_pubs+=("$_p")
        p_allows+=("$_a")
    done < <(wg_collect_peers "$wg_conf")

    local count="${#p_starts[@]}"
    if (( count == 0 )); then
        echo -e "${YELLOW}当前没有可删除的末节 Peer${PLAIN}"
        return 0
    fi

    echo ""
    echo -e "${CYAN}当前末节 Peer 列表：${PLAIN}"
    local i
    for i in "${!p_starts[@]}"; do
        echo "  $((i + 1)). ${p_descs[$i]}_${p_allows[$i]}"
    done
    echo "  0. 取消"

    local del_idx=""
    while true; do
        read_menu_choice "请输入要删除的末节编号 [0-${count}]: " del_idx || return 0
        if [[ "$del_idx" == "0" ]]; then
            echo -e "${YELLOW}已取消删除操作。${PLAIN}"
            return 0
        fi
        if [[ "$del_idx" =~ ^[1-9][0-9]*$ ]] && (( del_idx >= 1 && del_idx <= count )); then
            break
        fi
        echo -e "${RED}无效编号，请输入 0-${count} 之间的数字。${PLAIN}"
    done

    local idx=$((del_idx - 1))
    local del_start="${p_starts[$idx]}"
    local del_end="${p_ends[$idx]}"
    local target_label="${p_descs[$idx]}_${p_allows[$idx]}"

    local tmp_out=""
    tmp_out="$(mktemp /etc/wireguard/.wg0.conf.del.XXXXXX 2>/dev/null)" || {
        echo -e "${RED}错误：创建临时文件失败，操作已中止。${PLAIN}"
        return 1
    }
    chmod 600 "$tmp_out" 2>/dev/null || true
    trap "rm -f $(printf '%q' "$tmp_out")" INT TERM HUP EXIT

    # 仅在删除点恰好拼接出连续空行时合并，不改动文件其余位置的排版（P01）
    awk -v s="$del_start" -v e="$del_end" '
        NR < s || NR > e {
            if (NR == e + 1 && prev_blank && $0 ~ /^[[:space:]]*$/) next
            prev_blank = ($0 ~ /^[[:space:]]*$/)
            print
        }
    ' "$wg_conf" > "$tmp_out"

    local remain_count=0 expected_remain=$((count - 1))
    remain_count="$(grep -cE '^[[:space:]]*\[Peer\][[:space:]]*$' "$tmp_out" || true)"
    if (( remain_count != expected_remain )); then
        echo -e "${RED}错误：写入前自检失败（预期剩余 ${expected_remain} 条 Peer，实际 ${remain_count} 条），已取消写入以保护原配置。${PLAIN}"
        rm -f "$tmp_out"
        trap - INT TERM HUP EXIT
        return 1
    fi

    if ! wg_rewrite_conf "$wg_conf" "$tmp_out"; then
        echo -e "${RED}错误：写入 ${wg_conf} 失败。${PLAIN}"
        rm -f "$tmp_out"
        trap - INT TERM HUP EXIT
        return 1
    fi

    rm -f "$tmp_out"
    trap - INT TERM HUP EXIT
    echo -e "${GREEN}已删除 1 条末节 Peer（${target_label}），当前剩余 ${remain_count} 条${PLAIN}"
    echo -e "${CYAN}提示：如需立即生效，请执行第 4 项 [启动 / 重载 / 设开机自启]。${PLAIN}"
}

wg_configure_wg0() {
    require_root || return 1

    if ! command -v wg >/dev/null 2>&1; then
        echo -e "${RED}错误：未检测到 wg 命令，请先选择 [1. 安装 WireGuard]。${PLAIN}"
        return 1
    fi

    echo ""
    echo -e "${CYAN}请选择 WireGuard 配置方式：${PLAIN}"
    echo "  1. 末节客户端节点 (含 Endpoint 与 PersistentKeepalive = 25)"
    echo "  2. 中心服务端节点 (完整配置：自动开启并持久化 net.ipv4.ip_forward=1)"
    echo "  3. 中心服务端节点（手动增加 peer 末节）"
    echo "  4. 中心服务端节点（删除指定 peer 末节）"
    echo "  0. 取消返回"
    local wg_role=""
    read_menu_choice "请输入选项 [0-4]: " wg_role || return 0

    case "$wg_role" in
        1|2) ;;
        3)
            wg_peer_add
            return $?
            ;;
        4)
            wg_peer_del
            return $?
            ;;
        0)
            echo -e "${YELLOW}已取消配置。${PLAIN}"
            return 0
            ;;
        *)
            echo -e "${RED}无效输入，请输入 0-4 之间的数字，操作已取消。${PLAIN}"
            return 1
            ;;
    esac

    # 1. 本机私钥（留空自动生成并带标签打印）
    local local_priv="" local_pub=""
    read_menu_choice "请输入本机私钥 PrivateKey（直接回车将自动生成一对新密钥）: " local_priv || return 0
    if [[ -z "$local_priv" ]]; then
        local_priv="$(wg genkey)" || { echo -e "${RED}自动生成私钥失败。${PLAIN}"; return 1; }
        local_pub="$(printf '%s' "$local_priv" | wg pubkey)" || { echo -e "${RED}自动派生公钥失败。${PLAIN}"; return 1; }
        echo -e "${GREEN}已自动生成密钥对，请妥善保存：${PLAIN}"
        echo "私钥 (PrivateKey - 填进本机配置): ${local_priv}"
        echo "公钥 (PublicKey  - 发给对端配置): ${local_pub}"
    elif [[ ! "$local_priv" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
        echo -e "${RED}私钥格式无效：WireGuard 密钥应为 44 位 Base64 字符串（以 = 结尾）。${PLAIN}"
        return 1
    fi

    # 2. 本机监听端口（强制手动输入并循环校验 1~65535）
    local listen_port=""
    while true; do
        read_menu_choice "请输入本机 WireGuard 监听端口（如 56666）: " listen_port || return 0
        if [[ "$listen_port" =~ ^[1-9][0-9]*$ ]] && (( listen_port >= 1 && listen_port <= 65535 )); then
            break
        fi
        echo -e "${RED}端口无效：必须为 1~65535 之间的纯数字且不可留空，请重新输入。${PLAIN}"
    done

    # 3. 本机 WG 内网地址（严格校验 IPv4/CIDR）
    local addr_prompt="请输入本机 WG 内网地址 Address（如 10.1.1.2/32）: "
    [[ "$wg_role" == "2" ]] && addr_prompt="请输入本机 WG 内网地址 Address（如 10.1.1.1/24）: "
    local local_addr=""
    while true; do
        read_menu_choice "$addr_prompt" local_addr || return 0
        if is_valid_ipv4_cidr "$local_addr"; then
            break
        fi
        echo -e "${RED}输入无效：请填写合法的 IPv4/掩码 地址（例如 10.1.1.2/32 或 10.1.1.1/24）。${PLAIN}"
    done

    local -a peer_pubs=() peer_allows=() peer_descs=()
    local peer_pub="" peer_allowed="" PEER_DESC="" peer_endpoint=""

    if [[ "$wg_role" == "1" ]]; then
        # ---------- 末节客户端：单 Peer（对端可以是中心，也可以是另一个末节），与中心分支统一为“描述优先” ----------
        # 1. 先输描述（默认 "peer"，过滤制表符/换行）
        read_menu_choice "请输入对端 描述（如 某某中心 或 某某末节，回车默认 peer）：" PEER_DESC || return 0
        PEER_DESC="${PEER_DESC//[$'\t\r\n']/ }"
        [[ -z "$PEER_DESC" ]] && PEER_DESC="peer"

        # 2. 公钥（动态代入描述）
        while true; do
            read_menu_choice "请输入 ${PEER_DESC} 的公钥 (PublicKey): " peer_pub || return 0
            if [[ "$peer_pub" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
                break
            fi
            echo -e "${RED}对端公钥格式无效：WireGuard 公钥应为 44 位 Base64 字符串（以 = 结尾），请重新输入。${PLAIN}"
        done

        # 3. AllowedIPs（动态代入描述；保留按本端地址前三位推导 /24 的默认值）
        local local_ip="${local_addr%%/*}"
        local default_allowed_ips="${local_ip%.*}.0/24"
        while true; do
            read_menu_choice "请输入 ${PEER_DESC} 的所属 WG 网段 AllowedIPs（回车默认 ${default_allowed_ips}）：" peer_allowed || return 0
            [[ -z "$peer_allowed" ]] && peer_allowed="$default_allowed_ips"
            if is_valid_wg_allowed_ips "$peer_allowed"; then
                break
            fi
            echo -e "${RED}AllowedIPs 格式无效：请输入合法的 CIDR 网段（例如 ${default_allowed_ips}、10.2.0.0/16 或 0.0.0.0/0，多个网段可用逗号分隔）。${PLAIN}"
        done

        # 4. Endpoint（动态代入描述）
        while true; do
            read_menu_choice "请输入 ${PEER_DESC} 的公网IP及端口 Endpoint (如 1.2.3.4:56666): " peer_endpoint || return 0
            if [[ "$peer_endpoint" =~ ^([^:[:space:]]+|\[[^][:space:]]+\]):([1-9][0-9]*)$ ]] && (( BASH_REMATCH[2] >= 1 && BASH_REMATCH[2] <= 65535 )); then
                break
            fi
            echo -e "${RED}Endpoint 格式无效，请输入合法的 IP:端口 或 [IPv6]:端口（端口 1~65535）。${PLAIN}"
        done
    else
        # ---------- 中心服务端：循环录入 1~N 个末节 Peer（先输描述并动态代入后续提示语） ----------
        local peer_idx=0 PEER_LABEL=""
        while true; do
            peer_idx=$((peer_idx + 1))

            # 1. 先输入末节描述（留空默认 末节N）
            read_menu_choice "请输入该末节描述（如 某地末节，回车默认 末节${peer_idx}）: " PEER_LABEL || return 0
            PEER_LABEL="${PEER_LABEL//[$'\t\r\n']/ }"
            [[ -z "$PEER_LABEL" ]] && PEER_LABEL="末节${peer_idx}"

            # 2. 动态提示输入公钥
            while true; do
                read_menu_choice "请输入新增末节 ${PEER_LABEL} 的公钥 (PublicKey): " peer_pub || return 0
                if [[ "$peer_pub" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
                    local _dup=0 e
                    for e in "${peer_pubs[@]}"; do [[ "$e" == "$peer_pub" ]] && _dup=1; done
                    if [[ $_dup -eq 1 ]]; then
                        echo -e "${YELLOW}该公钥已录入过，请勿重复添加。${PLAIN}"
                        continue
                    fi
                    break
                fi
                echo -e "${RED}对端公钥格式无效：WireGuard 公钥应为 44 位 Base64 字符串（以 = 结尾）。${PLAIN}"
            done

            # 3. 动态提示输入具体内网地址 AllowedIPs
            while true; do
                read_menu_choice "请输入新增末节 ${PEER_LABEL} 的WG内网地址 AllowedIPs（如 10.1.1.2/32）: " peer_allowed || return 0
                if [[ -z "$peer_allowed" ]]; then
                    echo -e "${RED}AllowedIPs 不能为空，请输入该末节的 /32 地址（如 10.1.1.2/32）。${PLAIN}"
                    continue
                fi
                if ! is_valid_wg_allowed_ips "$peer_allowed"; then
                    echo -e "${RED}格式无效：请输入合法 CIDR（如 10.1.1.2/32），多个网段可用逗号分隔。${PLAIN}"
                    continue
                fi

                if _wg_allowed_has_wide_prefix "$peer_allowed"; then
                    echo -e "${YELLOW}提示：中心节点的每条 Peer 建议只写该末节的 /32；当前掩码更宽，可能覆盖其他末节并造成路由冲突。${PLAIN}"
                    local _ack=""
                    read_menu_choice "仍要继续？[y/N]: " _ack || _ack="N"
                    case "${_ack,,}" in
                        y|yes) ;;
                        *) continue ;;
                    esac
                fi

                local _d2=0 a
                for a in "${peer_allows[@]}"; do [[ "$a" == "$peer_allowed" ]] && _d2=1; done
                if [[ $_d2 -eq 1 ]]; then
                    echo -e "${YELLOW}该 AllowedIPs 已录入过，请勿重复添加。${PLAIN}"
                    continue
                fi
                break
            done

            peer_pubs+=("$peer_pub")
            peer_allows+=("$peer_allowed")
            peer_descs+=("$PEER_LABEL")

            local more=""
            read_menu_choice "是否继续添加其他末节节点？[y/N]: " more || more="N"
            case "${more,,}" in
                y|yes) continue ;;
                *) break ;;
            esac
        done
    fi

    mkdir -p /etc/wireguard || {
        echo -e "${RED}创建 /etc/wireguard 目录失败。${PLAIN}"
        return 1
    }

    local wg_conf="/etc/wireguard/wg0.conf"
    if [[ -f "$wg_conf" ]]; then
        local wg_bak="${wg_conf}.bak.$(date +%Y%m%d%H%M%S)"
        if [[ "$wg_role" == "1" ]]; then
            if cp -a "$wg_conf" "$wg_bak" && chmod 600 "$wg_bak"; then
                echo -e "${YELLOW}已备份原 WireGuard 配置至：${wg_bak}${PLAIN}"
                _wg_prune_backups "$wg_conf" 5
            else
                echo -e "${RED}警告：备份原配置 ${wg_conf} 失败，请留意磁盘空间或权限。${PLAIN}"
            fi
        else
            # 中心节点静默备份，成功信息不输出备份路径
            if cp -a "$wg_conf" "$wg_bak" 2>/dev/null && chmod 600 "$wg_bak" 2>/dev/null; then
                _wg_prune_backups "$wg_conf" 5
            fi
        fi
    fi

    if [[ "$wg_role" == "1" ]]; then
        {
            cat <<EOF
#
#本机为"末节"
#
#----------本端配置-----------
[Interface]
Address = ${local_addr}
ListenPort = ${listen_port}
PrivateKey = ${local_priv}
#
#-----------对端 ${PEER_DESC} 配置-----------
[Peer]
PublicKey = ${peer_pub}
Endpoint = ${peer_endpoint}
AllowedIPs = ${peer_allowed}
PersistentKeepalive = 25
#
EOF
            emit_wg_nat_comment_block
        } > "$wg_conf"
        chmod 600 "$wg_conf"
        echo -e "${GREEN}已生成配置文件 ${wg_conf} 并设置权限为 600。${PLAIN}"
    else
        {
            cat <<EOF
#
#本机为"中心"
#
#----------本端配置-----------
[Interface]
Address = ${local_addr}
ListenPort = ${listen_port}
PrivateKey = ${local_priv}
EOF
            local i
            for i in "${!peer_pubs[@]}"; do
                cat <<EOF
#
#-----------对端 ${peer_descs[$i]} 配置-----------
[Peer]
PublicKey = ${peer_pubs[$i]}
AllowedIPs = ${peer_allows[$i]}
EOF
            done
            echo "#"
            emit_wg_nat_comment_block
        } > "$wg_conf"
        chmod 600 "$wg_conf"

        echo -e "${CYAN}中心服务端节点：正在开启并持久化 net.ipv4.ip_forward=1...${PLAIN}"
        mkdir -p /etc/sysctl.d
        echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-wireguard.conf
        if sysctl -p /etc/sysctl.d/99-wireguard.conf; then
            echo -e "${GREEN}IPv4 转发已持久化至 /etc/sysctl.d/99-wireguard.conf 并生效。${PLAIN}"
        else
            echo -e "${YELLOW}警告：sysctl -p /etc/sysctl.d/99-wireguard.conf 执行异常，请手动核查。${PLAIN}"
        fi
        echo -e "${GREEN}中心节点及 ${#peer_pubs[@]} 条末节peer 已配置完成${PLAIN}"
        echo -e "${CYAN}提示：若后续需要让末节节点经本机访问公网，请在 WireGuard 菜单中选择第 6 项配置 nftables NAT 伪装。${PLAIN}"
    fi
}

wg_manage_service() {
    require_root || return 1

    if [[ ! -f /etc/wireguard/wg0.conf ]]; then
        echo -e "${RED}错误：未找到 /etc/wireguard/wg0.conf，请先完成配置。${PLAIN}"
        return 1
    fi

    if ip link show wg0 >/dev/null 2>&1; then
        echo -e "${CYAN}检测到 wg0 网卡当前已启动，请选择重载方式：${PLAIN}"
        echo "  1. 无中断热重载 Peer (wg syncconf)"
        echo "  2. 完全重启网卡 (wg-quick down/up)"
        echo "  0. 跳过重载，仅确认开机自启与状态"
        local reload_choice=""
        read_menu_choice "请输入选项 [0-2]: " reload_choice || return 0

        case "$reload_choice" in
            1)
                if wg syncconf wg0 <(wg-quick strip wg0); then
                    echo -e "${GREEN}已无中断热重载 wg0 Peer 配置。${PLAIN}"
                else
                    echo -e "${RED}wg syncconf 热重载失败。${PLAIN}"
                    return 1
                fi
                ;;
            2)
                if wg-quick down wg0 && wg-quick up wg0; then
                    echo -e "${GREEN}已完全重启 wg0 网卡。${PLAIN}"
                else
                    echo -e "${RED}重启 wg0 网卡失败。${PLAIN}"
                    return 1
                fi
                ;;
            0)
                echo -e "${CYAN}已跳过重载。${PLAIN}"
                ;;
            *)
                echo -e "${RED}无效输入，操作已取消。${PLAIN}"
                return 1
                ;;
        esac
    else
        echo -e "${CYAN}检测到 wg0 未启动，正在执行 wg-quick up wg0...${PLAIN}"
        if wg-quick up wg0; then
            echo -e "${GREEN}wg0 启动成功。${PLAIN}"
        else
            echo -e "${RED}wg0 启动失败，请检查 /etc/wireguard/wg0.conf 配置。${PLAIN}"
            return 1
        fi
    fi

    if command -v systemctl >/dev/null 2>&1; then
        systemctl enable wg-quick@wg0 >/dev/null 2>&1 \
            && echo -e "${GREEN}已设置开机自启：wg-quick@wg0${PLAIN}" \
            || echo -e "${YELLOW}警告：systemctl enable wg-quick@wg0 执行异常。${PLAIN}"
    fi

    echo ""
    echo -e "${CYAN}当前 WireGuard 隧道状态 (wg show)：${PLAIN}"
    echo "----------------------------------------"
    wg show
    echo "----------------------------------------"
}

wg_view_config() {
    require_root || return 1

    local wg_conf="/etc/wireguard/wg0.conf"
    if [[ ! -f "$wg_conf" ]]; then
        echo -e "${RED}错误：配置文件 ${wg_conf} 尚未生成，请先执行 [3. 交互式一键配置/更新]。${PLAIN}"
        return 1
    fi

    if ! command -v nano >/dev/null 2>&1; then
        echo -e "${RED}错误：未检测到 nano 编辑器，请先执行 [2.2 安装常用依赖] 或手动安装 nano。${PLAIN}"
        return 1
    fi

    local pre_bak=""
    pre_bak="$(mktemp /etc/wireguard/.wg0.conf.view.XXXXXX 2>/dev/null)" || pre_bak=""
    if [[ -n "$pre_bak" ]]; then
        chmod 600 "$pre_bak" 2>/dev/null || true
        if ! cp -a "$wg_conf" "$pre_bak" 2>/dev/null; then
            rm -f "$pre_bak"
            pre_bak=""
        fi
    fi
    [[ -n "$pre_bak" ]] && trap "rm -f $(printf '%q' "$pre_bak")" INT TERM HUP EXIT

    nano "$wg_conf"
    chmod 600 "$wg_conf" 2>/dev/null || true

    if [[ -n "$pre_bak" && -f "$pre_bak" ]]; then
        if ! cmp -s "$pre_bak" "$wg_conf"; then
            local saved_bak="${wg_conf}.bak.$(date +%Y%m%d%H%M%S)"
            if cp -a "$pre_bak" "$saved_bak" && chmod 600 "$saved_bak"; then
                echo -e "${YELLOW}检测到配置已修改，编辑前原文件已备份至：${saved_bak}${PLAIN}"
                _wg_prune_backups "$wg_conf" 5
            fi
            if command -v wg-quick >/dev/null 2>&1; then
                if wg-quick strip wg0 >/dev/null 2>&1; then
                    echo -e "${GREEN}配置语法校验通过（wg-quick strip wg0）。${PLAIN}"
                else
                    echo -e "${RED}警告：检测到 ${wg_conf} 存在语法问题，请复查后再重载！${PLAIN}"
                fi
            fi
            echo -e "${CYAN}提示：如需使修改生效，请选择第 4 项 [启动 / 重载 / 设开机自启]。${PLAIN}"
        fi
        rm -f "$pre_bak"
    fi
    trap - INT TERM HUP EXIT
}

wg_configure_nat() {
    require_root || return 1

    local wg_conf="/etc/wireguard/wg0.conf"
    local nat_file="/etc/nftables.d/wg_nat.nft"
    local has_nft=0
    command -v nft >/dev/null 2>&1 && has_nft=1

    # 综合检测专属持久化文件、内核专属表及 wg0.conf 注释块，实现状态自适应“开启 / 删除”双向切换
    local has_nat_file=0 has_nat_table=0 has_nat_comment=0
    [[ -s "$nat_file" ]] && has_nat_file=1
    if (( has_nft )) && nft list table inet wg_nat >/dev/null 2>&1; then
        has_nat_table=1
    fi
    [[ -f "$wg_conf" ]] && grep -q '^#---已配置nftables NAT 伪装' "$wg_conf" && has_nat_comment=1

    # 情况 B1：仅残留 wg0.conf 注释（无实际持久化文件与内核表）-> 询问清理注释并继续配置（N02）
    if (( !has_nat_file && !has_nat_table && has_nat_comment )); then
        local stale_confirm=""
        read_menu_choice "检测到 ${wg_conf} 残留已配置 NAT 注释（当前无实际 nftables NAT 规则），是否清理注释后重新配置？[y/N]: " stale_confirm || stale_confirm="N"
        case "${stale_confirm,,}" in
            y|yes)
                sync_wg_nat_comment_block "$wg_conf"
                ;;
            *)
                echo -e "${YELLOW}已取消操作。${PLAIN}"
                return 0
                ;;
        esac
    # 情况 B2：检测到存在实际持久化文件或内核表 -> 询问并精准删除（零影响其他 nftables 规则）
    elif (( has_nat_file || has_nat_table )); then
        local del_confirm=""
        read_menu_choice "检测到当前已配置 nftables NAT 伪装，是否删除？[y/N]: " del_confirm || del_confirm="N"
        case "${del_confirm,,}" in
            y|yes) ;;
            *)
                echo -e "${YELLOW}已取消删除操作。${PLAIN}"
                return 0
                ;;
        esac

        # 1. 仅删除 WG NAT 专属持久化文件，严禁触碰目录内其他 .nft 文件或 /etc/nftables.conf
        if [[ -e "$nat_file" ]]; then
            if ! rm -f "$nat_file"; then
                echo -e "${RED}删除 ${nat_file} 失败，请检查文件权限。${PLAIN}"
                return 1
            fi
        fi

        # 2. 仅从内核精准卸载 WG 专属表 inet wg_nat，严禁执行 nft flush ruleset 或重启清空其他业务表
        if (( has_nft )) && nft list table inet wg_nat >/dev/null 2>&1; then
            if ! nft delete table inet wg_nat; then
                echo -e "${RED}从内核卸载表 inet wg_nat 失败，请手动检查 nftables 状态。${PLAIN}"
                return 1
            fi
        fi

        # 3. 同步恢复 /etc/wireguard/wg0.conf 底部 NAT 状态注释块为未配置
        if [[ -f "$wg_conf" ]]; then
            sync_wg_nat_comment_block "$wg_conf"
        fi

        echo -e "${GREEN}已成功删除 nftables NAT 伪装${PLAIN}"
        return 0
    fi

    # 情况 A：检测到当前未配置 WG 的 nftables NAT 伪装 -> 先校验 nft 可用再执行添加并持久化（N05）
    if (( !has_nft )); then
        echo -e "${YELLOW}未检测到 nft 命令，请先执行 [3.2 安装并配置 nftables 端口转发] 后再配置 NAT。${PLAIN}"
        return 1
    fi
    if [[ -f "$wg_conf" ]] && grep -qE '^#[[:space:]]*本机为.*末节' "$wg_conf"; then
        echo -e "${YELLOW}提示：检测到当前 ${wg_conf} 标注为“末节”节点，nftables NAT 伪装通常仅用于“中心”节点。${PLAIN}"
        local role_confirm=""
        read_menu_choice "是否仍要继续配置 NAT 伪装？[y/N]: " role_confirm || role_confirm="N"
        case "${role_confirm,,}" in
            y|yes) ;;
            *)
                echo -e "${YELLOW}已取消 NAT 配置。${PLAIN}"
                return 0
                ;;
        esac
    fi

    # 优先从 wg0.conf 本端 Address 推导默认 /24 网段，否则默认 10.1.1.0/24
    local default_nat_subnet="10.1.1.0/24"
    if [[ -f "$wg_conf" ]]; then
        local detected_addr=""
        detected_addr="$(awk -F'=' '/^[[:space:]]*Address[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); split($2, a, ","); print a[1]; exit}' "$wg_conf" 2>/dev/null)"
        if is_valid_ipv4_cidr "$detected_addr"; then
            local detected_ip="${detected_addr%%/*}"
            default_nat_subnet="${detected_ip%.*}.0/24"
        fi
    fi

    local wg_subnet=""
    while true; do
        read_menu_choice "请输入需要做 NAT 伪装的 WG 内网网段（默认 ${default_nat_subnet}）: " wg_subnet || return 0
        [[ -z "$wg_subnet" ]] && wg_subnet="$default_nat_subnet"
        if is_valid_ipv4_cidr "$wg_subnet"; then
            break
        fi
        echo -e "${RED}网段格式无效：请输入合法的 IPv4/掩码（例如 ${default_nat_subnet}）。${PLAIN}"
    done

    # 确保内核 IPv4 转发已开启并持久化（防止跳过第 3 项直接配置 NAT 时转发未开启）
    if [[ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null || echo 0)" != "1" ]]; then
        echo -e "${CYAN}检测到 net.ipv4.ip_forward 未开启，正在开启并持久化...${PLAIN}"
        mkdir -p /etc/sysctl.d
        echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-wireguard.conf
        if sysctl -p /etc/sysctl.d/99-wireguard.conf; then
            echo -e "${GREEN}IPv4 转发已持久化至 /etc/sysctl.d/99-wireguard.conf 并生效。${PLAIN}"
        else
            echo -e "${YELLOW}警告：IPv4 转发开启失败，NAT 伪装可能无法生效，请手动检查 sysctl 配置。${PLAIN}"
        fi
    fi

    if ! apply_nftables_rule "$nat_file" <<EOF
# Managed by debian12menu.sh - WireGuard Server NAT
table inet wg_nat
delete table inet wg_nat

table inet wg_nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        oifname != "wg0" ip saddr ${wg_subnet} masquerade
    }
}
EOF
    then
        echo -e "${RED}应用 WireGuard NAT 规则失败，请检查上方输出。${PLAIN}"
        return 1
    fi

    echo -e "${GREEN}已成功配置并持久化 WireGuard nftables NAT (${nat_file})。${PLAIN}"

    if [[ -f "$wg_conf" ]]; then
        sync_wg_nat_comment_block "$wg_conf"
    else
        echo -e "${YELLOW}提示：当前尚未生成 ${wg_conf}，NAT 规则已生效持久化；生成配置后可再次运行本项以同步注释。${PLAIN}"
    fi
}

# 4.7 WireGuard 隧道配置助手（三级子菜单）
software_wireguard() {
    while true; do
        echo ""
        echo -e "${CYAN}========================================${PLAIN}"
        echo -e "${CYAN}       4.7 WireGuard 隧道配置助手       ${PLAIN}"
        echo -e "${CYAN}========================================${PLAIN}"
        echo "  1. 安装 WireGuard"
        echo "  2. 生成一对新的公钥/私钥"
        echo "  3. 交互式一键配置/更新"
        echo "  4. 启动 / 重载 / 设开机自启"
        echo "  5. 查看 WG配置(nano /etc/wireguard/wg0.conf)"
        echo "  6. 配置 nftables NAT 伪装 (客户端经中心节点可访问公网)"
        echo "----------------------------------------"
        echo "  0. 返回上一级"
        echo -e "${CYAN}========================================${PLAIN}"
        local wg_choice=""
        read_menu_choice "请输入选项 [0-6]: " wg_choice || return 0

        case "$wg_choice" in
            1)
                run_or_preview "4.7.1 安装 WireGuard" wg_install_pkg
                pause_and_continue
                ;;
            2)
                run_or_preview "4.7.2 生成 WireGuard 公钥/私钥" wg_generate_keypair
                pause_and_continue
                ;;
            3)
                run_or_preview "4.7.3 交互式一键配置/更新" wg_configure_wg0
                pause_and_continue
                ;;
            4)
                run_or_preview "4.7.4 启动 / 重载 WireGuard 并设开机自启" wg_manage_service
                pause_and_continue
                ;;
            5)
                run_or_preview "4.7.5 查看 WG配置(nano /etc/wireguard/wg0.conf)" wg_view_config
                pause_and_continue
                ;;
            6)
                run_or_preview "4.7.6 配置 nftables NAT 伪装 (客户端经中心节点可访问公网)" wg_configure_nat
                pause_and_continue
                ;;
            0)
                return 0
                ;;
            *)
                echo -e "${RED}无效输入，请输入 0-6 之间的数字。${PLAIN}"
                ;;
        esac
    done
}

# ==============================================================================
# 二级菜单定义
# ==============================================================================

# 1. 检测类菜单
menu_check() {
    while true; do
        echo ""
        echo -e "${CYAN}========================================${PLAIN}"
        echo -e "${CYAN}           1. 检测类 菜单               ${PLAIN}"
        echo -e "${CYAN}========================================${PLAIN}"
        echo "  1. IP质量、解锁"
        echo "  2. 融合怪测试"
        echo "  3. NQ 测试"
        echo "  4. TQ 测试"
        echo "  5. 指定区域测速（默认北京）"
        echo "----------------------------------------"
        echo "  0. 返回上一级"
        echo -e "${CYAN}========================================${PLAIN}"
        local choice=""
        read_menu_choice "请输入选项 [0-5]: " choice || return 0

        case "$choice" in
            1)
                check_ip_quality
                ;;
            2)
                run_or_preview "1.2 融合怪测试" check_ecs
                pause_and_continue
                ;;
            3)
                run_or_preview "1.3 NQ 测试" check_nq
                pause_and_continue
                ;;
            4)
                run_or_preview "1.4 TQ 测试" check_tq
                pause_and_continue
                ;;
            5)
                run_or_preview "1.5 指定区域测速（默认北京）" check_beijing_speed
                pause_and_continue
                ;;
            0)
                return 0
                ;;
            *)
                echo -e "${RED}无效输入，请输入 0-5 之间的数字。${PLAIN}"
                ;;
        esac
    done
}

# 2. 配置类菜单
menu_config() {
    while true; do
        echo ""
        echo -e "${CYAN}========================================${PLAIN}"
        echo -e "${CYAN}           2. 配置类 菜单               ${PLAIN}"
        echo -e "${CYAN}========================================${PLAIN}"
        echo "  1. 修改系统名称"
        echo "  2. 安装常用依赖"
        echo "  3. 修改 SSH 端口"
        echo "  4. 修改 SSH 登陆方式（密码/密钥）"
        echo "  5. 设定定时重启"
        echo "  6. 修改系统时区（CST, +8）"
        echo "----------------------------------------"
        echo "  0. 返回主菜单"
        echo -e "${CYAN}========================================${PLAIN}"
        local choice=""
        read_menu_choice "请输入选项 [0-6]: " choice || return 0

        case "$choice" in
            1)
                run_or_preview "2.1 修改系统名称" config_change_hostname
                pause_and_continue
                ;;
            2)
                run_or_preview "2.2 安装常用依赖" config_install_deps
                pause_and_continue
                ;;
            3)
                run_or_preview "2.3 修改 SSH 端口" config_change_ssh_port
                pause_and_continue
                ;;
            4)
                run_or_preview "2.4 修改 SSH 登陆方式（密码/密钥）" config_toggle_ssh_auth
                pause_and_continue
                ;;
            5)
                run_or_preview "2.5 设定定时重启" config_scheduled_reboot
                pause_and_continue
                ;;
            6)
                run_or_preview "2.6 修改系统时区（CST, +8）" config_set_timezone
                pause_and_continue
                ;;
            0)
                return 0
                ;;
            *)
                echo -e "${RED}无效输入，请输入 0-6 之间的数字。${PLAIN}"
                ;;
        esac
    done
}

# 3. 系统类菜单
menu_system() {
    while true; do
        echo ""
        echo -e "${CYAN}========================================${PLAIN}"
        echo -e "${CYAN}           3. 系统类 菜单               ${PLAIN}"
        echo -e "${CYAN}========================================${PLAIN}"
        echo "  1. Debian 漏洞修补与系统升级"
        echo "  2. 安装并配置 nftables 端口转发"
        echo "  3. 查看系统状态（只读）"
        echo "----------------------------------------"
        echo "  0. 返回上一级"
        echo -e "${CYAN}========================================${PLAIN}"
        local choice=""
        read_menu_choice "请输入选项 [0-3]: " choice || return 0

        case "$choice" in
            1)
                run_or_preview "3.1 Debian 漏洞修补与系统升级" system_patch_and_upgrade
                pause_and_continue
                ;;
            2)
                run_or_preview "3.2 安装并配置 nftables 端口转发" system_nftables_forward
                pause_and_continue
                ;;
            3)
                run_or_preview "3.3 查看系统状态" system_show_status
                pause_and_continue
                ;;
            0)
                return 0
                ;;
            *)
                echo -e "${RED}无效输入，请输入 0-3 之间的数字。${PLAIN}"
                ;;
        esac
    done
}

# 4. 常用软件类菜单
menu_software() {
    while true; do
        echo ""
        echo -e "${CYAN}========================================${PLAIN}"
        echo -e "${CYAN}         4. 常用软件类 菜单             ${PLAIN}"
        echo -e "${CYAN}========================================${PLAIN}"
        echo "  1. Realm 转发"
        echo "  2. Sing-box"
        echo "  3. 3x-ui 安装"
        echo "  4. 3x-ui 修改监听 IP"
        echo "  5. IP 净化 - 中枢"
        echo "  6. IP 净化 - 节点"
        echo "  7. WireGuard 隧道"
        echo "----------------------------------------"
        echo "  0. 返回上一级"
        echo -e "${CYAN}========================================${PLAIN}"
        local choice=""
        read_menu_choice "请输入选项 [0-7]: " choice || return 0

        case "$choice" in
            1)
                run_or_preview "4.1 Realm 转发" software_realm
                pause_and_continue
                ;;
            2)
                run_or_preview "4.2 Sing-box" software_singbox
                pause_and_continue
                ;;
            3)
                run_or_preview "4.3 3x-ui 安装 (v3.10.2)" software_3xui_install
                pause_and_continue
                ;;
            4)
                run_or_preview "4.4 3x-ui 修改监听 IP" software_3xui_listen_ip
                pause_and_continue
                ;;
            5)
                run_or_preview "4.5 IP 净化 - 中枢" software_ip_purify_hub
                pause_and_continue
                ;;
            6)
                run_or_preview "4.6 IP 净化 - 节点" software_ip_purify_node
                pause_and_continue
                ;;
            7)
                software_wireguard
                ;;
            0)
                return 0
                ;;
            *)
                echo -e "${RED}无效输入，请输入 0-7 之间的数字。${PLAIN}"
                ;;
        esac
    done
}

# ==============================================================================
# 主菜单
# ==============================================================================
main_menu() {
    local system_label="Debian${DEBIAN_VERSION:+ $DEBIAN_VERSION}"
    local mode_tag=""
    [[ "$PREVIEW_MODE" -eq 1 ]] && mode_tag=" [预览模式]"

    while true; do
        echo ""
        echo -e "${GREEN}========================================${PLAIN}"
        echo -e "${GREEN}  ${system_label} VPS 运维管理菜单 (${SCRIPT_VERSION})${mode_tag}${PLAIN}"
        echo -e "${GREEN}========================================${PLAIN}"
        echo "  1. 检测类"
        echo "  2. 配置类"
        echo "  3. 系统类"
        echo "  4. 常用软件类"
        echo "----------------------------------------"
        echo "  9. 更新本菜单脚本到最新版"
        echo "  0. 退出脚本"
        echo -e "${GREEN}========================================${PLAIN}"
        local choice=""
        read_menu_choice "请输入选项 [0-4, 9]: " choice || exit 0

        case "$choice" in
            1)
                menu_check
                ;;
            2)
                menu_config
                ;;
            3)
                menu_system
                ;;
            4)
                menu_software
                ;;
            9)
                run_or_preview "9. 更新本菜单脚本到最新版" update_self
                pause_and_continue
                ;;
            0)
                echo -e "${YELLOW}已退出 Debian VPS 运维管理菜单。${PLAIN}"
                exit 0
                ;;
            *)
                echo -e "${RED}无效输入，请输入 0-4 或 9。${PLAIN}"
                ;;
        esac
    done
}

# ==============================================================================
# 脚本入口
# ==============================================================================
main() {
    init_runtime_mode "$@"
    install_shortcut || return 1
    main_menu
}

if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
