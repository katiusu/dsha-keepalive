# dsha_keepalive 配置（v4.0.0）
# 修改后无需重启：守护每 20 秒重读本文件并校验；非法配置整体拒绝（保留上一份有效配置）并写入日志。
# 所有开关：1 = 开，0 = 关。
# 本模块绝不拉起 App；App 不在时只记日志。

# 1 = 正常防护；0 = 模块停用（等同暂停：释放迁移、还原控制，守护保留并等待改回 1）
ENABLED=1

# 目标应用（DSHA 专用；一般不需要改）
PKG=dsh.android.client

# 守护轮询间隔（秒，整数 5–3600）
INTERVAL=20

# 受保护进程的 oom_score_adj（整数 -1000..1000；-1000 = LMK/内核 OOM 免疫）
OOM_ADJ=-1000

# 解除 ActivityManager 的 phantom process 限制（默认 32，会连带杀掉容器里的 sh）
DISABLE_PHANTOM_LIMIT=1

# 持续把 DSHA 进程所在 cgroup 里的 freeze 置 0（本机 use_freezer=false，仅作兜底）
UNFREEZE_CGROUP=1

# 极硬模式（默认开）：把 DSHA 进程迁出 App uid cgroup，使 AM 的 killProcessGroup / force-stop 打不到
# 代价：迁移期间系统「强行停止」对该 App 无效；action.sh stop/pause/卸载/ENABLED=0 会迁回
# 仅支持 cgroup v2；按 /proc/<pid>/cgroup 派生 uid_0 兄弟 cgroup，失败回退根 cgroup 并记日志
MIGRATE_UID_CGROUP=1

# 1 = 关整机 Doze（激进，默认关）
OPT_DISABLE_DOZE=0

# 1 = 关整机自适应省电（全局副作用；默认 0，仅做 App 级豁免）
# 开启前记录原值，暂停/停用/卸载/改回 0 时还原
OPT_GLOBAL_POWER=0

# 1 = 用单个 logcat 进程采集 lmkd/am_kill/am_proc_died/powerkeeper 等日志到 Logs/app.log
# 由 logcat 自带轮转（-r 512 -n 1，约 512KiB 一份）；0 = 停止采集
OPT_LOGCAT=1
