#!/bin/bash
# =============================================================================
# logops · M5 一键部署脚本（deploy.sh）
#
#   文件    : logops/deploy.sh
#   分支    : dev-p2
#   用法    : ./deploy.sh [--help]
#   退出码  : 0 成功 / 打印帮助
#             1 运行时异常（缺少 .env、变量缺失、构建/启动/健康/分析失败）
#             2 参数错误（未知选项）
#
#   流程    : 定位项目根 → 检查 .env → 读取配置 → 构建镜像 → 启动容器
#             → 等待 web 健康（≤60s）→ 生成首份报告 → 打印访问地址
#   回滚    : 启动之后任一步失败，自动 docker compose down 清理，
#             但绝不删除 out/ 与 data/logs（数据在宿主机，见设计取舍）
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# 常量：全部来自冻结接口，不写死端口与密码
# ---------------------------------------------------------------------------
ENV_FILE=".env"
COMPOSE_FILE="compose.yml"
SERVICE_NAME="web"
HEALTH_TIMEOUT=60
POLL_INTERVAL=2

# 运行期状态
PROJECT_ROOT=""
WEB_PORT=""
LOG_FILE=""
OUT_DIR=""
STARTED=0     # 已执行 compose up（之后失败需要回滚）
SUCCESS=0     # 全流程成功（成功则不回滚）

# ---------------------------------------------------------------------------
# 日志
# ---------------------------------------------------------------------------
timestamp() {
  printf '%(%Y-%m-%d %H:%M:%S)T' -1
}

log_info() {
  local t
  t="$(timestamp)"
  printf '[%s] [INFO ] %s\n' "$t" "$*"
}

log_warn() {
  local t
  t="$(timestamp)"
  printf '[%s] [WARN ] %s\n' "$t" "$*" >&2
}

log_error() {
  local t
  t="$(timestamp)"
  printf '[%s] [ERROR] %s\n' "$t" "$*" >&2
}

# ---------------------------------------------------------------------------
# 用法
# ---------------------------------------------------------------------------
usage() {
  # 只用内建 read + printf，不依赖外部 cat：PATH 被裁掉时 --help 也能正常输出
  local line

  while IFS= read -r line; do
    printf '%s\n' "$line"
  done <<'EOF'
用法: ./deploy.sh [选项]

说明:
  一键部署 logops：构建镜像 → 启动容器 → 等待 web 健康 → 生成首份报告
  → 打印访问地址。执行前需先在项目根目录运行 ./init.sh 生成 .env。
  启动之后任一步失败会自动回滚（docker compose down），
  但不会删除 out/ 与 data/logs。

选项:
  --help    显示本帮助并退出

退出码:
  0  成功（含打印帮助）
  1  运行时异常（缺少 .env、配置缺失、构建/启动/健康检查/分析失败）
  2  参数错误（未知选项）

示例:
  ./deploy.sh
  ./deploy.sh --help
EOF
}

# ---------------------------------------------------------------------------
# 参数解析
# ---------------------------------------------------------------------------
parse_args() {
  local arg

  while [ "$#" -gt 0 ]; do
    arg="$1"
    shift

    case "$arg" in
      --help)
        usage
        exit 0
        ;;
      *)
        log_error "未知参数：$arg"
        usage >&2
        exit 2
        ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# 定位项目根目录（纯 Bash，不依赖 dirname）
# ---------------------------------------------------------------------------
resolve_project_root() {
  local script_path
  local script_dir

  script_path="${BASH_SOURCE[0]}"

  case "$script_path" in
    */*) script_dir="${script_path%/*}" ;;
    *)   script_dir="." ;;
  esac
  if [ -z "$script_dir" ]; then
    script_dir="/"
  fi

  if ! script_dir="$(cd "$script_dir" >/dev/null 2>&1 && pwd -P)"; then
    log_error "无法定位脚本所在目录：$script_path"
    exit 1
  fi

  if ! cd "$script_dir" >/dev/null 2>&1; then
    log_error "无法进入项目根目录：$script_dir"
    exit 1
  fi

  PROJECT_ROOT="$script_dir"
}

# ---------------------------------------------------------------------------
# 从 .env 读取变量（纯 Bash，不 source；兼容 CRLF、空白与成对引号）
# ---------------------------------------------------------------------------
read_env_value() {
  local key="$1"
  local line
  local rest
  local value
  local first_char
  local last_char

  [ -f "$ENV_FILE" ] || return 1

  while IFS= read -r line || [ -n "$line" ]; do
    # 兼容 Windows CRLF，并去除行首空白。
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"

    case "$line" in
      ''|\#*)
        continue
        ;;
      "$key"*)
        rest="${line#"$key"}"
        rest="${rest#"${rest%%[![:space:]]*}"}"
        case "$rest" in
          =*) value="${rest#=}" ;;
          *)  continue ;;
        esac
        ;;
      *)
        continue
        ;;
    esac

    # 去除等号后及值尾部的空白。
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"

    # 只移除成对引号；不执行变量替换或命令替换。
    if [ "${#value}" -ge 2 ]; then
      first_char="${value:0:1}"
      last_char="${value: -1}"
      if { [ "$first_char" = '"' ] && [ "$last_char" = '"' ]; } \
        || { [ "$first_char" = "'" ] && [ "$last_char" = "'" ]; }; then
        value="${value:1:${#value}-2}"
      fi
    fi

    printf '%s' "$value"
    return 0
  done < "$ENV_FILE"

  return 1
}

# ---------------------------------------------------------------------------
# 读取并校验配置
# ---------------------------------------------------------------------------
load_config() {
  WEB_PORT="$(read_env_value WEB_PORT || true)"
  LOG_FILE="$(read_env_value LOG_FILE || true)"
  OUT_DIR="$(read_env_value OUT_DIR || true)"

  if [ -z "$WEB_PORT" ]; then
    log_error "$ENV_FILE 中缺少 WEB_PORT，请检查配置或重新运行 ./init.sh --force"
    exit 1
  fi

  case "$WEB_PORT" in
    *[!0-9]*)
      log_error "WEB_PORT 非法：'$WEB_PORT'，应为 1-65535 的整数（见 $ENV_FILE）"
      exit 1
      ;;
  esac

  # 去掉前导零，再检查长度，避免超长数字进入整数比较。
  local port_value
  port_value="${WEB_PORT#"${WEB_PORT%%[!0]*}"}"
  if [ -z "$port_value" ]; then
    port_value=0
  fi

  if [ "${#port_value}" -gt 5 ] || [ "$port_value" -lt 1 ] || [ "$port_value" -gt 65535 ]; then
    log_error "WEB_PORT 超出范围：$WEB_PORT，应为 1-65535（见 $ENV_FILE）"
    exit 1
  fi

  if [ -z "$LOG_FILE" ]; then
    log_error "$ENV_FILE 中缺少 LOG_FILE，请检查配置或重新运行 ./init.sh --force"
    exit 1
  fi

  if [ -z "$OUT_DIR" ]; then
    log_error "$ENV_FILE 中缺少 OUT_DIR，请检查配置或重新运行 ./init.sh --force"
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# 前置检查：命令、编排文件、分析脚本
# ---------------------------------------------------------------------------
preflight() {
  local tool

  for tool in docker awk grep; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      log_error "缺少必备命令：$tool"
      exit 1
    fi
  done

  if ! docker compose version >/dev/null 2>&1; then
    log_error "缺少必备命令：docker compose（Docker Compose v2 插件）"
    exit 1
  fi

  if [ ! -f "$COMPOSE_FILE" ]; then
    log_error "未找到编排文件 $COMPOSE_FILE"
    exit 1
  fi

  if [ ! -x "./analyze.sh" ]; then
    log_error "未找到可执行的分析脚本 ./analyze.sh（或缺少执行权限）"
    exit 1
  fi

  if [ ! -f "$LOG_FILE" ]; then
    log_error "日志文件不存在：$LOG_FILE（请确认 $ENV_FILE 的 LOG_FILE，或先放入日志）"
    exit 1
  fi

  if [ ! -d "$OUT_DIR" ]; then
    log_warn "输出目录不存在，创建：$OUT_DIR"
    if ! mkdir -p "$OUT_DIR" 2>/dev/null; then
      log_error "无法创建输出目录：$OUT_DIR"
      exit 1
    fi
  fi
}

# ---------------------------------------------------------------------------
# 等待 web 变 healthy（最长 60 秒）
# ---------------------------------------------------------------------------
wait_healthy() {
  local deadline=$((SECONDS + HEALTH_TIMEOUT))
  local cid
  local status

  while [ "$SECONDS" -lt "$deadline" ]; do
    cid="$(docker compose -f "$COMPOSE_FILE" ps -q "$SERVICE_NAME" 2>/dev/null || true)"
    if [ -n "$cid" ]; then
      status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cid" 2>/dev/null || true)"
      case "$status" in
        healthy)
          return 0
          ;;
        none)
          log_error "服务 $SERVICE_NAME 未配置 healthcheck，无法判定健康状态"
          return 1
          ;;
        unhealthy)
          log_error "服务 $SERVICE_NAME 状态为 unhealthy"
          return 1
          ;;
      esac
    fi
    sleep "$POLL_INTERVAL"
  done

  log_error "等待 $SERVICE_NAME 变 healthy 超时（${HEALTH_TIMEOUT} 秒）"
  return 1
}

# ---------------------------------------------------------------------------
# 回滚：只停容器与网络，不删 out/ 与 data/logs
# ---------------------------------------------------------------------------
rollback() {
  log_warn "开始回滚：停止并清理本次启动的容器（保留 out/ 与 data/logs）"

  if ! docker compose -f "$COMPOSE_FILE" down >/dev/null 2>&1; then
    log_error "回滚命令执行失败，请手动执行：docker compose -f $COMPOSE_FILE down"
    return 1
  fi

  log_warn "回滚完成：容器已清理，数据目录未改动"
  return 0
}

# ---------------------------------------------------------------------------
# 退出钩子：失败且已启动过容器时自动回滚
# ---------------------------------------------------------------------------
on_exit() {
  local rc=$?

  if [ "$rc" -ne 0 ] && [ "$STARTED" -eq 1 ] && [ "$SUCCESS" -ne 1 ]; then
    rollback || true
  fi

  exit "$rc"
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
main() {
  trap on_exit EXIT

  parse_args "$@"
  resolve_project_root

  log_info "logops 一键部署开始"
  log_info "项目根目录：$PROJECT_ROOT"

  if [ ! -f "$ENV_FILE" ]; then
    log_error "未找到 $ENV_FILE，请先运行 init.sh"
    exit 1
  fi

  load_config
  log_info "配置读取完成：WEB_PORT=$WEB_PORT，LOG_FILE=$LOG_FILE，OUT_DIR=$OUT_DIR"

  preflight

  log_info "步骤 1/4 构建镜像 ..."
  if ! docker compose -f "$COMPOSE_FILE" build; then
    log_error "镜像构建失败，请检查 Dockerfile 与基础镜像是否可用"
    exit 1
  fi
  log_info "镜像构建完成"

  log_info "步骤 2/4 启动容器 ..."
  STARTED=1
  if ! docker compose -f "$COMPOSE_FILE" up -d; then
    log_error "容器启动失败（常见原因：端口 $WEB_PORT 被占用）"
    exit 1
  fi

  log_info "步骤 3/4 等待 $SERVICE_NAME 变 healthy（上限 ${HEALTH_TIMEOUT} 秒）..."
  if ! wait_healthy; then
    exit 1
  fi
  log_info "服务已就绪：$SERVICE_NAME = healthy"

  log_info "步骤 4/4 生成首份报告 ..."
  if ! ./analyze.sh --log "$LOG_FILE" --out "$OUT_DIR"; then
    log_error "首份报告生成失败（./analyze.sh 返回非零）"
    exit 1
  fi

  SUCCESS=1

  log_info "部署完成，访问地址如下："
  log_info "  首页    : http://localhost:${WEB_PORT}/"
  log_info "  报告    : http://localhost:${WEB_PORT}/report/report.md"
  log_info "  本地文件: ${OUT_DIR}/report.md"
}

main "$@"
