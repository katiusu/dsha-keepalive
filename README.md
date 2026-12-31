<div align="center">

# DSHA Keep-Alive（dsha_keepalive）v4.0.0

**为 [DSHA](https://github.com/DSH-APP/DSHA)（DeepSeek Harness 的 Android 客户端）设计的 KernelSU / ReSukiSU 极硬保活模块**

![version](https://img.shields.io/badge/version-v4.0.0-2ea44f)
![platform](https://img.shields.io/badge/platform-Android%2017%20%2F%20HyperOS%20(aarch64)-3ddc84)
![root](https://img.shields.io/badge/root-KernelSU%20%7C%20ReSukiSU-blue)
![license](https://img.shields.io/badge/license-MIT-lightgrey)

仓库：[**katiusu/dsha-keepalive**](https://github.com/katiusu/dsha-keepalive) · 配套客户端：[**DSH-APP/DSHA**](https://github.com/DSH-APP/DSHA)

</div>

---

## 定位

本模块**专为 [DSH-APP/DSHA](https://github.com/DSH-APP/DSHA)（包名 `dsh.android.client`）而写**，不是通用保活模板。DSHA 在 App 进程内通过 PRoot 运行 Ubuntu 容器，会话与任务都依赖这个进程存活；厂商 ROM 的缓存回收、phantom process 清理、Doze/待机限制会把 App 连同容器里的 `sh` 一起杀掉，任务随之中断。

v4.0.0 的取舍只有一句话：**不拉起，只让正在跑的进程不被回收，并且默认就用最硬的方式。**

- **不拉起 App**：模块里没有 `am start`、`monkey`、`startservice`、广播或任何容器启动逻辑。App 不在时守护只写一行 `app gone` 日志，等你手动打开。
- **无图形界面**：v3 的 WebUI 已移除，模块内不存在 `webroot/`。所有人工操作都走 root 命令行 `action.sh`。
- **默认极硬**：`MIGRATE_UID_CGROUP=1` 是 v4 的默认值，不再有需要手动开启的 expert 开关（`action.sh expert` 仅保留一句“已移除”的提示）。
- **无侵入**：不改 App、不注入进程、不 hook；停用、卸载或 `action.sh stop` / `pause` 都会迁回进程并还原系统策略。

> 本项目为面向 DSHA 的社区配套模块，与 DSH-APP 上游无隶属关系。**v4.0.0 尚未在真机上刷入验证**，详见[已知限制](#已知限制)。

## 与原 v3.3.0 的变化

| 项目 | v3.3.0 | v4.0.0 |
|---|---|---|
| 交互方式 | 管理器内图形界面（WebUI） | **无图形界面**，仅 root 命令行 `action.sh` |
| 极硬 cgroup 迁移 | 需手动开启的 expert 模式 | **默认开启**（`MIGRATE_UID_CGROUP=1`） |
| cgroup 目标路径 | 写死 `uid_0` 根布局 | 按 `/proc/<pid>/cgroup` 实测派生 `uid_0` 兄弟 cgroup；失败退回根 cgroup 并记日志 |
| 迁移/释放校验 | 写成功即认为成功 | **写后回读校验** `/proc/<pid>/cgroup`；失败记日志并视为未成功 |
| 前台服务观察 | 读取前台服务状态并回写 | **移除**（模块不关心前台服务状态，也不再观察） |
| 自适应省电 | 直接关整机全局省电 | **默认只做 App 级豁免**；`OPT_GLOBAL_POWER=1` 才会关全局，且先记录原值、恢复时还原 |
| standby bucket | 每次强制 active | 5（exempted）/10（active）视为达标**不降级**；其余记录原名到 `.orig_standby_bucket` 再升 active；`never` 不可还原 |
| 系统策略 | 每 10 分钟重刷、5 项 appops | 4 项有效 appops（`RUN_IN_BACKGROUND`、`RUN_ANY_IN_BACKGROUND`、`START_FOREGROUND`、`WAKE_LOCK`）；**60 秒漂移检查** + **600 秒全量重刷** |
| 状态文件 | `state` 键值对 + `status.txt` 快照 | 不再写状态快照；`action.sh status/verify` 实时读取 |
| 日志 | 单文件 | `keepalive.log` 超 512 KiB 轮转为 `.old`；`app.log` 由 logcat 进程自带 `-r 512 -n 1` 轮转为 `app.log.1` |
| 配置热更新 | 保存后重启守护 | 守护每轮重读 `config.sh`，修改后 **20 秒内生效**（受 `INTERVAL` 影响） |
| 开关语义 | `ENABLED=0` 只是不启动策略 | `ENABLED=0` **等同暂停**：立即迁回进程、还原控制，守护保留等待改回 1 |
| 组件结构 | 缺少独立看门狗 | `post-fs-data → service → watchdog → keepalived(worker)` 四层，watchdog 每 5 秒检查并重启 worker |

## 工作原理

```
post-fs-data.sh   建目录、清空 keepalive.log、清理上一轮运行时状态
                  （保留 .orig_*、.app_uid、.cgroup_prefix 等还原用标记）
        ↓
service.sh        等 sys.boot_completed（最多 600 秒）→ 加载 config.sh →
                  **总是**启动 watchdog（是否真正防护由 worker 按 ENABLED/.paused 决定）→
                  回写 module.prop 的 description 展示版本/守护/极硬/ENABLED 摘要
        ↓
watchdog.sh       每 5 秒检查 worker 是否存活；不在则立即启动，之后每次重启
                  记日志 worker restart #N（worker not running）
        ↓
keepalived.sh     常驻 worker（默认每 20 秒一轮）：
                  重读并校验 config.sh → 判定模式（active / paused / disabled）→
                  active：解冻 cgroup → 锁 oom_score_adj → cgroup 迁移或迁回 →
                           解冻 → 保护自身 → 首次或每 600 秒全量策略 + phantom →
                           每 60 秒漂移检查 → 同步 logcat 采集（OPT_LOGCAT）
                  paused / disabled：迁回进程、还原 standby/全局省电/Doze，不写策略
```

- **service.sh 不看 ENABLED 决定是否启动**：即使 `ENABLED=0` 也会启动守护，这样把配置改回 `1` 后下一轮即可自动恢复防护，无需重启。
- **不拉起 App**：整条链路只在 `/proc` 里查找 `dsh.android.client` 主进程（`argv[0]` 精确匹配）及其关联进程（`dsh.android.client:*` 或命令行含 `libproot.so`），找不到就记 `app gone (main pid missing)` 并继续轮询。进程扫描先用 shell 内建 `read` 读 `/proc/<pid>/comm` 粗筛（shell/proot/logcat 或与包名片段匹配），只对候选进程解析完整 cmdline，避免真机数百进程时每轮几十秒的扫描开销。
- **单实例**：watchdog 用目录锁 `.wd.lock` 防止重复启动；worker 启动时只读 `keepalived.pid` 并用 `pid_is_script` 校验该 PID（不扫描进程表，避免子 shell 继承 cmdline 造成自匹配），发现已有同脚本进程在跑则记日志 `another worker is already running (pid ...), exiting` 后退出；`start_daemon` 在 watchdog 已运行时直接返回，不会重复启动。

## 防线

每轮 active 模式维护以下防线（除注明外均为默认开启）：

1. **phantom 限制解除**（`DISABLE_PHANTOM_LIMIT=1`）
   - `device_config put activity_manager max_phantom_processes 2147483647`
   - `settings put global settings_enable_monitor_phantom_procs false`
   - 写完回读确认；值已达标则不重复写；失败只记一次日志。
   - 作用：避免 AM 的 phantom process 清理把容器里的 `sh` 连坐杀掉。
2. **极硬 cgroup 迁移**（`MIGRATE_UID_CGROUP=1`，默认）
   - 把 DSHA 主进程与关联进程从 App 的 `uid_<uid>` cgroup 迁到同一层级下的 `uid_0` 兄弟 cgroup（无法定位时退回根 cgroup 的 `cgroup.procs`）。
   - 迁移后 AM 按 uid 执行的 `killProcessGroup` / force-stop 打不到这些进程（详见下方“极硬模式与代价”）。
   - 写后回读 `/proc/<pid>/cgroup` 校验，校验失败按失败处理并记日志；已经在 `uid_0` 里的进程跳过。
3. **oom_score_adj 锁**（`OOM_ADJ=-1000`）
   - 对主进程、`:shizuku` 子进程、`libproot.so` 进程写 `oom_score_adj`；`-1000` 表示 LMK/内核 OOM 免疫。
   - 守护自身进程的 `oom_score_adj` 也会写为同一值。
4. **cgroup 解冻**（`UNFREEZE_CGROUP=1`）
   - 把进程所在 cgroup 目录及父目录的 `cgroup.freeze` 置 0（本机 `use_freezer=false`，仅作兜底）。
5. **appops 4 项**（每 60 秒检查漂移，每 600 秒全量重刷）
   - `RUN_IN_BACKGROUND`、`RUN_ANY_IN_BACKGROUND`、`START_FOREGROUND`、`WAKE_LOCK` 全部 `allow`。
6. **Doze 白名单**
   - `dumpsys deviceidle whitelist +dsh.android.client`；漂移检查不查该项，随 600 秒全量重刷。
7. **standby bucket 不降级**
   - 读 `am get-standby-bucket`：5（exempted）/10（active）视为达标，**不动**；20/30/40/45 先记录原 bucket 名到 `.orig_standby_bucket`（只记第一次），再 `set-standby-bucket active`；未知 bucket 记日志跳过；原始为 `never` 时暂停/卸载不还原（记日志说明不可还原）。
8. **自适应省电 App 级豁免（默认）**
   - 默认 `OPT_GLOBAL_POWER=0`：不碰整机自适应省电，仅靠 appops / standby / Doze 白名单 / phantom 做 App 级豁免。
   - 设为 `1` 时才关闭全局自适应省电（`cmd power set-adaptive-power-saver-enabled false`）：先记录原值到 `.orig_global_power`，读不到原值则跳过并记日志；暂停/停用/卸载/改回 `0` 时按原值还原。
9. **Doze 整机开关（默认关）**
   - `OPT_DISABLE_DOZE=1` 时执行 `dumpsys deviceidle disable` 并写 `.doze_disabled` 标记；还原时执行 `dumpsys deviceidle enable` 并删除标记。

## 极硬模式与代价

v4 默认 `MIGRATE_UID_CGROUP=1`，属于“能用多硬就多硬”的取舍，使用前请明确知道代价：

- **迁移期间，系统对 DSHA 的「强行停止」和 AM 的按 uid kill 无效**：设置里的“强行停止”、厂商管家的“一键清理/强制停止”对已被迁到 `uid_0` 的进程打不到；进程可能继续运行。
- 其他副作用：应用进程统计、电量/流量归因、部分安全策略会因进程不在 `uid_<uid>` 而失准；LMK 压力会转移到其他应用（`oom_score_adj=-1000` 的固有代价）。
- **什么时候会迁回**：
  - `action.sh stop`：停止守护并把进程迁回 `uid_<uid>`、还原系统策略；
  - `action.sh pause`：写入 `.paused`，同样立即迁回并还原控制；
  - 卸载模块：`uninstall.sh` 停止守护、迁回、还原全部系统改动并删除 `/data/local/DshaKeepalive`；
  - `ENABLED=0`：worker 下一轮进入 disabled 模式，立即迁回并还原控制（等同暂停）；
  - `MIGRATE_UID_CGROUP=0`：worker 下一轮主动 `release_app` 迁回（仍保留 oom/解冻/策略）。
- **仍然挡不住的**：root 手动 `kill -9`、内核/厂商硬编码的 SIGKILL、进程自身退出。极硬模式**不包含任何拉起逻辑**，App 退出后不会被叫回来。
- 不想承担极硬代价时：把 `config.sh` 里 `MIGRATE_UID_CGROUP=0`，20 秒内生效。

## 恢复：如何真正关掉它

| 操作 | 结果 |
|---|---|
| 在 App 内退出容器 / 终端 `exit` | 不受影响，`SIGTERM`/`SIGKILL` 照常生效 |
| 正常退出 App | **不会拉起**，日志记 `app gone (main pid missing)` |
| `action.sh pause` | 写 `.paused`：立即迁回进程并还原 standby/全局省电/Doze；守护保留，重启后 `.paused` 被清除（若 `ENABLED` 仍为 1 则恢复防护） |
| `action.sh resume` | 删除 `.paused`，下一轮（约 `INTERVAL` 秒内）自动恢复防护；守护没在跑时会提示 `action.sh start` |
| `action.sh stop` | 停止 watchdog/worker/logcat，迁回进程、还原控制；`action.sh start` 可重新启动 |
| `ENABLED=0` | 等同暂停：迁回并还原控制，不写策略；守护继续运行等待改回 `1`；**跨重启保留**，重启后仍停用 |
| 卸载模块 | `uninstall.sh` 停止守护、迁回进程、还原全部系统改动（appops 恢复 default、移除 Doze 白名单、删除 phantom 覆盖、恢复 standby/全局省电/Doze）并删除 `/data/local/DshaKeepalive` |
| 在管理器中禁用模块 | 下次开机不再执行本模块脚本（已写入的系统改动不会自动还原，建议先 `action.sh stop` 或直接卸载） |

## 安装

1. 从 [Releases](https://github.com/katiusu/dsha-keepalive/releases) 下载 `dsha-keepalive-v4.0.0.zip`（或用仓库内 `sh build.sh` 自行打包，需要 `python3`）。
2. KernelSU / ReSukiSU 管理器 → 模块 → 从本地安装 → 选择 zip。
   - 安装钩子 `customize.sh` 会结束旧版守护/日志采集进程（按命令行精确匹配脚本路径，不做模糊 `pkill`），创建 `/data/local/DshaKeepalive/Logs`（0700），并设置脚本权限 0755。
   - 安装阶段**不会**启动守护或 App。
3. **重启设备**后由 `service.sh` 在开机完成后启动 watchdog/worker。
4. 手动打开 DSHA（模块不会自启它）。
5. 在 root shell 里执行 `sh /data/adb/modules/dsha_keepalive/action.sh status` 查看状态。

> 升级时同样重启生效；`customize.sh` 会先结束旧守护进程。

## 卸载

- 在 KernelSU / ReSukiSU 管理器里卸载模块；`uninstall.sh` 会读当前 `config.sh`（不硬编码 PKG），停止守护、迁回 App 进程、还原全部系统策略并删除 `/data/local/DshaKeepalive`。
- 卸载后建议重启一次，确保不再有脚本被执行。

## action.sh 用法

只有 root 能执行；非 root 会输出 `需要 root：请在 KernelSU 模块页点「执行」或用 root shell 运行本脚本` 并退出 1。推荐在 KernelSU 模块页点「执行」或 root shell 里：

```sh
M=/data/adb/modules/dsha_keepalive
sh $M/action.sh              # 等价 status
sh $M/action.sh status       # 守护/进程/配置摘要/cgroup/最近 15 行日志
sh $M/action.sh start        # 启动 watchdog + worker
sh $M/action.sh stop         # 停止守护，迁回 App 进程并还原系统策略
sh $M/action.sh pause        # 暂停：写 .paused，迁回进程并还原控制（重启不保留）
sh $M/action.sh resume       # 移除 .paused，下一轮自动恢复保护
sh $M/action.sh restart      # 重启守护（保留 .paused）
sh $M/action.sh verify       # 自检各项防线与守护状态
sh $M/action.sh log 60       # 查看 keepalive.log 最近 60 行（默认 30，范围 1-1000）
sh $M/action.sh help         # 帮助
sh $M/action.sh expert       # 仅提示：v4 极硬已是默认，expert 已移除
```

命令失败（未知命令、`log` 参数非法、非 root 等）退出码为 1。

### 输出示例

说明：以下输出是在测试桩（fake `/proc`、mock Android 命令）环境下采集的示例，不是真机截图；编号、路径与状态会随设备不同。

**`action.sh status`**

```text
== dsha_keepalive 状态 ==
watchdog: [未运行]
worker:   [未运行]
logcat:   [未运行]
主进程(main): 2001
关联进程(aux): 无
ENABLED: 1 (启用)
paused: 否
配置: INTERVAL=20 OOM_ADJ=-1000 MIGRATE_UID_CGROUP=1 DISABLE_PHANTOM_LIMIT=1 OPT_LOGCAT=1 UNFREEZE_CGROUP=1 OPT_DISABLE_DOZE=0 OPT_GLOBAL_POWER=0
== 进程 cgroup ==
  pid 2001 -> /apps/uid_10430/pid_2001
== 最近 15 行日志 ==
2026-12-31 12:00:00 [keepalived] mode=active
2026-12-31 12:00:01 [keepalived] policy applied

提示：action.sh verify 查看防线；action.sh log [n] 看日志；action.sh help 看用法
```

**`action.sh verify`**

```text
== 自检 verify ==
-- 进程 / cgroup / oom_score_adj --
  pid 2001: oom_score_adj=0 cgroup=/apps/uid_10430/pid_2001
-- phantom --
  max_phantom_processes: 2147483647
  settings_enable_monitor_phantom_procs: false
-- standby / appops --
  standby bucket: 40 (rare)
  appop RUN_IN_BACKGROUND: allow
  appop RUN_ANY_IN_BACKGROUND: default
  appop START_FOREGROUND: default
  appop WAKE_LOCK: default
-- doze / adaptive power --
  doze whitelist: dsh.android.client
  adaptive power: true
-- daemon --
watchdog: [未运行]
worker:   [未运行]
```

**`action.sh pause`（部分进程未能迁回时）**

```text
已暂停保护（.paused 已写入，重启后不保留）；警告：部分进程未能迁回 cgroup（详见日志 /data/local/DshaKeepalive/Logs/keepalive.log）
```

**`action.sh stop`（全部迁回成功时）**

```text
守护已停止，进程已迁回 cgroup，系统策略已还原
```

**`action.sh resume`**

```text
已移除暂停标记 .paused：守护将在下一轮轮询（约 20 秒内）自动恢复保护
```

（若守护当前未运行，还会追加一行 `注意：守护当前未运行，请执行 action.sh start`。）

## 配置（`config.sh`）

位置：`/data/adb/modules/dsha_keepalive/config.sh`。所有开关 `1` = 开、`0` = 关。**没有 `BASE` 键**：基础目录固定为 `/data/local/DshaKeepalive`（仅测试可通过环境变量 `KL_BASE` 覆盖）。

| 键 | 默认 | 说明 |
|---|---|---|
| `ENABLED` | `1` | `1` = 正常防护；`0` = 停用（等同暂停：迁回进程、还原控制，守护保留并等待改回 1） |
| `PKG` | `dsh.android.client` | 目标应用，DSHA 专用；校验为合法 Android 包名（至少两段、仅字母数字下划线和点、每段以字母开头） |
| `INTERVAL` | `20` | 守护轮询间隔，秒，整数 5–3600（无前导 0） |
| `OOM_ADJ` | `-1000` | 受保护进程 `oom_score_adj`，整数 -1000..1000；`-1000` = LMK/内核 OOM 免疫 |
| `DISABLE_PHANTOM_LIMIT` | `1` | 解除 ActivityManager phantom process 限制（默认 32） |
| `UNFREEZE_CGROUP` | `1` | 持续把进程 cgroup 及其父目录 `cgroup.freeze` 置 0（兜底） |
| `MIGRATE_UID_CGROUP` | `1` | 极硬模式：迁移到 `uid_0` 兄弟 cgroup；代价与恢复见上文 |
| `OPT_DISABLE_DOZE` | `0` | `1` = 关闭整机 Doze（激进；带 `.doze_disabled` 标记，还原时重新 enable） |
| `OPT_GLOBAL_POWER` | `0` | `1` = 关闭整机自适应省电（记录原值、还原时恢复）；默认 0 只做 App 级豁免 |
| `OPT_LOGCAT` | `1` | `1` = 用单个 `logcat` 进程采集日志到 `Logs/app.log`；`0` = 停止采集并删除采集进程 pid 文件 |

配置语义：

- **每轮重读**：worker 每一轮都重新读取并校验 `config.sh`，修改后 **20 秒内生效**（`INTERVAL` 更大时最多一个轮询间隔）；`action.sh` 每次执行也会读取最新配置。
- **非法配置整体拒绝**：解析或校验失败时**不提交任何改动，保留上一份有效值**（开机时 `service.sh` 读到非法配置则回退到默认值），worker 日志只记一次 `config load failed (...)`。
- **解析规则**：`KEY=VALUE`；`#` 开头整行注释和行内 `#` 之后的内容会被去掉；值两端成对的单引号/双引号会去掉并 trim；未知键忽略；缺少 `=` 或键名非法视为畸形配置（整体拒绝）。`INTERVAL` 不允许前导 0、小数或负数。
- **重启语义**：`ENABLED=0` 写入文件后跨重启保留，重启后仍停用；`.paused` **不跨重启**（`post-fs-data.sh` 会清理），重启后若 `ENABLED=1` 自动恢复防护。
- `ENABLED=0` 与 `.paused` 的差别：`ENABLED=0` 是持久配置；`.paused` 是一次性临时暂停标记，`action.sh pause` 写入、`resume` 删除、重启清除。两者在 worker 里都进入非 active 模式（迁回进程 + 还原控制、不写策略）。

## 日志与状态文件

基础目录：`/data/local/DshaKeepalive`（权限 0700；仅测试用 `KL_BASE` 覆盖）。

| 路径 | 说明 |
|---|---|
| `Logs/keepalive.log` | 守护日志，行格式 `[YYYY-MM-DD HH:MM:SS] [tag] message`。每次写前检查，超过 512 KiB（524288 字节，测试可用 `KL_LOG_MAX` 覆盖）时重命名为 `keepalive.log.old` 并重新开始 |
| `Logs/app.log` | 单个 `logcat` 进程采集：`logcat -b main,system,events -v time -f app.log -r 512 -n 1 -s <tags>`。由 logcat 自身负责轮转，约 512 KiB 一份，轮转文件为 `Logs/app.log.1`；`OPT_LOGCAT=0` 时停止采集进程并删 pid 文件 |
| `keepalived.pid` / `watchdog.pid` / `applog.pid` | 守护、看门狗、日志采集进程 pid 文件（`post-fs-data` 清空，停止时删除） |
| `.wd.lock/` | watchdog 单实例目录锁（含 pid） |
| `.paused` | 暂停标记（`action.sh pause` 创建、`resume` 删除、重启清空） |
| `.orig_standby_bucket` | 原始 standby bucket 名，用于还原（`never` 不还原） |
| `.orig_global_power` | 整机自适应省电原值（`true` / `false`），仅 `OPT_GLOBAL_POWER=1` 时写入 |
| `.doze_disabled` | 整机 Doze 已被本模块关闭的标记 |
| `.app_uid` / `.cgroup_prefix` | 迁移记忆（App uid 与派生 cgroup 前缀），供迁回与跨重启自愈使用 |

`app.log` 采集的 tag 包括：`lmkd`、`ActivityManager`、`ActivityTaskManager`、`PowerKeeper`、`ActivityManagerService`、`lowmemorykiller`、`am_kill`、`am_proc_died`、`am_anr`、`am_force_stop`。

## cgroup 实测修正

v4 的 cgroup 处理按真机（Android 17 / HyperOS）布局修正，而非旧版假设的 `/sys/fs/cgroup/uid_0` 根层结构：

- **Android 17 实际布局**：应用进程的 cgroup 形如 `/apps/uid_<uid>/pid_<pid>`（挂在 `apps` 控制器下），并不是 `uid_0` 的直接子目录。
- **派生 `uid_0` 兄弟 cgroup**：读 `/proc/<pid>/cgroup` 的 `0::<path>` 行，匹配 `uid_<uid>` 段并把该段替换为 `uid_0`（例如 `/apps/uid_10430/pid_2001` → 目标 cgroup `/apps/uid_0`，写入 `/sys/fs/cgroup/apps/uid_0/cgroup.procs`）。`uid` 来自主进程 `status` 的 `Uid:` 行；配置变化时以实际进程为准。
- **失败退回根 cgroup**：目标 `uid_0` 目录创建失败或没有 `cgroup.procs` 时，退回根 cgroup（写 `/sys/fs/cgroup/cgroup.procs`），并记一次日志 `cgroup <path> unavailable under /sys/fs/cgroup, falling back to root cgroup`。
- **写后回读校验**：每次迁移/迁回写入后重新读 `/proc/<pid>/cgroup`，确认路径确实等于期望目标；不一致记 `migrate pid X verify failed: expected ... got ...` 或 `release pid X verify failed: got ...`，并按失败处理（迁回失败时不删除还原标记）。
- **仅支持 cgroup v2**：只解析 `/proc/<pid>/cgroup` 的 `0::` 行（v2 统一层级）；cgroup v1 设备无法识别，会走 `no cgroup v2 entry ... plain protection only`，仅剩 oom 与策略保护。
- **迁回逻辑**（`release_app`）：若进程已在 `uid_<uid>` 则跳过；若在 `uid_0` 或根 cgroup，则按记忆前缀（`.cgroup_prefix`、`/apps/` 推导）迁回 `<prefix>/uid_<uid>`；失败记日志并保留标记文件。
- **解冻**：对进程所在 cgroup 目录和其父目录（如 `.../pid_2001` 与 `.../uid_0`）尝试写 `cgroup.freeze=0`。

## 真机 shell 实测修正（Android 17 / mksh）

以下问题是在 Android 17 真机 root shell（`/system/bin/sh` 为 mksh）中运行测试套件发现的，已在 v4.0.0 代码中修正：

- **toybox `sed` 不支持 BRE 分支 `\|`**：读取全局自适应省电原值时 `sed 's/...\(true\|false\)...'` 在设备上返回空，导致相关测试失败；已改成两条独立替换（`adaptive=true` / `adaptive=false`），不再使用 `\|`。
- **进程扫描性能**：逐个 pid 起 `tr` 解析 cmdline 在真机数百进程下每次需 20–30 秒，超过 `INTERVAL=20`；已改为先用内建 `read` 读 comm 粗筛，仅对候选进程解析完整 cmdline。实测 `find_pids` 在真机（主进程 27321）上耗时从约 23 秒降到 1 秒内（`elapsed=0s`）。
- **comm 不能当包名用**：真机 DSHA 主进程 `/proc/<pid>/comm` 实测为 `.android.client`（被截断/改写），与包名不一致，因此 comm 只做粗筛，主进程仍以 `cmdline` 的 `argv[0] == dsh.android.client` 为准。
- **测试套件实机运行结果**：除需要 `python3` 的 `test_build` 外，其余 7 个测试文件在真机 root shell（mksh）下全部通过：`test_config 132`、`test_proc 46`、`test_cgroup 89`、`test_policy 217`、`test_worker 60`、`test_lifecycle 27`、`test_cli 65`（合计 PASS=636 FAIL=0）。测试使用临时目录与 mock，不写 `/data/local/DshaKeepalive`。

## 已知限制

- **v4.0.0 尚未在真机上刷入模块并经开机流程验证**：代码已通过本地（dash）与 Android 17 真机 root shell（mksh）自动化测试（fake `/proc`、fake cgroup、mock Android 命令与部分真实 `/proc` 生命周期测试），但 KernelSU/ReSukiSU 刷入后的真实开机启动、HyperOS 对 `apps/` cgroup 的写入权限与 SELinux 策略、`device_config`/`cmd`/`am` 实际输出格式、force-stop 免疫效果仍待实测确认。
- **force-stop 免疫仅靠回读校验**：模块无法真正拦截 AM 的 kill，只是把进程迁出 App uid cgroup 再读 `/proc/<pid>/cgroup` 确认写入生效；若 ROM 限制写入、回读不一致或采用其他回收路径（如按 pid 直接 kill、冻结、cgroup kill），可能仍被杀。
- **环境要求**：KernelSU 或 ReSukiSU + root；无 root 无法执行 `action.sh`、写 `oom_score_adj`、迁移 cgroup 或调用系统策略命令。系统需为 **Android 17 / HyperOS 实测基线**（Android 11+ 理论上具备 `oom_score_adj`/`device_config`/`doze` 等能力，但未验证）。
- **cgroup v1 不支持**：见上一节。
- **`SIGKILL` 无法拦截**：root 手动 `kill -9`、内核 OOM 之外的硬杀、进程自身崩溃/退出都无法阻止。
- **不负责拉起**：进程真的没了就没了；恢复由你手动打开 App 或客户端自身机制负责。
- **极硬模式的副作用**：迁移期间系统「强行停止」/AM kill 对 DSHA 无效，电量/统计/安全策略可能失准；LMK 压力转移到其他进程。
- **phantom 限制解除的副作用**：`max_phantom_processes` 抬到上限后，子进程回收保护变弱，其他应用的 phantom 进程也无法被及时清理。
- **`OPT_DISABLE_DOZE=1` / `OPT_GLOBAL_POWER=1` 有整机副作用**：会影响其他应用与整机续航，默认关闭；开启后会记录原值并在暂停/停用/卸载时还原。
- **`standby bucket` 原值为 `never` 时无法还原**：日志会写明 `original was never; not restorable, skip`。
- **修改 `INTERVAL` 后**生效时间最多为新旧轮询间隔加当前 sleep 余量；`OPT_LOGCAT` 在 worker 非 `--once` 的轮次末尾同步启停。
- **测试环境的 PRoot 会重置子进程 PATH**：这是测试脚本的限制（测试通过函数注入 mock），不影响真机运行。

## 故障排查

| 现象 | 排查 |
|---|---|
| 守护未运行 | `sh $M/action.sh status`；`cat /data/local/DshaKeepalive/Logs/keepalive.log`；`sh $M/action.sh start` |
| 修改配置没生效 | 确认 `config.sh` 语法合法（非法会被整体拒绝并保留上一份有效值）；看 `keepalive.log` 是否有 `config load failed`；等 20 秒（或一个 `INTERVAL`）再看 |
| 刚开机还没防护 | `service.sh` 会等 `sys.boot_completed=1`（最多 600 秒）后启动；看日志 `service.sh start` / `daemon started` |
| 仍被杀 | 查 `Logs/app.log` 的 `lmkd` / `am_kill` / `am_proc_died`；`action.sh verify` 确认 cgroup/oom/appops/phantom/standby；看 `keepalive.log` 是否出现 `falling back to root cgroup`、`not writable` 或 `verify failed` |
| 强行停止无效 | 预期行为：极硬模式迁移期间系统 force-stop 打不到；需要恢复时用 `action.sh stop` 或 `pause`，或把 `MIGRATE_UID_CGROUP=0` |
| 无法暂停/迁回 | 看 `keepalive.log` 中 `release pid ... failed` 的原因（`not writable` / `cannot write` / `verify failed`）；检查目标 `uid_<uid>` cgroup 是否存在及权限 |
| 暂停后重启又生效了 | `.paused` 不跨重启（`post-fs-data.sh` 清除）；需要跨重启停用请设 `ENABLED=0` |
| `action.sh` 提示需要 root | 非 root shell 无法操作；请在 KernelSU/ReSukiSU 模块页点「执行」或用 root shell |

## 测试

```sh
sh tests/run.sh     # dash 下同样可运行，不需要 root，使用临时 KL_BASE / KL_PROC_ROOT / KL_CGROUP_ROOT
```

测试会顺序运行 `tests/test_*.sh`，每个测试在独立子进程中执行并在临时目录运行、结束清理；覆盖配置解析、进程判定、cgroup 迁移/迁回与回退日志、系统策略、worker 的 `--once`/daemon 行为、守护生命周期、`action.sh` CLI 与打包结果。

本地结果：`tests=8 PASS=752 FAIL=0`（dash，含 `test_build`）。真机（Android 17 / mksh）除 `test_build`（设备无 `python3`）外 7 个测试文件全部通过（PASS=636 FAIL=0），可用 `TMPDIR=/data/local/tmp/<临时目录> sh tests/run.sh` 或逐个运行；测试结束会清理自己的临时目录与进程。

## 仓库与上游

- 本模块仓库：<https://github.com/katiusu/dsha-keepalive>
- 配套客户端（上游）：<https://github.com/DSH-APP/DSHA>
- 结构参考：[droidspaces](https://github.com/ravindu644/Droidspaces-OSS)

## 免责声明

本项目按“现状”提供，不附带任何明示或暗示的担保。修改 `oom_score_adj`、cgroup 归属、appops、Doze 白名单、standby bucket、phantom 限制或整机省电/Doze 开关可能影响设备稳定性、续航、其他应用行为与厂商策略；极硬模式下系统「强行停止」对 DSHA 无效是已知且预期的代价。请在理解上述机制与风险后自行决定是否使用，并自行承担由此产生的后果。本项目与 DSH-APP 上游、KernelSU/ReSukiSU 及设备厂商均无隶属关系。

## 许可

[MIT](LICENSE) © 2026 远方缘分的天空
