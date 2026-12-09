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
输出 report.md 和 summary.csv。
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


collect_statistics() (
    cd -- "$1" || exit 1
    LC_ALL=C awk '
        BEGIN { printf "%s", "" > "errors.log" }
        /^[[:space:]]*$/ { skipped++; next }
        {
            sub(/\r$/, "")
            split($4, timestamp, ":")
            hour = timestamp[2]
            if (NF < 10 || $4 !~ /^\[/ || hour !~ /^([01][0-9]|2[0-3])$/ ||
                $6 !~ /^"[^"]+$/ || $8 !~ /^HTTP\/[0-9.]+\"$/ ||
                $9 !~ /^[0-9][0-9][0-9]$/) {
                skipped++
                next
            }

            total++
            if (!($1 in ips)) { ips[$1] = 1; unique++ }
            urls[$7]++
            statuses[$9]++
            hours[hour + 0]++
            if ($9 ~ /^5/) {
                errors++
                print $0 > "errors.log"
            }
        }
        END {
            if (!total) exit 1
            printf "%d\t%d\t%d\t%d\n", total, unique, errors, skipped > "totals.tsv"
            for (url in urls) printf "%d\t%s\n", urls[url], url > "urls.tsv"
            for (status in statuses) printf "%s\t%d\n", status, statuses[status] > "status.tsv"
            for (hour = 0; hour < 24; hour++) printf "%d\t%d\n", hour, hours[hour] > "hours.tsv"
        }
    '
)

render_reports() (
    cd -- "$1" || exit 1

    LC_ALL=C sort -k1,1nr -k2,2 urls.tsv > ranked.tsv || exit 1
    LC_ALL=C sort -k2,2nr -k1,1 status.tsv > statuses.tsv || exit 1
    printf '\xEF\xBB\xBF指标类别,指标名称,统计数值\r\n' > summary.csv || exit 1

    LOGOPS_REPORT_SOURCE="$log_file" LC_ALL=C awk -F '\t' \
        -v top="$top_n" -v generated_at="$generated_at" '
        function md(line) {
            print line > "report.md"
        }

        function md_text(s) {
            gsub(/&/, "\\&amp;", s)
            gsub(/[|]/, "\\&#124;", s)
            gsub(/</, "\\&lt;", s)
            gsub(/>/, "\\&gt;", s)
            gsub(/\140/, "\\&#96;", s)
            return s
        }

        function csv(category, label, value) {
            if (label ~ /^[=+@-]/) label = sprintf("%c", 39) label
            gsub(/"/, "\"\"", label)
            printf "%s,\"%s\",%s\r\n", category, label, value >> "summary.csv"
        }

        function rate(count) {
            return sprintf("%.2f", count * 100 / total)
        }

        FILENAME == "totals.tsv" {
            total = $1
            unique = $2
            errors = $3
            skipped = $4
            md("# Nginx 访问日志分析报告")
            md("")
            md("## 1. 概览摘要")
            md("")
            md("- 分析时间 " generated_at)
            md("- 日志名称 " md_text(ENVIRON["LOGOPS_REPORT_SOURCE"]))
            md("- 总请求数 " total)
            md("- 独立 IP 数 " unique)
            csv("概览", "总请求数", total)
            csv("概览", "独立 IP 数", unique)

            md("")
            md("## 2. TOP " top " 热门 URL 排行")
            md("")
            md("| 排名 | URL | 请求数 | 占比 |")
            md("| ---: | --- | ---: | ---: |")
            next
        }

        FILENAME == "ranked.tsv" {
            if (FNR <= top + 0) {
                md("| " FNR " | " md_text($2) " | " $1 " | " rate($1) "% |")
                csv("热门 URL", $2, $1)
                csv("热门 URL 占比(%)", $2, rate($1))
            }
            next
        }

        FILENAME == "statuses.tsv" {
            if (FNR == 1) {
                md("")
                md("## 3. HTTP 状态码分布")
                md("")
                md("| 状态码 | 请求数 | 占比 |")
                md("| ---: | ---: | ---: |")
            }
            md("| " $1 " | " $2 " | " rate($2) "% |")
            csv("HTTP 状态码", $1, $2)
            csv("HTTP 状态码占比(%)", $1, rate($2))
            if ($1 ~ /^5/) status_errors[$1] = $2
            next
        }

        FILENAME == "hours.tsv" {
            if (FNR == 1) {
                md("")
                md("## 4. 5xx 服务端错误汇总与明细")
                md("")
                csv("5xx 汇总", "总条数", errors)
                if (errors == 0) {
                    md("0 条，服务运行正常")
                } else {
                    md("共 " errors " 条，占全部请求的 " rate(errors) "%。")
                    md("")
                    md("| 状态码 | 条数 |")
                    md("| ---: | ---: |")
                    for (status = 500; status <= 599; status++) {
                        if (status in status_errors) {
                            md("| " status " | " status_errors[status] " |")
                            csv("5xx 状态码", status, status_errors[status])
                        }
                    }
                    md("")
                    md("原始错误日志按出现顺序列出。")
                    md("")
                    fence = sprintf("%c%c%c", 96, 96, 96)
                    md(fence "text")
                    while ((nread = (getline line < "errors.log")) > 0) md(line)
                    if (nread < 0) exit 1
                    close("errors.log")
                    md(fence)
                }
                md("")
                md("## 5. 00–23 时按小时请求趋势")
                md("")
                md("| 小时 | 请求数 | 占比 |")
                md("| --- | ---: | ---: |")
            }
            label = sprintf("%02d:00", $1)
            md("| " label " | " $2 " | " rate($2) "% |")
            csv("小时请求趋势", label, $2)
            csv("小时请求占比(%)", label, rate($2))
        }

        END {
            md("")
            md("## 6. 生成来源备注")
            md("")
            md("- 输入采用 Nginx Combined 格式。URL 保留查询串，访问量并列时按 C locale URL 字节序升序排列。")
            md("- 占比以有效请求数为分母。小时直接取日志时间戳，跨日期按同一小时合计。")
            md("- 跳过空白或无法按约定字段解析的行数 " skipped "。")
        }
    ' totals.tsv ranked.tsv statuses.tsv hours.tsv
)

mkdir -p -- "$out_dir" || runtime_error "无法创建输出目录：$out_dir"
tmp_dir="$(mktemp -d -- "$out_dir/.analyze.XXXXXXXX")" ||
    runtime_error "无法在输出目录中创建临时工作区：$out_dir"
trap 'rm -rf -- "$tmp_dir"' EXIT

collect_statistics "$tmp_dir" < "$log_file" ||
    runtime_error "无法统计日志，文件可能没有可解析的 Combined 记录：$log_file"
printf -v generated_at '%(%Y-%m-%d %H:%M:%S %z)T' -1
render_reports "$tmp_dir" || runtime_error "无法生成报表：$out_dir"

# 两份报表都生成后再发布，文件锁防止同一目录的分析进程交叉覆盖。
exec {publish_fd}<"$out_dir" || runtime_error "无法打开输出目录：$out_dir"
flock -x "$publish_fd" || runtime_error "无法锁定输出目录：$out_dir"
[[ ! -d "$out_dir/report.md" && ! -d "$out_dir/summary.csv" ]] ||
    runtime_error '报表目标路径不能是目录。'
mv -fT -- "$tmp_dir/report.md" "$out_dir/report.md" ||
    runtime_error "无法发布 Markdown 报表：$out_dir/report.md"
mv -fT -- "$tmp_dir/summary.csv" "$out_dir/summary.csv" ||
    runtime_error "无法发布 CSV 报表：$out_dir/summary.csv"

printf '报表已生成：%s/report.md 和 %s/summary.csv\n' "$out_dir" "$out_dir"
