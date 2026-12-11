#!/bin/sh
#
# 交叉编译主程序为 ARM 32 位静态二进制（hnd / arm384 通用）
#
# 为什么必须 32 位 + 静态：
#   * arm384 平台（RT-AC88U 等）是 armv7l，只能跑 32 位
#   * hnd/axhnd 虽然内核 64 位，但 userspace 几乎都是 32 位
#   * 动态链接会遇到不同固件 glibc 版本不一致，官方插件全部静态链接
#
# 用法:
#   sh tools/build_bin.sh                 # 编译 ./main.go 到 <module>/bin/<module>
#   sh tools/build_bin.sh ./src           # 指定 Go 源码目录
#
# 前提:
#   * 本机装了 Go（brew install go / 官网下载）
#   * Go 1.20+ 自带 ARM 交叉编译，不需要额外工具链
#
# 不用 Go 的话，C/C++ 用博通工具链：
#   hnd   : crosstools-arm-gcc-5.3-linux-4.1-glibc-2.22-binutils-2.25
#   axhnd : crosstools-arm-gcc-5.5-linux-4.1-glibc-2.26-binutils-2.28.1
#   来源  : https://github.com/RMerl/am-toolchains/tree/master/brcm-arm-hnd

set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC_DIR="${1:-$ROOT}"
MODULE=$(python3 -c "import json;print(json.load(open('$ROOT/config.json.js'))['module'])")

# 构建缓存默认放仓库内 .buildtmp/：本机沙盒下 /Users/<user>/Library 不可写。
# 目录必须先建出来，否则 go 直接报 "creating work dir ... no such file or directory"
# —— 2026-12-10 就因为清理了缓存目录，编译失败而调用方用 `| tail` 吞掉退出码，
# 打出一个不含二进制的包。现在不管谁调用，脚本自己保证目录存在。
export GOCACHE="${GOCACHE:-$ROOT/.buildtmp/gocache}"
export GOTMPDIR="${GOTMPDIR:-$ROOT/.buildtmp/gotmp}"
mkdir -p "$GOCACHE" "$GOTMPDIR"

if [ ! -d "$SRC_DIR" ]; then
	echo "错误：源码目录不存在：$SRC_DIR"
	exit 1
fi

# 用 type 而不是 command -v：ash/BusyBox 上没有 command -v，
# 本脚本也可能在路由器上跑（比如现场重编），统一用 POSIX 内建。
if ! type go >/dev/null 2>&1; then
	cat <<EOF
错误：本机没有安装 Go。

安装方式：
  brew install go
  或从 https://go.dev/dl/ 下载

如果你不想用 Go，可以：
  1. 用博通工具链交叉编译 C/C++（见本文件顶部注释）
  2. 或者直接写 shell 脚本当主程序（模板自带的 bin/$MODULE 就是）
  3. 或者从开源项目下载现成的 ARM 静态二进制
     注意必须满足：ELF 32-bit LSB, ARM, statically linked
     用 \`file 你的程序\` 确认
EOF
	exit 1
fi

echo "==> Go 版本：$(go version)"
echo "==> 模块：$MODULE"
echo "==> 源码：$SRC_DIR"

OUT="$ROOT/$MODULE/bin/$MODULE"
mkdir -p "$ROOT/$MODULE/bin"

# 版本号单一来源（A3）：从 config.json.js 取，注入 main.Version。
# 原版只用了 -s -w，没注入版本，导致 `checkin version` 永远打印源码里写死的
# 旧版本号（0.1.1），而插件包是 0.2.4 —— 真机排查时会被误导成「装的是旧版」。
PKG_VERSION=$(python3 -c "import json;print(json.load(open('$ROOT/config.json.js'))['version'])")
echo "==> 版本号：$PKG_VERSION"

cd "$SRC_DIR"

# 先删旧产物再编译。
# 不删的话 go build 会原地截断一个**已 UPX 压缩**的文件，
# 而 UPX 拒绝处理「已经是 UPX 格式」的输入，压缩步骤会静默失败，
# 结果包里的二进制停留在未压缩的 5.4M——体积翻三倍，且只有一行警告。
rm -f "$OUT"

# GOARM=7 对应 armv7l（arm384 平台），hnd 平台向下兼容
# CGO_ENABLED=0 是硬性要求：开 cgo 就会动态链接，换固件就挂
echo "==> 编译 GOOS=linux GOARCH=arm GOARM=7 CGO_ENABLED=0"
GOOS=linux GOARCH=arm GOARM=7 CGO_ENABLED=0 \
	go build -trimpath -ldflags "-s -w -X main.Version=$PKG_VERSION" -o "$OUT" .

chmod 755 "$OUT"

# UPX 压缩（可选）：jffs 分区空间紧张，未压缩 5.4M 太占地方。
# 实测 --best --lzma 可压到 27.8%（1.5M），比上一版 2.1M 还小。
# 找不到 upx 时**不失败**：压缩是体积优化，不是正确性要求，
# 但必须把「没压缩」和真实大小打出来，别让人以为包里就是这么大。
if type upx >/dev/null 2>&1; then
	echo "==> UPX 压缩"
	BEFORE=$(wc -c <"$OUT")
	upx --best --lzma -q "$OUT" >/dev/null 2>&1 || echo "    警告：UPX 压缩失败，保留未压缩产物"
	AFTER=$(wc -c <"$OUT")
	echo "    $BEFORE -> $AFTER 字节"
else
	echo "==> 未找到 upx，跳过压缩（产物为未压缩大小）"
	echo "    安装：brew install upx / 或从 github.com/upx/upx 下载"
fi

echo
echo "==> 产物信息"
ls -lh "$OUT" | awk '{print "    大小: "$5}'
file "$OUT" | sed 's/^/    /'

echo
# 校验：必须是 ARM 32 位静态链接
if file "$OUT" | grep -q "ELF 32-bit.*ARM.*statically linked"; then
	echo "==> 校验通过：ARM 32 位静态链接，hnd 和 arm384 平台都能跑"
else
	echo "==> 警告：产物不是 ARM 32 位静态链接！"
	echo "    如果用了 cgo 或第三方库引入动态依赖，在路由器上会报 not found"
	exit 1
fi

echo
echo "==> 下一步：python3 build.py"
