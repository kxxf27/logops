[README.md](https://github.com/user-attachments/files/36444559/README.md)
# logops

一键交付的 Nginx 访问日志分析服务。

**三条命令**：`git clone` → `./init.sh` → `./deploy.sh`，10 分钟内从零走到浏览器里看到统计报表。

| 项目 | 说明 |
|---|---|
| 运行环境 | Ubuntu 22.04 · Docker 24 · Docker Compose v2 |
| 部署形态 | 单容器 `logops-web:1.0` + 宿主机目录卷（只读挂载） |
| 对外端口 | 8080（`.env` 的 `WEB_PORT` 可改） |
| 技术栈 | Bash + GNU 文本工具（awk / sed / grep / sort）+ 官方非 root Nginx 镜像 |
| 外部依赖 | 无额外编程语言、无数据库、无需在线服务（基础镜像需提前缓存，见[环境要求](#环境要求)） |

## 目录

- [项目简介](#项目简介)
- [功能特性](#功能特性)
- [目录结构](#目录结构)
- [环境要求](#环境要求)
- [快速开始](#快速开始)
- [访问地址](#访问地址)
- [日常使用](#日常使用)
  - [analyze.sh 日志分析](#analyzesh-日志分析)
  - [check.sh 健康巡检](#checksh-健康巡检)
  - [cron 定时任务](#cron-定时任务)
  - [init.sh 初始化](#initsh-初始化)
  - [deploy.sh 一键部署](#deploysh-一键部署)
  - [清理与重置](#清理与重置)
- [配置说明](#配置说明)
- [输出产物](#输出产物)
- [架构与数据流](#架构与数据流)
- [退出码约定](#退出码约定)
- [快速自检](#快速自检)
- [常见问题](#常见问题)
- [开发与协作规范](#开发与协作规范)
- [分工与贡献](#分工与贡献)
- [许可与致谢](#许可与致谢)

## 项目简介

logops 把“收日志 → 算指标 → 出报表 → 持续巡检”做成一条可交付的闭环：

- **数据在宿主机**：原始日志放在 `data/logs/`，报表与告警放在 `out/`。
- **服务在容器里**：Nginx 以非 root 用户运行，只读挂载上面两个目录对外提供访问。
- **流程由脚本串起**：`init.sh` 准备环境，`analyze.sh` 算指标，`deploy.sh` 一键交付，`check.sh` 定时巡检。

## 功能特性

- **一键初始化（M1）**：`init.sh` 检查必备命令、创建 `data/logs/`、`out/`、`conf/` 三个目录、由 `.env.example` 生成含 16 位随机 `ADMIN_TOKEN` 的 `.env`（权限 600）；若 `.env` 的 `LOG_FILE` 指向的日志不存在，则从 1,000 行样例复制一份（仅演示用）。重复执行不报错、不覆盖已有 `.env` 与已有日志。
- **日志分析（M2）**：`analyze.sh` 一次扫描算出 6 项指标，输出 `report.md`（6 个板块）与带 UTF-8 BOM 的 `summary.csv`；零条 5xx 时正常输出“0 条，服务运行正常”。
- **轻量镜像（M3）**：基于官方非 root Nginx 镜像构建 `logops-web:1.0`，体积 < 300MB，容器内监听 8080 端口。
- **服务编排（M4）**：`compose.yml` 固定服务名 `web`，只暴露 1 个端口；`data/logs` 与 `out` 均为只读挂载；健康检查 10s / 3s / 3 次；容器日志限流 10m × 3。
- **一键部署与回滚（M5）**：`deploy.sh` 串联“构建 → 启动 → 等待 healthy（上限 60 秒）→ 生成首份报表 → 打印访问地址”，任一步失败自动清理容器，且不动 `out/` 与 `data/logs/`。
- **巡检告警（M5）**：`check.sh` 检查根分区磁盘、内存与 `web` 容器状态，异常按固定字段追加写入 `out/alert.log` 并返回退出码 1；附 `conf/crontab.example` 定时任务模板。

## 目录结构

```text
logops/
├── README.md                  # 本文档
├── init.sh                    # M1 环境初始化：依赖检查、建目录、生成 .env、样例日志兜底
├── analyze.sh                 # M2 日志分析：6 项指标 → report.md + summary.csv
├── check.sh                   # M5 健康巡检：磁盘/内存/容器 → alert.log
├── deploy.sh                  # M5 一键部署：构建 → 启动 → healthy → 首份报表
├── Dockerfile                 # M3 镜像构建：logops-web:1.0（非 root，8080）
├── compose.yml                # M4 服务编排：端口映射、只读挂载、健康检查、日志限流
├── .env.example               # 环境变量模板（.env 由 init.sh 生成，严禁入库）
├── .gitignore                 # 屏蔽 .env、out/* 与未入库的大日志
├── .gitattributes             # 强制 *.sh 使用 LF 换行
├── conf/
│   ├── nginx.conf             # Nginx 站点配置：监听 8080，/report/ 映射到 out/
│   └── crontab.example        # 定时任务模板：02:00 分析、每 15 分钟巡检
├── data/
│   └── logs/
│       ├── .gitkeep
│       └── sample_access.log  # 1,000 行微缩样例日志
└── out/
    └── .gitkeep               # 运行产物目录（报表/告警/cron 日志，不入库）
```

> 仓库只保留 1,000 行微缩样例。10 万行正式日志体积超过 5MB，通过离线方式交付，不提交 Git。

## 环境要求

| 项目 | 要求 |
|---|---|
| 操作系统 | Ubuntu 22.04（其他 Linux 发行版亦可） |
| Docker | 24.x，且已安装 Docker Compose v2 插件（`docker compose version` 可用） |
| 基础命令 | `bash`、`awk`、`sed`、`grep`、`wc`、`sort` |
| 可选组件 | `cron`（定时巡检）、`curl` / `wget`（验证访问） |
| 网络 | 首次构建需拉取基础镜像 `nginxinc/nginx-unprivileged:alpine`；离线环境请提前 `docker pull` 并 `docker save` 预缓存 |

快速确认环境是否就绪：

```bash
docker --version
docker compose version
```

## 快速开始

三条核心命令完成从零到可访问：

```bash
# 1) 克隆仓库
git clone https://github.com/kxxf27/logops.git
cd logops

# 2) 初始化：检查依赖 → 建目录 → 生成 .env → 样例日志兜底
./init.sh

# 3) 一键部署：构建镜像 → 启动容器 → 等待 healthy → 生成首份报表
./deploy.sh
```

运行过程中的关键输出（节选）：

```text
$ ./init.sh
[INFO ] 必备命令检查通过。
[INFO ] 已创建目录：out/
[INFO ] 已创建目录：conf/
[INFO ] 已生成 .env：ADMIN_TOKEN 为 16 位随机字母数字（内容不在终端显示）。
[WARN ] 未找到 data/logs/access.log，已从 data/logs/sample_access.log 复制一份
        （1000 行，仅演示用；正式验收请替换为 10 万行日志）
[INFO ] 初始化完成：标准目录与 .env 均已就绪。

$ ./deploy.sh
[INFO ] 步骤 1/4 构建镜像 ...
[INFO ] 步骤 2/4 启动容器 ...
[INFO ] 步骤 3/4 等待 web 变 healthy（上限 60 秒）...
[INFO ] 服务已就绪：web = healthy
[INFO ] 步骤 4/4 生成首份报告 ...
[INFO ] 部署完成，访问地址如下：
[INFO ]   首页    : http://localhost:8080/
[INFO ]   报告    : http://localhost:8080/report/report.md
[INFO ]   本地文件: out/report.md
```

说明：仓库只带 1,000 行样例 `data/logs/sample_access.log`，`init.sh` 会读取 `.env` 的 `LOG_FILE`，发现文件不存在就从样例复制一份（已存在则保留不动）。样例仅用于演示跑通；**正式验收请把 10 万行日志放到 `data/logs/access.log` 后再执行 `deploy.sh`**。

## 访问地址

端口取自 `.env` 的 `WEB_PORT`（默认 8080）。

| 用途 | 地址 |
|---|---|
| 首页 | <http://localhost:8080/> |
| 报表目录（autoindex） | <http://localhost:8080/report/> |
| Markdown 报表 | <http://localhost:8080/report/report.md> |
| 指标 CSV | <http://localhost:8080/report/summary.csv> |
| 本地文件 | `out/report.md`、`out/summary.csv` |

服务状态与访问验证：

```bash
docker compose ps                                  # STATUS 显示 Up ... (healthy)
curl -I http://localhost:8080/report/report.md    # 应返回 HTTP/1.1 200 OK
```

## 日常使用

四个脚本均支持 `--help`，并可在任意目录下执行（脚本内部自动切到项目根目录）。

### analyze.sh 日志分析

```text
./analyze.sh --log <日志路径> [--top <正整数>] [--out <输出目录>]
./analyze.sh --help
```

| 参数 | 必填 | 默认值 | 说明 |
|---|---|---|---|
| `--log`（兼容 `-log`） | 是 | 无 | Nginx Combined 日志路径；**缺参报错并退出 2**，不会自动读取 `.env` 的 `LOG_FILE` 兜底 |
| `--top` | 否 | `.env` 的 `TOP_N`（默认 10） | 热门 URL 排行数量，须为正整数 |
| `--out` | 否 | `.env` 的 `OUT_DIR`（默认 `out`） | 报表输出目录 |
| `--help` | — | — | 打印用法并退出 0 |

示例：

```bash
./analyze.sh --log data/logs/sample_access.log --top 5 --out out
```

输出 `out/report.md`（6 个板块）与 `out/summary.csv`（UTF-8 BOM，三列：`指标类别,指标名称,统计数值`）。

### check.sh 健康巡检

```bash
./check.sh            # 全部正常退出 0；任一异常写 out/alert.log 并退出 1
./check.sh --help
```

巡检三项，阈值每次运行从项目根目录 `.env` 读取：

| 巡检项 | 判定条件 | 阈值变量 | 取数方式 |
|---|---|---|---|
| 根分区磁盘使用率 | 当前值 > 阈值 | `DISK_THRESHOLD`（默认 80，%） | `df -P /` |
| 系统内存使用率 | 当前值 > 阈值 | `MEM_THRESHOLD`（默认 90，%） | `/proc/meminfo` 的 `MemTotal` 与 `MemAvailable` |
| `web` 容器状态 | 非 running 即异常 | — | `docker compose ps` |

异常时按单行竖线分隔格式追加写入 `out/alert.log`：

```text
[YYYY-MM-DD HH:MM:SS] | LEVEL=ERROR | ITEM=<DISK/MEM/CONTAINER> | CURRENT=<实际值> | THRESHOLD=<阈值> | MSG=<描述与排查建议>
```

### cron 定时任务

模板见 `conf/crontab.example`，默认两条任务：

| 时间 | 任务 |
|---|---|
| 每天 02:00 | 运行 `analyze.sh` 生成当日报表 |
| 每 15 分钟 | 运行 `check.sh` 巡检并告警 |

安装步骤：

```bash
crontab -e
# 将 conf/crontab.example 中 PATH / SHELL 与两条任务行粘贴进去
# 并把 /opt/logops 全部替换为项目根目录的绝对路径（在项目根目录执行 pwd 获取）
crontab -l          # 核对已生效
```

> 模板顶部已声明 `PATH` 与 `SHELL`，命令全部使用绝对路径，输出统一重定向到 `out/cron.log`。这三点是 cron 环境最容易踩的坑，修改时请勿删除。

### init.sh 初始化

```bash
./init.sh            # 幂等：.env 已存在时提示“已存在，跳过”并退出 0
./init.sh --force    # 强制重新生成 .env（原 ADMIN_TOKEN 立即作废；不动已有日志）
./init.sh --help
```

执行内容（四步）：

1. 检查 `bash`、`docker`（含 Compose v2）、`awk`、`sed`、`grep`；
2. 创建 `data/logs/`、`out/`、`conf/`；
3. 由 `.env.example` 生成 `.env`，写入 16 位随机 `ADMIN_TOKEN`，权限设为 600；
4. 若 `.env` 的 `LOG_FILE` 指向的日志不存在，从 `data/logs/sample_access.log` 复制一份（1,000 行，仅演示用；样例缺失只告警，不算失败）。

### deploy.sh 一键部署

```bash
./deploy.sh
./deploy.sh --help
```

执行前需已存在 `.env`，否则提示“未找到 .env，请先运行 init.sh”并退出 1。流程分四步：

| 步骤 | 动作 |
|---|---|
| 1/4 | `docker compose build` 构建镜像 `logops-web:1.0` |
| 2/4 | `docker compose up -d` 启动 `web` 容器 |
| 3/4 | 轮询等待容器状态变为 `healthy`（上限 60 秒，每 2 秒一次） |
| 4/4 | 调用 `./analyze.sh --log "$LOG_FILE" --out "$OUT_DIR"` 生成首份报表 |

任一步失败：自动执行 `docker compose down` 清理本次启动的容器与网络，**保留** `out/` 与 `data/logs/`，并以非零退出码结束。

### 清理与重置

```bash
docker compose down                # 停止并删除容器（数据保留在宿主机目录）
./init.sh --force                  # 重新生成 .env（谨慎：会重置 ADMIN_TOKEN；不改动日志）
rm -f out/alert.log out/cron.log   # 清理告警与 cron 日志（可选）
```

## 配置说明

`.env` 由 `init.sh` 从 `.env.example` 生成，**严禁提交 Git**。共 7 个变量：

| 变量 | 默认值 | 说明 |
|---|---|---|
| `WEB_PORT` | `8080` | 宿主机对外暴露的 Web 端口 |
| `TOP_N` | `10` | 热门页面 URL 排名数量 |
| `LOG_FILE` | `data/logs/access.log` | 默认日志路径；仅供 `deploy.sh` 与 cron 读取后显式传给 `analyze.sh --log` |
| `OUT_DIR` | `out` | 报表、告警与 cron 日志的输出目录 |
| `DISK_THRESHOLD` | `80` | 根分区磁盘使用率告警阈值（%） |
| `MEM_THRESHOLD` | `90` | 系统内存使用率告警阈值（%） |
| `ADMIN_TOKEN` | 空 → 自动生成 | 16 位随机字符，由 `init.sh` 首次运行生成 |

修改 `.env` 后无需重新构建镜像：`check.sh` 每次运行都会重新读取阈值，端口与日志路径在下次 `docker compose up` / `deploy.sh` 时生效。

## 输出产物

所有产物位于 `out/`，不入库。

### out/report.md

固定 6 个板块：

1. 概览摘要（分析时间、日志名、总请求数、独立 IP 数）
2. TOP N 热门 URL 排行及占比
3. HTTP 状态码分布及占比
4. 5xx 服务端错误汇总与明细（0 条时输出“0 条，服务运行正常”）
5. 00–23 时按小时请求趋势
6. 生成来源备注

### out/summary.csv

- 编码：UTF-8 with BOM（文件头 `EF BB BF`，Excel 双击打开中文不乱码）
- 表头：`指标类别,指标名称,统计数值`
- 每项指标一行，与 `report.md` 数值一致

### out/alert.log

巡检异常时追加写入，格式见[健康巡检](#checksh-健康巡检)。

### out/cron.log

定时任务的标准输出与错误输出统一追加到此处。

## 架构与数据流

```text
                 ┌────────────────────────────────┐
   data/logs/    │  access.log（原始 Nginx 日志）  │
      │          └───────────────┬────────────────┘
      │  只读挂载(ro)            │ 读取
      ▼                          ▼
┌──────────────┐         ┌───────────────────────────┐
│  web 容器     │◄────────│  analyze.sh（awk 一次扫描） │
│ logops-web   │  只读    └─────────────┬─────────────┘
│ :8080 非root  │  挂载                 │ 生成
└───────┬──────┘         ┌─────────────▼─────────────┐
        │ /report/       │  out/report.md            │
        │ 映射 out/       │  out/summary.csv          │
        ▼                └───────────────────────────┘
http://localhost:8080/report/report.md

        deploy.sh：build → up → 等 healthy(≤60s) → analyze → 打印地址
        check.sh ：磁盘 / 内存 / 容器状态 → 异常写 out/alert.log
```

端到端流程：

1. `init.sh` 检查依赖，建立 `data/logs/`、`out/`、`conf/`，生成 `.env`，必要时用样例补齐默认日志。
2. 原始日志位于 `data/logs/access.log`。
3. `analyze.sh` 读取日志，生成 `out/report.md` 与 `out/summary.csv`。
4. Web 容器只读挂载 `data/logs/`（→ `/var/log/nginx`）与 `out/`（→ `/usr/share/nginx/html/report`），通过 `WEB_PORT` 对外提供访问。
5. `deploy.sh` 把上述步骤串成一键流程，失败自动回滚。
6. `check.sh` 配合 cron 定时巡检，异常留痕到 `out/alert.log`。

## 退出码约定

| 退出码 | 含义 |
|---|---|
| `0` | 执行成功；`--help`；`init.sh` 检测到 `.env` 已存在而跳过 |
| `1` | 运行异常：缺必备工具、日志不存在或为空、巡检超阈值或容器停机、部署失败并已回滚 |
| `2` | 命令行参数错误：缺少必填参数、未知选项、参数值非法（如 `--top` 非正整数） |

## 快速自检

部署完成后可按顺序验证主要功能：

| 检查 | 命令 | 期望 |
|---|---|---|
| 初始化幂等 | `./init.sh` 再跑一次 | 退出 0，提示“已存在，跳过：.env” |
| 参数拦截 | `./analyze.sh`（不带参数） | 打印用法，退出码 2 |
| 帮助入口 | `./analyze.sh --help` | 退出码 0 |
| 报表生成 | `./analyze.sh --log data/logs/sample_access.log` | `out/report.md` 含 6 个板块 |
| 服务健康 | `docker compose ps` | STATUS 含 `healthy` |
| 非 root 运行 | `docker compose exec web id` | `uid` 非 0（`nginx`） |
| 只读挂载 | `docker compose exec web touch /usr/share/nginx/html/report/x` | 报 `Read-only file system` |
| 巡检告警 | `docker compose stop web && ./check.sh` | 退出码 1，`out/alert.log` 新增一行 |

## 常见问题

**Q1：`./init.sh` 运行后多出一个 `data/logs/access.log`，是什么？**
是样例日志的兜底复制：`.env` 的 `LOG_FILE` 指向的文件不存在时，`init.sh` 会从 `data/logs/sample_access.log` 复制一份（1,000 行，仅演示用）。已有日志不会被覆盖。

**Q2：`./deploy.sh` 提示“日志文件不存在：data/logs/access.log”**
通常是 `access.log` 被删掉或样例也不在：重新执行 `./init.sh` 可补回，或手动 `cp data/logs/sample_access.log data/logs/access.log`。

**Q3：启动报错“端口被占用”**
修改 `.env` 的 `WEB_PORT`（如 `8081`），重新执行 `./deploy.sh`。

**Q4：容器一直 `starting` 或不健康**
`docker compose logs web` 查看容器日志；确认 `docker compose ps` 中端口映射为 `${WEB_PORT}:8080`，且 8080 未被宿主机占用。

**Q5：`./init.sh` 提示缺少某工具**
按提示安装对应组件；`docker compose version` 不通说明缺少 Compose v2 插件。

**Q6：离线环境构建镜像失败**
提前在有网机器执行 `docker pull nginxinc/nginx-unprivileged:alpine`，`docker save` 后拷贝到目标机 `docker load`。

**Q7：`summary.csv` 用 Excel 打开乱码**
文件已写 UTF-8 BOM，请直接双击打开；不要用记事本另存为 ANSI，否则 BOM 丢失。

**Q8：脚本报 `$'\r': command not found` 或权限不足**
仓库用 `.gitattributes` 强制 `*.sh` 为 LF；若从 Windows 拷贝过请先 `sed -i 's/\r$//' *.sh`。执行权限用 `chmod +x init.sh analyze.sh check.sh deploy.sh` 恢复。

**Q9：cron 任务到点没执行**
确认 `crontab -l` 有任务、顶部 `PATH` 未删、路径已替换为绝对路径、`out/` 可由当前用户写入；排查命令见 `conf/crontab.example` 头部注释。

**Q10：改了 `.env` 的阈值，`check.sh` 没反应**
`check.sh` 每次运行都会重读 `.env`；确认修改的是项目根目录下的 `.env`，而非 `.env.example`。

## 开发与协作规范

- **分支**：`main` 为受保护主分支；各成员在 `dev-p1` ~ `dev-p6` 个人分支开发，经组长审核后合并。
- **提交信息**：`类型：简明中文描述`，类型限定为 `初始化`、`功能`、`修复`、`文档`、`测试`。
- **脚本格式**：全部 `*.sh` 使用 LF 换行、具备可执行权限、通过 ShellCheck 零告警；禁止在脚本或配置中硬编码密码、Token、端口与阈值。
- **禁止入库**：真实 `.env`、`out/` 下任何产物、超过 5MB 的原始日志。
- **接口冻结**：目录名、变量名、参数、退出码与数据格式以总指南第 4 节为准；如需调整须经组长与受影响成员确认后同步修改。

## 分工与贡献

| 角色 | 姓名 | 学号 | 主责模块 | 主要交付 |
|---|---|---|---|---|
| P1 | 敬铭浩 | 202421090439 | 架构与集成 | 仓库骨架、`.env.example`、`.gitignore`、三取舍讲稿、主干合并 |
| P2 | 孙佳渲 | 202421090126 | 脚本开发 A | `init.sh`、`deploy.sh` |
| P3 | 黄凌曦 | 202421130231 | 脚本开发 B | `analyze.sh`、核对表脚本结果列 |
| P4 | 柯智真 | 202421090451 | 容器与镜像 | `Dockerfile`、`compose.yml`、`conf/nginx.conf` |
| P5 | 于琪函 | 202421090449 | 数据与巡检 | 样例/正式日志与基准表、`check.sh`、`conf/crontab.example` |
| P6 | 许芙薄 | 202421090368 | 测试与文档 | `README.md`、验收记录、8 章节报告、演示与答辩材料 |

## 许可与致谢

本项目为《Unix 与 Linux 系统》课程设计作品，仅供教学验收与学习参考。基础镜像为 NGINX 官方维护的非 root 变体 `nginxinc/nginx-unprivileged:alpine`，其许可与使用条款以该镜像仓库为准。
