#!/bin/bash
# =============================================================================
# logops · M1 环境初始化脚本（init.sh）
#
#   文件    : logops/init.sh
#   分支    : dev-p2
#   用法    : ./init.sh [--force] [--help]
#   退出码  : 0 成功 / .env 已存在安全跳过 / 打印帮助
#             1 运行时异常（缺少必备命令、建目录失败、模板缺失）
#             2 参数错误（未知选项）
#
#   流程    : 定位项目根目录 → 检查必备命令 → 建标准目录 → 生成 .env
#   兼容    : 只用标准 Bash 与 Linux 原生工具；不用数组、不用子串截取、
#             不用 [[ ]]，Ubuntu 22.04 与其它常见 Linux 机器都能直接跑。
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# 常量：只有目录名、文件名与长度，没有任何密码、Token 或端口
# ---------------------------------------------------------------------------
ENV_TEMPLATE=".env.example"
ENV_FILE=".env"
TOKEN_LENGTH=16

# 运行期状态
PROJECT_ROOT=""
FORCE=0
TMP_ENV=""

# ---------------------------------------------------------------------------
# 日志：INFO 走标准输出，WARN/ERROR 走标准错误，统一带时间戳
# ---------------------------------------------------------------------------
timestamp() {
  # 用 Bash 内建 printf 取时间：PATH 被裁掉时也不会因为找不到 date 而 127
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
# 用法说明
# ---------------------------------------------------------------------------
usage() {
  cat <<'EOF'
用法: ./init.sh [选项]

说明:
  logops 环境初始化。依次完成四件事：
    1) 检查必备命令 bash、docker（含 compose v2）、awk、sed、grep；
    2) 创建 data/logs、out、conf 三个标准目录；
    3) 由 .env.example 生成 .env，并写入 16 位随机 ADMIN_TOKEN；
    4) 若 .env 的 LOG_FILE 指向的文件不存在，从 data/logs/sample_access.log
       复制一份（1000 行，仅演示用；正式验收请替换为 10 万行日志）。
  可重复执行：.env 已存在且未指定 --force 时只提示跳过，绝不覆盖。

选项:
  --force   强制重新生成 .env（原 ADMIN_TOKEN 立即作废）
  --help    显示本帮助并退出

退出码:
  0  成功（含 .env 已存在时的安全跳过、打印帮助）
  1  运行时异常（缺少必备命令、无法创建目录、.env.example 缺失）
  2  参数错误（未知选项）

示例:
  ./init.sh
  ./init.sh --force
EOF
}

# ---------------------------------------------------------------------------
# 参数解析：只认 --help 与 --force，其余一律按参数错误处理
# ---------------------------------------------------------------------------
parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --help)
        usage
        exit 0
        ;;
      --force)
        FORCE=1
        ;;
      *)
        log_error "未知参数：$1"
        usage >&2
        exit 2
        ;;
    esac
    shift
  done
}

# ---------------------------------------------------------------------------
# 定位项目根目录：以脚本自身位置为准，不写死绝对路径、不依赖当前目录
# ---------------------------------------------------------------------------
resolve_project_root() {
  local script_path
  local script_dir

  script_path="${BASH_SOURCE[0]}"

  # 纯 Bash 参数展开替代外部 dirname：依赖检查之前不允许调用任何外部命令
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
  log_info "项目根目录：$PROJECT_ROOT"
}

# ---------------------------------------------------------------------------
# 依赖检查：缺失的命令全部收集后一次报完，再退出 1
# ---------------------------------------------------------------------------
check_tools() {
  local tool
  local missing

  missing=0
  for tool in bash docker awk sed grep; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      log_error "缺少必备命令：$tool"
      missing=1
    fi
  done

  # docker compose 是 docker 的 v2 子命令（两个词），必须单独判定
  if command -v docker >/dev/null 2>&1; then
    if ! docker compose version >/dev/null 2>&1; then
      log_error "缺少必备命令：docker compose（Docker Compose v2 插件）"
      missing=1
    fi
  fi

  if [ "$missing" -ne 0 ]; then
    log_error "依赖检查未通过，请安装上述命令后重试（本脚本不负责安装 Docker）。"
    exit 1
  fi

  log_info "必备命令检查通过。"
}

# ---------------------------------------------------------------------------
# 目录准备：已存在就跳过，缺了就建，保证幂等
# ---------------------------------------------------------------------------
create_dirs() {
  local dir

  for dir in data/logs out conf; do
    if [ -d "$dir" ]; then
      log_info "目录已存在：$dir/"
      continue
    fi

    if ! mkdir -p "$dir" 2>/dev/null; then
      log_error "创建目录失败：$dir/（请检查项目根目录的写权限）"
      exit 1
    fi

    log_info "已创建目录：$dir/"
  done
}

# ---------------------------------------------------------------------------
# 随机令牌：先读 4096 字节随机数，再过滤成字母数字，取前 16 位
# 注意：不用 "tr | head -c" 的写法，避免 head 提前关管道触发 SIGPIPE，
#       在 set -o pipefail 下会被误判为失败
# ---------------------------------------------------------------------------
generate_token() {
  local pool
  local attempt

  attempt=1
  while [ "$attempt" -le 5 ]; do
    pool="$(LC_ALL=C head -c 4096 /dev/urandom 2>/dev/null | LC_ALL=C tr -dc 'A-Za-z0-9' || true)"
    if [ "${#pool}" -ge "$TOKEN_LENGTH" ]; then
      printf '%.*s' "$TOKEN_LENGTH" "$pool"
      return 0
    fi
    attempt=$((attempt + 1))
  done

  return 1
}

# 校验：必须正好 16 位且全部是字母数字
validate_token() {
  local value
  value="$1"

  if [ "${#value}" -ne "$TOKEN_LENGTH" ]; then
    return 1
  fi

  case "$value" in
    *[!A-Za-z0-9]*) return 1 ;;
  esac

  return 0
}

# 从 .env 中读出 ADMIN_TOKEN 的值（容忍等号两侧有空白）
read_env_token() {
  awk '
    /^[[:space:]]*ADMIN_TOKEN[[:space:]]*=/ {
      sub(/^[[:space:]]*ADMIN_TOKEN[[:space:]]*=/, "")
      gsub(/[[:space:]]/, "")
      print
      exit
    }
  ' "$ENV_FILE"
}

# ---------------------------------------------------------------------------
# 从 .env 读取单个变量（纯 Bash，不 source；兼容 CRLF、空白与成对引号）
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
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"

    case "$line" in
      ''|\#*) continue ;;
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

    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"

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
# 样例日志兜底：.env 的 LOG_FILE 不存在时，从 1000 行样例复制一份
#   只复制、不覆盖：已有日志原样保留；--force 只重置 .env，不动日志
#   样例缺失时只告警，不算初始化失败
# ---------------------------------------------------------------------------
ensure_sample_log() {
  local log_path
  local sample_file

  sample_file="data/logs/sample_access.log"
  log_path="$(read_env_value LOG_FILE || true)"

  if [ -z "$log_path" ]; then
    log_warn "$ENV_FILE 中没有 LOG_FILE，跳过样例日志兜底"
    return 0
  fi

  if [ -f "$log_path" ]; then
    log_info "日志文件已存在，保留不动：$log_path"
    return 0
  fi

  if [ ! -f "$sample_file" ]; then
    log_warn "未找到样例日志 $sample_file，跳过自动复制（请手动放入 $log_path）"
    return 0
  fi

  case "$log_path" in
    */*)
      if ! mkdir -p "${log_path%/*}" 2>/dev/null; then
        log_warn "无法创建日志目录：${log_path%/*}"
        return 0
      fi
      ;;
  esac

  if ! cp "$sample_file" "$log_path" 2>/dev/null; then
    log_warn "复制样例日志失败：$log_path（可手动执行 cp $sample_file $log_path）"
    return 0
  fi

  log_warn "未找到 $log_path，已从 $sample_file 复制一份（1000 行，仅演示用；正式验收请替换为 10 万行日志）"
}

# ---------------------------------------------------------------------------
# 生成 .env：幂等判定只看“文件是否存在 + 是否传 --force”
# ---------------------------------------------------------------------------
ensure_env() {
  local token

  if [ ! -f "$ENV_TEMPLATE" ]; then
    log_error "未找到配置模板：$ENV_TEMPLATE"
    log_error "请确认仓库骨架完整（模板由 P1 维护），并包含 ADMIN_TOKEN= 配置项。"
    exit 1
  fi

  if [ -d "$ENV_FILE" ]; then
    log_error "$ENV_FILE 是一个目录而不是文件，请先移走它后重试。"
    exit 1
  fi

  # 已存在且没传 --force：只提示，不碰文件，退出 0
  if [ -f "$ENV_FILE" ] && [ "$FORCE" -eq 0 ]; then
    log_info "已存在，跳过：$ENV_FILE"
    if ! validate_token "$(read_env_token)"; then
      log_warn "$ENV_FILE 中没有有效的 16 位 ADMIN_TOKEN；已按要求保持不覆盖，如需修复请执行：./init.sh --force"
    fi
    return 0
  fi

  # 传了 --force 且确实会覆盖时，先给出明确提示
  if [ -f "$ENV_FILE" ]; then
    log_warn "--force 已生效：重新生成 $ENV_FILE，原 ADMIN_TOKEN 立即作废。"
  fi

  if ! grep -qE '^[[:space:]]*ADMIN_TOKEN[[:space:]]*=' "$ENV_TEMPLATE"; then
    log_error "$ENV_TEMPLATE 中缺少 ADMIN_TOKEN= 配置项。"
    exit 1
  fi

  if ! token="$(generate_token)"; then
    log_error "生成 16 位随机 ADMIN_TOKEN 失败，请检查 /dev/urandom 是否可用。"
    exit 1
  fi

  if ! validate_token "$token"; then
    log_error "生成的 ADMIN_TOKEN 校验未通过，已终止（未写入 $ENV_FILE）。"
    exit 1
  fi

  # 先写临时文件再原子替换：中途失败不会留下半个 .env
  if ! TMP_ENV="$(mktemp "$ENV_FILE.tmp.XXXXXX" 2>/dev/null)"; then
    TMP_ENV=""
    log_error "无法创建临时文件（磁盘空间或写权限不足）。"
    exit 1
  fi

  if ! awk -v tok="$token" '
        /^[[:space:]]*ADMIN_TOKEN[[:space:]]*=/ { printf "ADMIN_TOKEN=%s\n", tok; next }
        { print }
      ' "$ENV_TEMPLATE" > "$TMP_ENV"; then
    log_error "写入临时配置文件失败：$TMP_ENV"
    exit 1
  fi

  # .env 含真实令牌，权限收紧为仅属主可读写
  if ! chmod 600 "$TMP_ENV" 2>/dev/null; then
    log_warn "无法设置临时文件权限，$ENV_FILE 的权限可能不是 600。"
  fi

  if ! mv -f "$TMP_ENV" "$ENV_FILE"; then
    log_error "生成 $ENV_FILE 失败（无法替换目标文件）。"
    exit 1
  fi
  TMP_ENV=""

  # 落盘后再读回来校验一次，防止模板被改坏
  if ! validate_token "$(read_env_token)"; then
    log_error "$ENV_FILE 写入后的 ADMIN_TOKEN 校验失败，请执行：./init.sh --force 重试。"
    exit 1
  fi

  log_info "已生成 $ENV_FILE：ADMIN_TOKEN 为 16 位随机字母数字（内容不在终端显示）。"
}

# ---------------------------------------------------------------------------
# 退出时清理临时文件（任何失败路径都不留带令牌的残骸）
# ---------------------------------------------------------------------------
cleanup() {
  if [ -n "${TMP_ENV}" ] && [ -f "${TMP_ENV}" ]; then
    rm -f "$TMP_ENV"
  fi
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
main() {
  trap cleanup EXIT

  parse_args "$@"

  log_info "logops 环境初始化开始"
  resolve_project_root

  check_tools
  create_dirs
  ensure_env
  ensure_sample_log

  log_info "初始化完成：标准目录与 $ENV_FILE 均已就绪。"

}

main "$@"
