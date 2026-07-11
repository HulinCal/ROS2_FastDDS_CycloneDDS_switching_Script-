#!/usr/bin/env bash
# ============================================================================
# switch_dds.sh - 一键切换 ROS2 Fast DDS / Cyclone DDS 环境
#
# 用法:
#   ./switch_dds.sh check     # 前置准备: 校验 rmw 依赖包安装状态
#   ./switch_dds.sh fast      # 切换到 Fast DDS (rmw_fastrtps_cpp)
#   ./switch_dds.sh cyclone   # 切换到 Cyclone DDS (rmw_cyclonedds_cpp)
#   ./switch_dds.sh status    # 查看当前生效的 RMW 实现
#   ./switch_dds.sh verify    # 验证环节: 启动测试节点, 确认通信发现
#   ./switch_dds.sh           # 显示帮助
#
# 说明:
#   - 切换时会自动修改 ~/.bashrc 中的 RMW_IMPLEMENTATION 配置项
#   - 切换后自动执行 ros2 doctor 校验环境有效性
#   - 推荐使用 source 方式执行, 可使当前终端立即生效:
#       source ./switch_dds.sh fast
# ============================================================================

set -euo pipefail

# ------------------------- 颜色与日志输出 ----------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

log_info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
log_step()  { echo -e "\n${BLUE}========== $* ==========${NC}"; }

# ------------------------- 环境检测 --------------------------------------
# 检测脚本是被 source 还是直接执行 (被 source 时可在当前终端导出变量)
(return 0 2>/dev/null) && IS_SOURCED=1 || IS_SOURCED=0

ROS_DISTRO_VAR="${ROS_DISTRO:-}"
if [[ -z "$ROS_DISTRO_VAR" ]]; then
    # 尝试从 /opt/ros 推断
    if [[ -d /opt/ros ]]; then
        ROS_DISTRO_VAR="$(ls /opt/ros | head -n1)"
    fi
fi

ROS_SETUP_FILE="/opt/ros/${ROS_DISTRO_VAR}/setup.bash"
BASHRC_FILE="${HOME}/.bashrc"

# 目标 RMW 实现常量
RMW_FAST="rmw_fastrtps_cpp"
RMW_CYCLONE="rmw_cyclonedds_cpp"

# ------------------------- 功能函数 --------------------------------------
# 加载 ROS2 环境 (脚本内部使用, 不影响调用者原环境除非被 source)
load_ros_env() {
    if [[ -f "$ROS_SETUP_FILE" ]]; then
        # ROS2 setup.bash 会引用未定义变量 (如 AMENT_TRACE_SETUP_FILES),
        # 需临时关闭 set -u (nounset) 以避免报错
        set +u
        # shellcheck disable=SC1090
        source "$ROS_SETUP_FILE"
        set -u
    else
        log_error "未找到 ROS2 setup 文件: $ROS_SETUP_FILE"
        log_error "请确认 ROS2 已正确安装, 或手动 source 后重试"
        exit 1
    fi
}

# 前置准备: 校验 rmw 依赖包安装状态
check_dependencies() {
    log_step "前置准备: 校验 rmw 依赖包安装状态"

    if ! command -v apt &>/dev/null; then
        log_error "未找到 apt 命令, 仅支持 Debian/Ubuntu 系统"
        exit 1
    fi

    log_info "执行: apt list --installed | grep rmw"
    echo -e "${CYAN}----------------------------------------${NC}"
    apt list --installed 2>/dev/null | grep -i rmw || true
    echo -e "${CYAN}----------------------------------------${NC}"

    local missing=0
    # 校验 fastrtps
    if apt list --installed 2>/dev/null | grep -q "ros-${ROS_DISTRO_VAR}-rmw-fastrtps-cpp"; then
        log_info "${GREEN}✓${NC} rmw_fastrtps_cpp 已安装"
    else
        log_error "${RED}✗${NC} rmw_fastrtps_cpp 未安装"
        missing=1
    fi

    # 校验 cyclonedds
    if apt list --installed 2>/dev/null | grep -q "ros-${ROS_DISTRO_VAR}-rmw-cyclonedds-cpp"; then
        log_info "${GREEN}✓${NC} rmw_cyclonedds_cpp 已安装"
    else
        log_error "${RED}✗${NC} rmw_cyclonedds_cpp 未安装"
        missing=1
    fi

    # 校验 .so 库文件是否存在
    echo
    log_info "校验 RMW 动态库文件:"
    for lib in "librmw_fastrtps_cpp.so" "librmw_cyclonedds_cpp.so"; do
        local libpath="/opt/ros/${ROS_DISTRO_VAR}/lib/${lib}"
        if [[ -f "$libpath" ]]; then
            log_info "  ${GREEN}✓${NC} ${libpath}"
        else
            log_error "  ${RED}✗${NC} 缺失: ${libpath}"
            missing=1
        fi
    done

    if [[ $missing -ne 0 ]]; then
        echo
        log_error "存在缺失的依赖包, 请执行以下命令安装:"
        echo -e "  ${CYAN}sudo apt update && sudo apt install ros-${ROS_DISTRO_VAR}-rmw-fastrtps-cpp ros-${ROS_DISTRO_VAR}-rmw-cyclonedds-cpp${NC}"
        exit 1
    fi

    echo
    log_info "${GREEN}所有 rmw 依赖包校验通过${NC}"
}

# 修改 ~/.bashrc 中的 RMW_IMPLEMENTATION 配置项
# 用法: update_bashrc_rmw <target_rmw>
update_bashrc_rmw() {
    local target_rmw="$1"

    if [[ ! -f "$BASHRC_FILE" ]]; then
        log_warn "~/.bashrc 不存在, 将新建"
        touch "$BASHRC_FILE"
    fi

    # 备份
    local backup="${BASHRC_FILE}.dds_bak"
    cp "$BASHRC_FILE" "$backup"
    log_info "已备份 ~/.bashrc 至 ${backup}"

    # 删除由本脚本管理的旧配置块 (含标记注释与 export 行)
    # 匹配 "# >>> DDS switcher managed" 到 "# <<< DDS switcher managed <<<" 之间的所有行
    sed -i '/# >>> DDS switcher managed/,/# <<< DDS switcher managed <<</d' "$BASHRC_FILE"

    # 同时清理可能残留的孤立 RMW_IMPLEMENTATION 导出行
    sed -i '/^[[:space:]]*export[[:space:]]\+RMW_IMPLEMENTATION=/d' "$BASHRC_FILE"

    # 确保 ROS2 setup 被 source (若未配置则追加)
    if ! grep -q "source ${ROS_SETUP_FILE}" "$BASHRC_FILE"; then
        echo "" >> "$BASHRC_FILE"
        echo "# ROS2 environment setup" >> "$BASHRC_FILE"
        echo "source ${ROS_SETUP_FILE}" >> "$BASHRC_FILE"
    fi

    # 追加新的 RMW 配置, 带标记注释便于识别与后续清理
    {
        echo ""
        echo "# >>> DDS switcher managed (switch_dds.sh) >>>"
        echo "# 当前 DDS 实现: ${target_rmw}"
        echo "export RMW_IMPLEMENTATION=${target_rmw}"
        echo "# <<< DDS switcher managed <<<"
    } >> "$BASHRC_FILE"

    log_info "已更新 ~/.bashrc: export RMW_IMPLEMENTATION=${target_rmw}"
}

# 执行 ros2 doctor 校验环境有效性
run_ros2_doctor() {
    log_step "执行 ros2 doctor 校验环境有效性"

    if ! command -v ros2 &>/dev/null; then
        log_error "未找到 ros2 命令, 请确认 ROS2 环境已加载"
        exit 1
    fi

    log_info "运行 ros2 doctor --report (可能需要数秒)..."
    echo -e "${CYAN}----------------------------------------${NC}"
    # ros2 doctor 在某些版本返回非零退出码, 此处不因警告中断
    ros2 doctor --report 2>&1 | grep -iE "rmw|dds|distribution|platform" || true
    echo -e "${CYAN}----------------------------------------${NC}"

    # 单独执行 ros2 doctor 综合检查
    log_info "运行 ros2 doctor 综合检查..."
    if ros2 doctor 2>&1; then
        log_info "${GREEN}ros2 doctor 检查完成${NC}"
    else
        log_warn "ros2 doctor 报告了一些警告 (通常不影响基本通信)"
    fi
}

# 切换 DDS 实现
# 用法: switch_to <target_rmw>
switch_to() {
    local target_rmw="$1"
    local label=""
    case "$target_rmw" in
        "$RMW_FAST")    label="Fast DDS (rmw_fastrtps_cpp)" ;;
        "$RMW_CYCLONE") label="Cyclone DDS (rmw_cyclonedds_cpp)" ;;
        *) log_error "未知的 RMW 实现: $target_rmw"; exit 1 ;;
    esac

    log_step "切换 DDS 实现 -> ${label}"

    # 1. 前置校验
    check_dependencies

    # 2. 修改 ~/.bashrc
    update_bashrc_rmw "$target_rmw"

    # 3. 在当前 shell 立即生效 (脚本内部)
    export RMW_IMPLEMENTATION="$target_rmw"
    load_ros_env
    export RMW_IMPLEMENTATION="$target_rmw"  # source setup 后再次确保

    log_info "当前终端已导出: RMW_IMPLEMENTATION=${target_rmw}"

    # 若脚本是被直接执行 (非 source), 提示用户
    if [[ "$IS_SOURCED" -eq 0 ]]; then
        local cmd_hint
        case "$target_rmw" in
            "$RMW_FAST")    cmd_hint="fast" ;;
            "$RMW_CYCLONE") cmd_hint="cyclone" ;;
            *)              cmd_hint="$target_rmw" ;;
        esac
        echo
        log_warn "脚本以普通方式执行, 当前终端变量未改变。"
        log_info "为使当前终端立即生效, 请执行:"
        echo -e "  ${CYAN}source ~/.bashrc${NC}"
        echo -e "  或使用 source 方式运行脚本: ${CYAN}source ./switch_dds.sh ${cmd_hint}${NC}"
        echo
        log_info "新开的终端将自动生效。"
        # 即便如此, 脚本内部仍继续用新值运行 ros2 doctor
    fi

    # 4. ros2 doctor 校验
    run_ros2_doctor

    # 5. 输出当前生效的 RMW 实现名称
    log_step "切换完成 - 当前生效的 RMW 实现"
    echo -e "  RMW_IMPLEMENTATION = ${GREEN}${RMW_IMPLEMENTATION}${NC}"
    if [[ "$RMW_IMPLEMENTATION" == "$RMW_FAST" ]]; then
        echo -e "  DDS 类型           = ${GREEN}Fast DDS (eProsima)${NC}"
    elif [[ "$RMW_IMPLEMENTATION" == "$RMW_CYCLONE" ]]; then
        echo -e "  DDS 类型           = ${GREEN}Cyclone DDS (Eclipse)${NC}"
    fi
}

# 查看当前状态
show_status() {
    log_step "当前 DDS / RMW 实现状态"

    load_ros_env

    echo -e "  ROS_DISTRO          = ${GREEN}${ROS_DISTRO_VAR}${NC}"
    echo -e "  RMW_IMPLEMENTATION  = ${GREEN}${RMW_IMPLEMENTATION:-<未设置>}${NC}"

    # 从 .bashrc 读取配置
    local bashrc_rmw
    bashrc_rmw=$(grep -E "^[[:space:]]*export[[:space:]]+RMW_IMPLEMENTATION=" "$BASHRC_FILE" 2>/dev/null \
                 | tail -n1 | sed -E 's/.*RMW_IMPLEMENTATION=([^[:space:]]+).*/\1/' || true)
    echo -e "  ~/.bashrc 配置      = ${GREEN}${bashrc_rmw:-<未配置>}${NC}"

    if [[ "${RMW_IMPLEMENTATION:-}" == "$RMW_FAST" ]]; then
        echo -e "  当前 DDS 类型       = ${GREEN}Fast DDS (eProsima)${NC}"
    elif [[ "${RMW_IMPLEMENTATION:-}" == "$RMW_CYCLONE" ]]; then
        echo -e "  当前 DDS 类型       = ${GREEN}Cyclone DDS (Eclipse)${NC}"
    else
        echo -e "  当前 DDS 类型       = ${YELLOW}<未知或默认>${NC}"
    fi
}

# 验证环节: 启动测试节点, 通过 ros2 topic list 确认节点发现通信
verify_communication() {
    log_step "验证环节: 启动测试节点确认通信发现"

    load_ros_env

    # 从 ~/.bashrc 读取已配置的 RMW 实现 (脚本以非 source 方式运行时,
    # 当前终端的环境变量可能尚未更新, 应以 bashrc 中的配置为准)
    local bashrc_rmw=""
    if [[ -f "$BASHRC_FILE" ]]; then
        bashrc_rmw=$(grep -E "^[[:space:]]*export[[:space:]]+RMW_IMPLEMENTATION=" "$BASHRC_FILE" 2>/dev/null \
                     | tail -n1 | sed -E 's/.*RMW_IMPLEMENTATION=([^[:space:]]+).*/\1/' \
                     | tr -d '"' || true)
    fi
    if [[ -n "$bashrc_rmw" ]]; then
        export RMW_IMPLEMENTATION="$bashrc_rmw"
        log_info "从 ~/.bashrc 加载 RMW 实现: ${bashrc_rmw}"
    fi

    echo -e "  当前 RMW_IMPLEMENTATION = ${GREEN}${RMW_IMPLEMENTATION:-<未设置>}${NC}"
    echo

    if ! command -v ros2 &>/dev/null; then
        log_error "未找到 ros2 命令"
        exit 1
    fi

    # 检查 demo_nodes_cpp 是否安装 (避免 pipefail 误判)
    local pkg_list
    pkg_list=$(ros2 pkg list 2>/dev/null || true)
    if ! echo "$pkg_list" | grep -q "^demo_nodes_cpp$"; then
        log_error "未找到 demo_nodes_cpp 包, 请安装: sudo apt install ros-${ROS_DISTRO_VAR}-demo-nodes-cpp"
        exit 1
    fi
    log_info "demo_nodes_cpp 包已就绪"

    log_info "启动 talker 测试节点 (后台)..."
    local talker_log
    talker_log=$(mktemp /tmp/dds_talker.XXXXXX.log)
    # 使用 setsid 在独立进程组中运行, 便于后续整组清理
    setsid ros2 run demo_nodes_cpp talker > "$talker_log" 2>&1 &
    local talker_pid=$!
    log_info "talker PID=${talker_pid}, 日志=${talker_log}"

    # 等待 talker 启动并发布消息
    log_info "等待 talker 节点就绪 (3秒)..."
    sleep 3

    log_step "执行 ros2 topic list 确认节点可正常发现通信"
    echo -e "${CYAN}----------------------------------------${NC}"
    local topic_output
    topic_output=$(ros2 topic list 2>&1 || true)
    echo "$topic_output"
    echo -e "${CYAN}----------------------------------------${NC}"
    if echo "$topic_output" | grep -q "/chatter"; then
        log_info "${GREEN}✓ 成功发现 /chatter 话题, 节点通信正常${NC}"
    else
        log_warn "未发现 /chatter 话题, 可能节点尚未发布或通信异常"
        log_info "talker 日志摘要:"
        tail -n5 "$talker_log" 2>/dev/null || true
    fi

    # 额外: 列出活跃节点
    log_step "执行 ros2 node list 确认节点发现"
    echo -e "${CYAN}----------------------------------------${NC}"
    ros2 node list 2>&1 || true
    echo -e "${CYAN}----------------------------------------${NC}"

    # 尝试接收一条 chatter 消息以确认数据通信
    log_step "尝试接收一条 /chatter 消息 (超时5秒)"
    echo -e "${CYAN}----------------------------------------${NC}"
    timeout 5 ros2 topic echo /chatter --once 2>&1 || log_warn "未能在超时内接收到消息"
    echo -e "${CYAN}----------------------------------------${NC}"

    # 清理 talker 进程 (整组杀掉, 含 ros2 run 父进程与 talker 子进程)
    log_info "停止 talker 测试节点 (PID=${talker_pid})..."
    kill -- -"$talker_pid" 2>/dev/null || kill "$talker_pid" 2>/dev/null || true
    wait "$talker_pid" 2>/dev/null || true
    # 兜底: 确保杀掉残留的 talker 可执行子进程
    pkill -9 -f "/opt/ros/${ROS_DISTRO_VAR}/lib/demo_nodes_cpp/talker" 2>/dev/null || true

    echo
    log_info "${GREEN}验证环节完成${NC}"
    echo -e "  当前生效 RMW 实现: ${GREEN}${RMW_IMPLEMENTATION:-<未设置>}${NC}"
}

# 显示帮助
show_help() {
    cat <<EOF
${BLUE}switch_dds.sh${NC} - 一键切换 ROS2 Fast DDS / Cyclone DDS 环境

${CYAN}用法:${NC}
  ./switch_dds.sh check     # 前置准备: 校验 rmw 依赖包安装状态
  ./switch_dds.sh fast      # 切换到 Fast DDS (rmw_fastrtps_cpp)
  ./switch_dds.sh cyclone   # 切换到 Cyclone DDS (rmw_cyclonedds_cpp)
  ./switch_dds.sh status    # 查看当前生效的 RMW 实现
  ./switch_dds.sh verify    # 验证: 启动测试节点, 确认通信发现
  ./switch_dds.sh help      # 显示此帮助

${CYAN}推荐用法 (使当前终端立即生效):${NC}
  source ./switch_dds.sh fast
  source ./switch_dds.sh cyclone

${CYAN}说明:${NC}
  - 切换时自动修改 ~/.bashrc 中的 RMW_IMPLEMENTATION 配置项
  - 切换后自动执行 ros2 doctor 校验环境有效性
  - 新开终端将自动加载新配置
EOF
}

# ------------------------- 主入口 --------------------------------------
main() {
    local cmd="${1:-help}"
    case "$cmd" in
        check)
            check_dependencies
            ;;
        fast|fastrtps)
            switch_to "$RMW_FAST"
            ;;
        cyclone|cyclonedds)
            switch_to "$RMW_CYCLONE"
            ;;
        status)
            show_status
            ;;
        verify)
            verify_communication
            ;;
        help|-h|--help)
            show_help
            ;;
        *)
            log_error "未知命令: $cmd"
            show_help
            exit 1
            ;;
    esac
}

main "$@"
