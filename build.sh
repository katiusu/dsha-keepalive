#!/bin/sh
# dsha_keepalive v4 - 打包可刷入的 KernelSU/ReSukiSU 模块 zip
# 白名单打包（仅模块运行所需文件）；zip 根直接放文件；.sh 0755，其余 0644。
set -e
cd "$(dirname "$0")"

OUT_DIR=${OUT_DIR:-$(pwd)}
VER=$(sed -n 's/^version=//p' module.prop | head -n 1)
[ -n "$VER" ] || { echo "build.sh: version not found in module.prop" >&2; exit 1; }
OUT="$OUT_DIR/dsha-keepalive-${VER}.zip"
mkdir -p "$OUT_DIR"

python3 - "$OUT" <<'PY'
import os
import sys
import zipfile

out = sys.argv[1]
whitelist = [
    "module.prop",
    "config.sh",
    "common.sh",
    "post-fs-data.sh",
    "service.sh",
    "keepalived.sh",
    "watchdog.sh",
    "action.sh",
    "customize.sh",
    "uninstall.sh",
]
missing = [name for name in whitelist if not os.path.isfile(name)]
if missing:
    sys.stderr.write("build.sh: missing whitelisted files: " + " ".join(missing) + "\n")
    sys.exit(1)

tmp = out + ".tmp"
with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as z:
    for name in whitelist:
        mode = 0o755 if name.endswith(".sh") else 0o644
        zi = zipfile.ZipInfo(name)
        zi.create_system = 3
        zi.external_attr = (0o100000 | mode) << 16
        zi.compress_type = zipfile.ZIP_DEFLATED
        with open(name, "rb") as f:
            z.writestr(zi, f.read())
os.replace(tmp, out)

with zipfile.ZipFile(out) as z:
    print("contents of " + os.path.basename(out) + ":")
    for info in z.infolist():
        mode = (info.external_attr >> 16) & 0o777
        print("  %04o  %8d  %s" % (mode, info.file_size, info.filename))
print("%s  %d bytes" % (out, os.path.getsize(out)))
PY
