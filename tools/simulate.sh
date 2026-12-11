#!/bin/sh
#
# 在 macOS / Linux 上模拟路由器环境，跑一遍插件的
# 解压 → 安装 → 启动 → 状态 → 停止 → 网页提交 → 卸载 全流程。
#
# 路由器上这些命令是固件自带的，电脑上没有，所以全部用桩（stub）替代：
#   nvram   读机型信息
#   dbus    键值存储（软件中心用它记安装状态和插件配置）
#   logger  系统日志
#   usleep  微秒级 sleep（BusyBox 有，macOS 没有）
#
# 核心手法：把脚本里的 /koolshare 前缀替换成沙盒路径后原样执行，
# 逻辑与真机完全一致，文件只落在 $SANDBOX 里，不碰你的系统目录。
#
# 用法:
#   sh tools/simulate.sh              # 默认 demoapp
#   KEEP_SANDBOX=1 sh tools/simulate.sh   # 保留沙盒便于排查

MODULE="${1:-demoapp}"
# 模拟的平台：hnd（内核 4.1）或 arm384（内核 2.6），用于验证双平台判定
SIM_PLATFORM="${SIM_PLATFORM:-hnd}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SANDBOX=$(mktemp -d /tmp/kssim-XXXXXX)
KS="$SANDBOX/koolshare"
STUB="$SANDBOX/stub"
WORK="/tmp/kssim_pkg_$$"

[ -n "$KEEP_SANDBOX" ] && echo "沙盒: $SANDBOX"

cleanup() {
	pkill -f "$KS/bin/$MODULE" 2>/dev/null || true
	rm -rf "$WORK"
	[ -n "$KEEP_SANDBOX" ] || rm -rf "$SANDBOX"
}
trap cleanup EXIT

mkdir -p "$KS/bin" "$KS/res" "$KS/scripts" "$KS/webs" "$KS/init.d" "$KS/configs" "$STUB" "$WORK" \
	"$SANDBOX/var/lock" "$SANDBOX/upload"
touch "$STUB/skipd"
chmod 755 "$STUB/skipd"

# ---------------------------------------------------------------- 桩程序
case "$SIM_PLATFORM" in
arm384) SIM_MODEL="RT-AC88U"; SIM_KERNEL="2.6.36.4"; SIM_EXT="384.19_koolshare" ;;
*)      SIM_MODEL="RT-AX86U"; SIM_KERNEL="4.1.27";   SIM_EXT="386.1_koolshare" ;;
esac

cat >"$STUB/nvram" <<EOF
#!/bin/sh
[ "\$1" = "get" ] || exit 0
case "\$2" in
	odmpid)    echo "" ;;
	productid) echo "$SIM_MODEL" ;;
	extendno)  echo "$SIM_EXT" ;;
	sc_skin)   echo "ASUSWRT" ;;
	*)         echo "" ;;
esac
EOF

cat >"$STUB/uname" <<EOF
#!/bin/sh
case "\$1" in
-r) echo "$SIM_KERNEL" ;;
-m) echo "armv7l" ;;
-o) echo "GNU/Linux" ;;
*) /usr/bin/uname "\$@" ;;
esac
EOF

cat >"$STUB/dbus" <<EOF
#!/bin/sh
DB="$SANDBOX/dbus.txt"
touch "\$DB"
case "\$1" in
get)
	grep -m1 "^\$2=" "\$DB" 2>/dev/null | cut -d= -f2-
	;;
set)
	key=\$(echo "\$2" | cut -d= -f1)
	val=\$(echo "\$2" | cut -d= -f2-)
	grep -v "^\${key}=" "\$DB" >"\$DB.tmp" 2>/dev/null || true
	echo "\${key}=\${val}" >>"\$DB.tmp"
	mv "\$DB.tmp" "\$DB"
	;;
remove)
	grep -v "^\$2=" "\$DB" >"\$DB.tmp" 2>/dev/null || true
	mv "\$DB.tmp" "\$DB" 2>/dev/null || true
	;;
export)
	grep "^\$2" "\$DB" 2>/dev/null | sed 's/^/export /'
	;;
list)
	cat "\$DB" 2>/dev/null
	;;
esac
EOF

cat >"$STUB/logger" <<'EOF'
#!/bin/sh
exit 0
EOF

cat >"$STUB/usleep" <<'EOF'
#!/bin/sh
sleep 0.05
EOF

cat >"$STUB/pidof" <<'EOF'
#!/bin/sh
# macOS 没有 pidof，用 pgrep 模拟 BusyBox 的行为
pgrep -x "$1" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'
EOF

cat >"$STUB/flock" <<'EOF'
#!/bin/sh
# macOS 没有 flock，退化为空操作：模拟是单进程的，不存在真并发
exit 0
EOF

chmod +x "$STUB"/*

export PATH="$STUB:$PATH"
export KSROOT="$KS"
export SIM_RESP="$SANDBOX/resp.txt"
: >"$SIM_RESP"

# arm384 的软件中心是 1.5 代 api，有 ks_app_install.sh；平台判定靠它区分 arm380/arm384
case "$SIM_PLATFORM" in
arm384) touch "$KS/scripts/ks_app_install.sh" ;;
esac

# ---------------------------------------------------------------- base.sh
cat >"$KS/scripts/base.sh" <<EOF
#!/bin/sh
export KSROOT=$KS
export PERP_BASE=\$KSROOT/perp
export PATH=\$KSROOT/bin:\$KSROOT/scripts:\$PATH
export LANIP=127.0.0.1
_LOG() { logger \$1; }
http_response() { echo "\$@" >>"$SIM_RESP"; }
EOF

pass=0
failed=0
check() {
	if [ "$1" = "$2" ]; then
		printf '  [OK]   %s\n' "$3"
		pass=$((pass + 1))
	else
		printf '  [FAIL] %s（期望 %s，实际 %s）\n' "$3" "$2" "$1"
		failed=$((failed + 1))
	fi
}

echo
echo "== 1. 解压安装包 =="
rm -rf "$WORK/$MODULE"
tar -zxf "$ROOT/$MODULE.tar.gz" -C "$WORK"
check "$(tr -d '\n' <"$WORK/$MODULE/version")" "$(tr -d '\n' <"$ROOT/$MODULE/version" 2>/dev/null || tr -d '\n' <"$ROOT/$MODULE/version")" "包内 version 可读"

# 模拟「装到路由器上」：把包里的 /koolshare 前缀指向沙盒
PKG="$WORK/$MODULE"
for f in "$PKG/install.sh" "$PKG/uninstall.sh" "$PKG"/scripts/*.sh; do
	[ -f "$f" ] || continue
	sed -e "s#/koolshare#$KS#g" \
	    -e "s#/var/lock#$SANDBOX/var/lock#g" \
	    -e "s#/tmp/upload#$SANDBOX/upload#g" \
	    -e "s#/usr/bin/skipd#$STUB/skipd#g" "$f" >"$f.sim"
	mv "$f.sim" "$f"
	chmod 755 "$f"
done

echo
echo "== 2. 运行 install.sh =="
sh "$PKG/install.sh" >"$SANDBOX/install.log" 2>&1
check "$?" "0" "install.sh 退出码为 0"
check "$([ -x "$KS/bin/$MODULE" ] && echo yes)" "yes" "bin installed and executable"
check "$([ -f "$KS/webs/Module_$MODULE.asp" ] && echo yes)" "yes" "网页已安装到 webs/"
check "$([ -f "$KS/scripts/uninstall_$MODULE.sh" ] && echo yes)" "yes" "卸载脚本已就位"
check "$([ -L "$KS/init.d/M72$MODULE.sh" ] && echo yes)" "yes" "开机启动链接已创建"
check "$(dbus get softcenter_module_${MODULE}_install)" "1" "dbus 标记已安装"
check "$(dbus get softcenter_module_${MODULE}_version)" "$(tr -d '\n' <"$PKG/version")" "dbus 版本号正确"
EXPECT_TITLE=$(python3 -c "import json;print(json.load(open('$ROOT/config.json.js'))['title'])" 2>/dev/null || echo "")
check "$(dbus get softcenter_module_${MODULE}_title)" "$EXPECT_TITLE" "dbus 标题已写入"
check "$(dbus get ${MODULE}_interval)" "10" "首次安装写入默认配置"

echo
echo "== 3. 启动插件 =="
dbus set ${MODULE}_enable=1
dbus set ${MODULE}_interval=1
sh "$KS/scripts/${MODULE}_config.sh" start >"$SANDBOX/start.log" 2>&1 || true
sleep 2
PID=$(cat "$KS/configs/$MODULE/$MODULE.pid" 2>/dev/null)
check "$([ -n "$PID" ] && kill -0 "$PID" 2>/dev/null && echo running)" "running" "进程已启动 pid=$PID"

echo
echo "== 4. 状态脚本 =="
: >"$SIM_RESP"
sh "$KS/scripts/${MODULE}_status.sh" 1 >/dev/null 2>&1
check "$(grep -c '运行正常' "$SIM_RESP" 2>/dev/null | head -1)" "1" "状态脚本报告运行正常"

echo
echo "== 5. 停止插件 =="
sh "$KS/scripts/${MODULE}_config.sh" stop >"$SANDBOX/stop.log" 2>&1 || true
sleep 1
check "$([ -n "$PID" ] && kill -0 "$PID" 2>/dev/null && echo alive)" "" "进程已停止"

echo
echo "== 6. 网页提交（web_submit） =="
dbus set ${MODULE}_enable=0
sh "$KS/scripts/${MODULE}_config.sh" web_submit web_submit >/dev/null 2>&1 || true
check "$(tail -1 "$SANDBOX/upload/${MODULE}_log.txt" 2>/dev/null)" "XU6J03M6" "日志以 XU6J03M6 结尾（前端据此结束轮询）"

echo
echo "== 7. 卸载 =="
sh "$KS/scripts/uninstall_$MODULE.sh" >"$SANDBOX/uninstall.log" 2>&1 || true
check "$([ -e "$KS/bin/$MODULE" ] && echo yes)" "" "主程序已删除"
check "$([ -e "$KS/webs/Module_$MODULE.asp" ] && echo yes)" "" "网页已删除"
check "$([ -e "$KS/init.d/M72$MODULE.sh" ] && echo yes)" "" "开机启动链接已删除"
check "$(dbus get softcenter_module_${MODULE}_install)" "" "dbus 安装标记已清除"
check "$(dbus get ${MODULE}_interval)" "" "dbus 插件配置已清除"

echo
echo "======================================"
echo "通过 $pass 项，失败 $failed 项"
if [ "$failed" -ne 0 ]; then
	echo "失败详情："
	echo "--- install.log ---"
	tail -30 "$SANDBOX/install.log" 2>/dev/null
	exit 1
fi
echo "全部通过。"
