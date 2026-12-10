#!/usr/bin/env bash
# =====================================================================
# check.sh —— 宿主机资源与容器健康巡检告警脚本
# 项目：logops（《Unix与Linux系统》课程设计）
# 归属：P5 数据与巡检运维专员（dev-p5 分支）
#
# 职责：巡检三项红线，任一异常即按冻结格式追加写入 out/alert.log，并返回退出码 1。
#   1) 根分区磁盘使用率 > DISK_THRESHOLD
#   2) 系统内存使用率 > MEM_THRESHOLD
#   3) compose 服务名 web 的容器未处于 running 状态
#
# 退出码：0 = 三项全正常；1 = 存在异常（告警已落盘）；2 = 命令行参数错误
#
# 用法：./check.sh          正常巡检
#       ./check.sh --help   打印帮助并退出 0
# =====================================================================
set -euo pipefail

# ---------- 0. 自动定位项目根目录（任意路径 / cron 环境均可运行） ----------
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

ENV_FILE="$SCRIPT_DIR/.env"

# ---------- 1. 通用输出工具（全部带时间戳，严禁打印密码与 Token） ----------
now()  { date '+%Y-%m-%d %H:%M:%S'; }
err()  { printf '[%s] [ERROR] %s\n' "$(now)" "$*" >&2; }
info() { printf '[%s] [INFO ] %s\n' "$(now)" "$*"; }
ok()   { printf '  [正常] %s\n' "$*"; }

usage() {
    cat <<'EOF'
check.sh —— logops 宿主机资源与容器健康巡检脚本

用法：
  ./check.sh            执行一次巡检（磁盘 / 内存 / web 容器）
  ./check.sh --help     显示本帮助并退出

巡检规则：
  1. 根分区磁盘使用率 > DISK_THRESHOLD（默认 80）
  2. 系统内存使用率   > MEM_THRESHOLD （默认 90）
  3. compose 服务名 web 的容器未处于 running 状态

阈值来源：项目根目录 .env 中的 DISK_THRESHOLD / MEM_THRESHOLD，
          未配置时使用默认值 80 / 90；告警记录追加写入 .env 中 OUT_DIR（默认 out）。

退出码：
  0  三项指标全部正常
  1  存在异常，告警已按规范格式写入 out/alert.log
  2  命令行参数错误
EOF
}

# ---------- 2. 参数解析（未知参数一律退出码 2） ----------
for arg in "$@"; do
    case "$arg" in
        -h|--help)
            usage
            exit 0
            ;;
        *)
            err "未知参数：$arg"
            usage >&2
            exit 2
            ;;
    esac
done

# ---------- 3. 读取 .env（不 source，避免执行任意代码；缺省值兜底） ----------
env_get() {
    local key="$1" def="$2" line val
    if [[ -f $ENV_FILE ]]; then
        line="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$ENV_FILE" 2>/dev/null | tail -n 1 || true)"
        if [[ -n $line ]]; then
            val="${line#*=}"
            val="${val%$'\r'}"
            val="${val%\"}"; val="${val#\"}"
            val="${val%\'}"; val="${val#\'}"
            # 去掉首尾空白
            val="${val#"${val%%[![:space:]]*}"}"
            val="${val%"${val##*[![:space:]]}"}"
            if [[ -n $val ]]; then
                printf '%s' "$val"
                return 0
            fi
        fi
    fi
    printf '%s' "$def"
}

DISK_THRESHOLD="$(env_get DISK_THRESHOLD 80)"
MEM_THRESHOLD="$(env_get MEM_THRESHOLD 90)"
OUT_DIR="$(env_get OUT_DIR out)"

if [[ ! $DISK_THRESHOLD =~ ^[0-9]+$ ]]; then
    err "DISK_THRESHOLD 必须是非负整数，当前值为 '$DISK_THRESHOLD'，请检查 .env"
    exit 1
fi
if [[ ! $MEM_THRESHOLD =~ ^[0-9]+$ ]]; then
    err "MEM_THRESHOLD 必须是非负整数，当前值为 '$MEM_THRESHOLD'，请检查 .env"
    exit 1
fi

# 输出目录：相对路径一律相对项目根目录
if [[ $OUT_DIR = /* ]]; then
    OUT_PATH="$OUT_DIR"
else
    OUT_PATH="$SCRIPT_DIR/${OUT_DIR#./}"
fi
ALERT_FILE="$OUT_PATH/alert.log"

# ---------- 4. 告警写入（冻结格式，单行竖线分隔） ----------
alert() {
    local item="$1" current="$2" threshold="$3" msg="$4"
    mkdir -p "$OUT_PATH"
    printf '[%s] | LEVEL=ERROR | ITEM=%s | CURRENT=%s | THRESHOLD=%s | MSG=%s\n' \
        "$(now)" "$item" "$current" "$threshold" "$msg" >> "$ALERT_FILE"
    printf '  [异常] %s | 当前=%s | 阈值=%s | %s\n' "$item" "$current" "$threshold" "$msg"
}

# ---------- 5. 三项探针 ----------
disk_usage() {
    local v
    v="$(df -P / 2>/dev/null | awk 'NR==2 { gsub(/%/, "", $5); print $5 }')"
    printf '%s' "${v:-0}"
}

mem_usage() {
    local v
    v="$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 }
              END { if (t > 0 && a > 0) printf "%d", (t - a) * 100 / t; else print "" }' \
         /proc/meminfo 2>/dev/null || true)"
    if [[ -z $v ]] && command -v free >/dev/null 2>&1; then
        v="$(free -m 2>/dev/null | awk '/^Mem:/ { if ($2 > 0) printf "%d", ($2 - $7) * 100 / $2 }' || true)"
    fi
    printf '%s' "${v:-0}"
}

container_state() {
    local st=""
    if ! command -v docker >/dev/null 2>&1; then
        printf '%s' "docker-missing"
        return 0
    fi
    if ! docker info >/dev/null 2>&1; then
        printf '%s' "docker-down"
        return 0
    fi
    # 优先走 compose（服务名 web 为全组冻结约定）
    st="$(docker compose -f "$SCRIPT_DIR/compose.yml" ps --format '{{.Service}}|{{.State}}' 2>/dev/null \
          | awk -F'|' '$1 == "web" { print $2; exit }' || true)"
    if [[ -z $st ]]; then
        # 兜底：按 compose 标签直接找 web 容器
        st="$(docker ps -a --filter 'label=com.docker.compose.service=web' \
              --format '{{.State}}' 2>/dev/null | awk 'NR == 1 { print }' || true)"
    fi
    printf '%s' "${st:-missing}"
}

# ---------- 6. 巡检主流程（先全部查完，再统一返回退出码） ----------
RC=0
info "开始巡检：项目根目录 $SCRIPT_DIR"

# 6.1 磁盘
DISK_CUR="$(disk_usage)"
if (( DISK_CUR > DISK_THRESHOLD )); then
    alert "DISK" "${DISK_CUR}%" "${DISK_THRESHOLD}%" \
          "根分区磁盘使用率超过阈值，建议清理 out/ 历史报告与容器日志（docker system df / docker image prune）"
    RC=1
else
    ok "磁盘：根分区使用率 ${DISK_CUR}%（阈值 ${DISK_THRESHOLD}%）"
fi

# 6.2 内存
MEM_CUR="$(mem_usage)"
if (( MEM_CUR > MEM_THRESHOLD )); then
    alert "MEM" "${MEM_CUR}%" "${MEM_THRESHOLD}%" \
          "系统内存使用率超过阈值，建议排查高占用进程（ps aux --sort=-%mem | head）并重启异常容器"
    RC=1
else
    ok "内存：系统使用率 ${MEM_CUR}%（阈值 ${MEM_THRESHOLD}%）"
fi

# 6.3 web 容器
CTN_CUR="$(container_state)"
if [[ $CTN_CUR != "running" ]]; then
    alert "CONTAINER" "$CTN_CUR" "running" \
          "compose 服务 web 未处于 running 状态，请执行 docker compose ps 查看状态并 docker compose up -d 拉起"
    RC=1
else
    ok "容器：compose 服务 web 状态为 running"
fi

# ---------- 7. 收尾 ----------
if (( RC == 0 )); then
    info "巡检结果：全部正常（退出码 0）"
else
    info "巡检结果：存在异常，告警已追加写入 $ALERT_FILE（退出码 1）"
fi

exit "$RC"
