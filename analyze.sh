#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
用法：./analyze.sh --log <日志路径> [--top <正整数>] [--out <输出目录>]
      ./analyze.sh --help

  --log, -log  Nginx Combined 日志路径（必填）
  --top        热门 URL 数量（默认读取 .env 的 TOP_N，缺省为 10）
  --out        报表输出目录（默认读取 .env 的 OUT_DIR，缺省为 out）
  --help       显示帮助并退出

相对路径以脚本所在的项目根目录为准。
第一周版本仅校验参数及日志文件。
EOF
}

error() {
    printf '[%(%Y-%m-%d %H:%M:%S)T] 错误：%s\n' -1 "$1" >&2
}

usage_error() {
    error "$1"
    usage >&2
    exit 2
}

runtime_error() {
    error "$1"
    exit 1
}

is_positive_integer() {
    [[ "$1" =~ ^[0-9]*[1-9][0-9]*$ ]]
}

load_defaults() {
    local line key value
    local assignment='^[[:blank:]]*(TOP_N|OUT_DIR)[[:blank:]]*=[[:blank:]]*(.*)$'
    local single_quoted="^'([^']*)'[[:blank:]]*(#.*)?$"
    local double_quoted='^"([^"]*)"[[:blank:]]*(#.*)?$'

    [[ -e .env ]] || return 0
    [[ -f .env && -r .env ]] || runtime_error '无法读取项目根目录下的 .env。'

    # 按数据读取两个配置键，避免执行 .env 中的内容。
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        [[ "$line" =~ $assignment ]] || continue
        key="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[2]}"

        case "$key" in
            TOP_N) [[ -z "$top_arg" ]] || continue ;;
            OUT_DIR) [[ -z "$out_arg" ]] || continue ;;
        esac

        case "$value" in
            \'*|\"*)
                if [[ "$value" =~ $single_quoted || "$value" =~ $double_quoted ]]; then
                    value="${BASH_REMATCH[1]}"
                else
                    runtime_error ".env 中的 $key 引号格式不正确。"
                fi
                ;;
            *)
                value="${value%%[[:blank:]]#*}"
                value="${value%"${value##*[![:blank:]]}"}"
                [[ "$value" != \#* ]] || value=''
                ;;
        esac

        case "$key" in
            TOP_N) env_top="$value" ;;
            OUT_DIR) env_out="$value" ;;
        esac
    done < .env || runtime_error '读取项目根目录下的 .env 失败。'
}

if [[ $# -eq 1 && "$1" == --help ]]; then
    usage
    exit 0
fi

log_file=''
top_arg=''
out_arg=''

while (( $# > 0 )); do
    case "$1" in
        --log|-log|--top|--out)
            if [[ -z "${2-}" || "$2" == -* ]]; then
                usage_error "$1 缺少参数值。"
            fi
            case "$1" in
                --log|-log) log_file="$2" ;;
                --top)
                    is_positive_integer "$2" || usage_error '--top 必须是正整数。'
                    top_arg="$2"
                    ;;
                --out) out_arg="$2" ;;
            esac
            shift 2
            ;;
        --help) usage_error '--help 请单独使用。' ;;
        *) usage_error "未知参数：$1" ;;
    esac
done

[[ -n "$log_file" ]] || usage_error '缺少必填参数 --log。'

project_dir="$(dirname -- "${BASH_SOURCE[0]}")" || runtime_error '无法定位项目根目录。'
CDPATH='' cd -- "$project_dir" || runtime_error '无法进入项目根目录。'

[[ -f "$log_file" ]] || runtime_error "日志文件不存在或不是普通文件：$log_file"
[[ -r "$log_file" ]] || runtime_error "日志文件不可读：$log_file"
[[ -s "$log_file" ]] || runtime_error "日志文件为空：$log_file"

env_top=''
env_out=''
if [[ -z "$top_arg" || -z "$out_arg" ]]; then
    load_defaults
fi
top_n="${top_arg:-${env_top:-10}}"
out_dir="${out_arg:-${env_out:-out}}"
is_positive_integer "$top_n" || runtime_error '.env 中的 TOP_N 必须是正整数。'

printf '参数校验通过：LOG=%s，TOP_N=%s，OUT_DIR=%s\n' "$log_file" "$top_n" "$out_dir"
