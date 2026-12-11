#!/bin/sh
#
# checkin 插件沙盒仿真验证脚本
#
# 目的：在 macOS / Linux 上把 checkin 插件的「脚本层」全流程跑一遍，
#       断言 32 项行为，任何一项失败即退出码 1。
#
# ======================================================================
# 重要限制：本脚本不验证签到逻辑，只验证脚本层
# ======================================================================
#   $KSROOT/bin/checkin 是 Go 交叉编译出的 Linux ARM 二进制，
#   在 macOS 上无法执行（Exec format error）。
#   所以本仿真器不执行它，而是把它替换成同名的 shell 桩脚本，
#   桩的行为：写 pidfile、后台空转、响应 SIGTERM，
#             并对 presets / version / status / run 子命令返回固定文本。
#
#   => 因此本脚本验证的是 install.sh / uninstall.sh / checkin_config.sh /
#      checkin_status.sh / checkin_tasks.sh 这些 shell 脚本的编排逻辑、
#      dbus 键约定、文件权限、启停流程、日志协议，
#      以及脚本结果是否真的 POST 到了 httpdb 的 /_resp/<id>；
#   => 不验证、也不可能验证：Go 程序的签到抓取、Cookie 解析、
#      调度算法、state.json 写入、presets 的真实内容。
#
# ======================================================================
# 手法
# ======================================================================
#   1. mktemp -d 建沙盒根目录，插件按 /koolshare 布局「安装」进去
#   2. 路由器固件自带的命令全部用桩替代：nvram / dbus / pidof / flock /
#      logger / usleep / killall
#   3. base.sh 按固件原样复刻（http_response 是 curl POST 到 3030 端口），
#      再起一个 python3 进程扮演 httpdb 接收 /_resp/<id>，断言回传路径与正文。
#      这一层是必需的：早先版本把 http_response 桩成「往文件追加一行」，
#      结果回传方向写反了也能全绿，真机却完全不通。
#   4. 插件源码目录 checkin/ 只读：先 cp 到 $WORK 再 sed 改写副本。
#      原目录一个字节都不动。
#
# 用法:
#   sh tools/simulate_checkin.sh
#   KEEP_SANDBOX=1 sh tools/simulate_checkin.sh   # 保留沙盒排查

# 本脚本在 <项目根>/tools/ 下，插件本体在 <项目根>/checkin/。
# 迁移自 ksplugin/tools/ 后必须指向新根：指向旧根时它会全绿，
# 但验证的是旧目录的旧代码——那是「静默说谎」，比失败更危险。
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PKG_SRC="$ROOT/checkin"
SANDBOX=$(mktemp -d /tmp/ksim-checkin-XXXXXX) || exit 1
KS="$SANDBOX/koolshare"
STUB="$SANDBOX/stub"
WORK="$SANDBOX/work"
UPLOAD="$SANDBOX/upload"
LOCKDIR="$SANDBOX/var/lock"
DB="$SANDBOX/dbus.txt"
RESP="$SANDBOX/resp.txt"
WRAP="$SANDBOX/wrapped"   # 按 httpdb 真实模板包好之后的原始响应体，每请求一个文件
LOG="$SANDBOX/run.log"
HTTPDB_PID=""

if [ -n "$KEEP_SANDBOX" ]; then
	echo "沙盒: $SANDBOX"
else
	echo "沙盒: $SANDBOX"
fi

cleanup() {
	# 桩主程序是后台 sleep 循环，必须显式收掉，否则沙盒删了进程还在
	STUBPID=$(cat "$KS/configs/checkin/checkin.pid" 2>/dev/null)
	[ -n "$STUBPID" ] && kill "$STUBPID" 2>/dev/null
	for p in $(pgrep -f "$KS/bin/checkin" 2>/dev/null); do
		kill -9 "$p" 2>/dev/null
	done
	# 假 httpdb 接收端
	[ -n "$HTTPDB_PID" ] && kill "$HTTPDB_PID" 2>/dev/null
	for p in $(pgrep -f "$SANDBOX/httpdb_recv.py" 2>/dev/null); do
		kill -9 "$p" 2>/dev/null
	done
	if [ -n "$KEEP_SANDBOX" ]; then
		echo "沙盒保留在: $SANDBOX"
	else
		rm -rf "$SANDBOX"
	fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

[ -d "$PKG_SRC" ] || {
	echo "找不到插件目录: $PKG_SRC"
	exit 1
}

mkdir -p "$KS/bin" "$KS/res" "$KS/scripts" "$KS/webs" "$KS/init.d" "$KS/configs" \
	"$STUB" "$WORK" "$UPLOAD" "$LOCKDIR" "$SANDBOX/tmp" "$KS/perp"
: >"$DB"
: >"$RESP"
: >"$LOG"

# py3_path：定位 python3 的绝对路径。
#
# 为什么不用 command -v：本项目在 BusyBox ash 上运行，command -v 不可用
# （这是 v0.2.4 的教训，全库禁用它）。仿真虽然跑在 macOS 上，
# 但沙盒把 PATH 改写成「桩目录 + 沙盒 bin/scripts」，不含 /usr/bin，
# 于是任何依赖 PATH 的探测都可能落空，让断言被静默跳过。
# 先试 type（POSIX 内建），再按常见路径回落到固定值。
py3_path() {
	if type python3 >/dev/null 2>&1; then
		which python3 2>/dev/null && return 0
	fi
	for _p in /usr/bin/python3 /usr/local/bin/python3 /opt/homebrew/bin/python3; do
		[ -x "$_p" ] && echo "$_p" && return 0
	done
	echo ""
	return 1
}

# ---------------------------------------------------------------- 桩程序
# 注意：桩脚本里不能用 $SANDBOX 这类「本 shell 的变量」——子进程环境里没有。
# 所以下面全部用不带引号的 heredoc（EOF）把绝对路径烧进桩文件。

# nvram：机型 / 固件 / 皮肤。sc_skin 给 ASUSWRT，让 get_ui_type 走最简分支
cat >"$STUB/nvram" <<EOF
#!/bin/sh
case "\$1" in
get)
	case "\$2" in
	odmpid)    echo "" ;;
	productid) echo "RT-AX86U" ;;
	extendno)  echo "386.1_koolshare" ;;
	sc_skin)   echo "ASUSWRT" ;;
	*)         echo "" ;;
	esac
	;;
set|commit)
	exit 0
	;;
esac
exit 0
EOF

# uname：让 checkin_platform.sh 判定为 hnd（内核 4.1 -> "41" >= "41"）
cat >"$STUB/uname" <<EOF
#!/bin/sh
case "\$1" in
-r) echo "4.1.27" ;;
-m) echo "aarch64" ;;
-o) echo "GNU/Linux" ;;
*) /usr/bin/uname "\$@" ;;
esac
EOF

# dbus：纯文本键值存储，一个键一行。软件中心就是用它记安装状态和插件配置
# 用 quoted heredoc（<<'EOF'）：桩里含大量反斜杠与双引号，
# 无引号 heredoc 会做一层反斜杠处理，写出来的 sed 表达式必然变形。
# 路径改用环境变量传入，就不需要在生成期做任何变量展开。
cat >"$STUB/dbus" <<'DBUS_STUB'
#!/bin/sh
DB="${CHECKIN_SIM_DB:?CHECKIN_SIM_DB 未设置}"
touch "$DB" 2>/dev/null
case "$1" in
get)
	# 真机 dbus get 输出的是 eval 安全转义形式：反斜杠翻倍，双引号前加反斜杠。
	# 桩必须照做，否则像 DEF-01（sync_tasks_json 未还原转义导致 tasks.json 非法）
	# 这类缺陷在仿真里永远抓不到——桩不转义，被测代码就永远不会遇到那个问题。
	grep -m1 "^$2=" "$DB" 2>/dev/null | cut -d= -f2- | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
	;;
set)
	# 必须用 printf 而不是 echo 拆键值：bash 的 echo 默认解释反斜杠转义，
	# 会把 JSON 里的 \\s 吃成 \s，导致桩「写入时就已经改坏了数据」，
	# 之后无论被测代码怎么还原都对不上——这类桩自身的失真最难定位。
	key=$(printf '%s\n' "$2" | cut -d= -f1)
	val=$(printf '%s\n' "$2" | cut -d= -f2-)
	grep -v "^${key}=" "$DB" >"$DB.tmp" 2>/dev/null || true
	printf '%s=%s\n' "${key}" "${val}" >>"$DB.tmp"
	mv "$DB.tmp" "$DB"
	;;
remove)
	grep -v "^$2=" "$DB" >"$DB.tmp" 2>/dev/null || true
	mv "$DB.tmp" "$DB" 2>/dev/null || true
	;;
export)
	grep "^$2" "$DB" 2>/dev/null | sed 's/^/export /'
	;;
list)
	# dbus list <prefix>：前缀匹配；无参数时全量
	if [ -n "$2" ]; then
		grep "^$2" "$DB" 2>/dev/null
	else
		cat "$DB" 2>/dev/null
	fi
	;;
esac
exit 0
DBUS_STUB
export CHECKIN_SIM_DB="$DB"

# pidof：macOS 没有 pidof，用 pgrep 模拟 BusyBox 行为。
# 只匹配进程名，不匹配参数——所以桩主程序不能叫 checkin，否则会误命中。
cat >"$STUB/pidof" <<'EOF'
#!/bin/sh
pgrep -x "$1" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//'
EOF

# flock：macOS 没有 flock。仿真里是单进程串行，退化为空操作
cat >"$STUB/flock" <<'EOF'
#!/bin/sh
exit 0
EOF

cat >"$STUB/logger" <<'EOF'
#!/bin/sh
exit 0
EOF

# usleep：BusyBox 有，macOS 没有。真机上是 450ms，仿真里缩到 50ms
cat >"$STUB/usleep" <<'EOF'
#!/bin/sh
sleep 0.05
EOF

# killall：按进程名杀。仿真里同名进程只有桩，安全
cat >"$STUB/killall" <<'EOF'
#!/bin/sh
pkill -x "$1" 2>/dev/null
exit 0
EOF

# echo：插件脚本用 alias echo_date='echo 【...】: $*'，这里把时间戳前缀剥掉，
# 否则下面每条断言输出前面都会挂一个日期。只影响可读性，不影响被测逻辑。
cat >"$STUB/echo" <<'EOF'
#!/bin/sh
if [ "$1" = "【" ] && [ "$3" = "】:" ]; then
	shift 3
	echo "$@"
else
	printf '%s\n' "$*"
fi
exit 0
EOF

chmod 755 "$STUB"/*

export PATH="$STUB:$PATH"
export KSROOT="$KS"
# 硬编码 /tmp 路径的脚本（uninstall.sh 删日志、config.sh 写日志）改写后指向沙盒
export SIM_UPLOAD="$UPLOAD"
export SIM_LOCK="$LOCKDIR"
export SIM_TMP="$SANDBOX/tmp"

# ---------------------------------------------------------------- base.sh
# 固件自带的 /koolshare/scripts/base.sh 已从 ref_rogsoft 仓库取出，
# softcenter/softcenter/scripts/base.sh 全文 24 行，核心就这几句：
#
#   ACTION=$1
#   ID=$1
#   export LANIP=127.0.0.1
#   http_response()  {
#       ARG0="$@"
#       curl -X POST -d "$ARG0" http://$LANIP:3030/_resp/$ID
#   }
#
# 关键点：http_response 是「脚本作为客户端，把正文 POST 给 httpdb 的
# /_resp/<ID>」，不是「监听 3030 端口」。ID 就是脚本的 $1，
# 也就是网页 AJAX 里的随机数字 id。
#
# 这里按固件原样复刻，只加了 -s --max-time 2：
#   -s          仿真输出干净
#   --max-time  收不到响应时不至于挂死（macOS 没有 timeout 命令）
# 之前这里写成「往文件追加一行」，等于完全跳过了回传链路，
# 所以 http_response 方向反了（nc -l 监听）也能 22 项全绿——这正是真机失效的原因。
cat >"$KS/scripts/base.sh" <<EOF
#!/bin/sh
export KSROOT=$KS
export PERP_BASE=\$KSROOT/perp
export PATH=\$KSROOT/bin:\$KSROOT/scripts:\$PATH
export LANIP=127.0.0.1
ACTION=\$1
ID=\$1
_LOG() { logger "\$1"; }
http_response()  {
	ARG0="\$@"
	curl -s -X POST --max-time 2 -d "\$ARG0" http://\$LANIP:3030/_resp/\$ID >/dev/null 2>&1
}
EOF
chmod 755 "$KS/scripts/base.sh"

# ---------------------------------------------------------------- 假 httpdb
# 一个最小的 HTTP 接收端，扮演固件里的 httpdb：把收到的
# 「路径 + 正文」按 <路径>\t<正文> 记到 $RESP，供断言比对。
# 正文里的换行转义成 \n，保证一条记录占一行。
cat >"$SANDBOX/httpdb_recv.py" <<'PYEOF'
import os
import sys
import http.server
import socketserver

resp_path = sys.argv[1]
wrap_path = sys.argv[2]
port = int(sys.argv[3])


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n).decode("utf-8", "replace")
        with open(resp_path, "a") as f:
            f.write(self.path + "\t" + body.replace("\n", "\\n") + "\n")
        # httpdb 下发的模板就是 {"result": "%s"}（固件二进制里的字符串常量），
        # 脚本正文被原样塞进引号中间。这里刻意照抄这个"朴素包裹"，
        # 不回正、不 json.dumps —— 正文没转义时产物就是非法 JSON，
        # 前端 dataType:"json" 会解析失败，这正是真机故障的物理原因。
        wrapped = '{"result": "%s"}' % body
        rid = self.path.rstrip("/").rsplit("/", 1)[-1] or "root"
        with open(os.path.join(wrap_path, "resp_" + rid + ".json"), "w", encoding="utf-8") as f:
            f.write(wrapped)
        payload = wrapped.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        # 仅用于就绪探测，不写响应记录
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


socketserver.TCPServer.allow_reuse_address = True
with socketserver.TCPServer(("127.0.0.1", port), Handler) as srv:
    srv.serve_forever()
PYEOF

# 端口固定 3030：base.sh 里写死的，仿真必须跟固件一致，
# 不能为了好跑改成别的端口，否则测的就不是真链路。
mkdir -p "$WRAP"
HTTPDB_PORT=3030

# 预检：3030 被别的进程（多半是上一次仿真没清干净的接收端）占着时，
# 新接收端绑不上会静默退出，最后表现为所有回传断言莫名其妙地全红。
# 与其让人对着 20 行空响应排查，不如在这里直接说清楚。
if python3 -c "import socket,sys; s=socket.socket(); s.settimeout(0.5); sys.exit(0 if s.connect_ex(('127.0.0.1',$HTTPDB_PORT))==0 else 1)" 2>/dev/null; then
	echo "端口 $HTTPDB_PORT 已被占用，无法启动假 httpdb 接收端。" >&2
	echo "多半是上一次仿真残留的进程，先清理再重跑：" >&2
	echo "  pkill -f httpdb_recv.py; pkill -f simulate_checkin.sh" >&2
	exit 1
fi

python3 "$SANDBOX/httpdb_recv.py" "$RESP" "$WRAP" "$HTTPDB_PORT" &
HTTPDB_PID=$!
# 等接收端就绪（最多 3 秒）。就绪判据用 GET /，接收端对任意请求都会应答。
_recv_ready=""
_i=0
while [ $_i -lt 30 ]; do
	if ! kill -0 "$HTTPDB_PID" 2>/dev/null; then
		echo "假 httpdb 接收端启动后立即退出，下面所有回传断言都会失败。" >&2
		echo "通常是端口被占用或 python3 不可用。" >&2
		exit 1
	fi
	if curl -s --max-time 1 -o /dev/null "http://127.0.0.1:$HTTPDB_PORT/" 2>/dev/null; then
		_recv_ready=1
		break
	fi
	_i=$((_i + 1))
	sleep 0.1
done
if [ -z "$_recv_ready" ]; then
	echo "假 httpdb 接收端 3 秒内未就绪（端口 $HTTPDB_PORT）。" >&2
	exit 1
fi

# ---------------------------------------------------------------- 断言器
pass=0
failed=0
FAILS=""

ok() {
	pass=$((pass + 1))
	printf '  [OK]   %s\n' "$1"
}
ng() {
	failed=$((failed + 1))
	printf '  [FAIL] %s\n' "$1"
	printf '         原因: %s\n' "$2"
	FAILS="${FAILS}$1 :: $2
"
}
# eq <期望> <实际> <描述>
eq() {
	if [ "$1" = "$2" ]; then
		ok "$3"
	else
		ng "$3" "期望 [$1]，实际 [$2]"
	fi
}

section() {
	printf '\n== %s ==\n' "$1"
}

# ================================================================ 1. 安装插件
section "1. 安装插件到沙盒 /koolshare 布局"

# 复制一份工作副本再改写。checkin/ 原目录保持只读、零改动。
cp -R "$PKG_SRC" "$WORK/checkin"
PKG="$WORK/checkin"
[ -d "$PKG" ] || {
	echo "复制插件失败"
	exit 1
}

# 改写清单（都在副本上做，原始文件不动）：
#   /koolshare      -> $KS               插件自带的 KSROOT 兜底值 + install.sh 硬编码路径
#   /tmp/upload     -> $UPLOAD           网页提交日志落点
#   /var/lock       -> $LOCKDIR          flock 锁文件
#   /tmp/<module>   -> $SANDBOX/tmp/...  install.sh exit_install 会 rm -rf /tmp/checkin*
for f in "$PKG/install.sh" "$PKG/uninstall.sh" "$PKG"/scripts/*.sh; do
	[ -f "$f" ] || continue
	sed -e "s#/tmp/upload#${UPLOAD}#g" \
		-e "s#/var/lock#${LOCKDIR}#g" \
		-e "s#/koolshare#${KS}#g" "$f" >"$f.sim"
	mv "$f.sim" "$f"
done
chmod 755 "$PKG/install.sh" "$PKG/uninstall.sh" "$PKG"/scripts/*.sh

# install.sh 的 exit_install 会 rm -rf /tmp/checkin*；改写后它会去删
# $SANDBOX/tmp/checkin*。同时 install.sh 会 cd /tmp，把 /tmp 也重定向进沙盒
# （只改 cd 的目标，不碰真正的 /tmp 语义）。
sed -i '' -e "s#^cd /tmp\$#cd ${SANDBOX}/tmp#" "$PKG/install.sh" 2>/dev/null ||
	sed -i -e "s#^cd /tmp\$#cd ${SANDBOX}/tmp#" "$PKG/install.sh"

echo "  运行 install.sh ..."
sh "$PKG/install.sh" >"$SANDBOX/install.log" 2>&1
INSTALL_RC=$?
cat "$SANDBOX/install.log" >>"$LOG"

eq "0" "$INSTALL_RC" "install.sh 退出码为 0"

if [ -x "$KS/bin/checkin" ]; then
	ok "主程序已安装到 \$KSROOT/bin/checkin 且可执行"
else
	ng "主程序已安装到 \$KSROOT/bin/checkin 且可执行" "[ -x $KS/bin/checkin ] 不成立"
fi

if [ -f "$KS/webs/Module_checkin.asp" ]; then
	ok "网页已安装到 \$KSROOT/webs/Module_checkin.asp"
else
	ng "网页已安装到 \$KSROOT/webs/Module_checkin.asp" "文件不存在"
fi

if [ -f "$KS/scripts/uninstall_checkin.sh" ]; then
	ok "卸载脚本已安装到 \$KSROOT/scripts/uninstall_checkin.sh"
else
	ng "卸载脚本已安装到 \$KSROOT/scripts/uninstall_checkin.sh" "文件不存在"
fi

if [ -L "$KS/init.d/M72checkin.sh" ]; then
	ok "开机启动链接 \$KSROOT/init.d/M72checkin.sh 已创建"
else
	ng "开机启动链接 \$KSROOT/init.d/M72checkin.sh 已创建" "[ -L ] 不成立（不存在或不是软链）"
fi

eq "1" "$(dbus get softcenter_module_checkin_install)" "dbus 标记 softcenter_module_checkin_install=1"

PLVER=$(tr -d ' \n\r' <"$PKG/version")
eq "$PLVER" "$(dbus get softcenter_module_checkin_version)" "dbus 版本号与 checkin/version 一致，期望版本 ${PLVER}"

eq "签到助手" "$(dbus get softcenter_module_checkin_title)" "dbus 标题已写入 softcenter_module_checkin_title"

eq "0" "$(dbus get checkin_enable)" "首次安装写入默认配置 checkin_enable=0"
eq "08:00" "$(dbus get checkin_time)" "首次安装写入默认配置 checkin_time=08:00"

TASKS="$KS/configs/checkin/tasks.json"
if [ -f "$TASKS" ]; then
	TPERM=$(stat -f %Lp "$TASKS" 2>/dev/null || stat -c %a "$TASKS" 2>/dev/null)
	eq "600" "$TPERM" "tasks.json 已创建且权限为 600"
else
	ng "tasks.json 已创建且权限为 600" "文件不存在"
fi

# ================================================================ 2. 启动
section "2. 启动 / 状态 / 停止"

# --- 二进制桩 -------------------------------------------------------
# 原二进制是 Linux ARM 交叉编译产物，macOS 上无法执行（Exec format error）。
# 这里换成 shell 桩：写 pidfile -> 后台空转 -> 响应 SIGTERM。
# 它不代表 Go 程序的行为，只让 start/stop 的控制流可被观测。
#
# 桩故意不叫 checkin（叫 checkin_stub），这样 pidof 桩的 pgrep -x 不会误命中，
# 断言只能靠 pidfile + kill -0 判定，与真机上「pidfile 优先」的取 pid 顺序一致。
mv "$KS/bin/checkin" "$KS/bin/checkin.orig-arm64"
cat >"$KS/bin/checkin_stub" <<EOF
#!/bin/sh
# 除了 daemon 空转，还要能响应子命令。
# checkin_tasks.sh 的 presets 动作会把 stdout 原样回传给网页，
# 桩若吞掉子命令就会卡在 while 循环里，仿真永远跑不完。
case "\$1" in
presets)
	# 形状与真实二进制一致：JSON 数组，元素含 key/title/hint
	echo '[{"key":"smzdm","title":"什么值得买","hint":"需要 Cookie"},{"key":"workbuddy","title":"WorkBuddy","hint":"需要 Token"},{"key":"generic","title":"自定义站点","hint":"空白模板"}]'
	exit 0
	;;
version)
	echo "0.1.0"
	exit 0
	;;
check-config)
	# checkin_config.sh 在写 tasks.json 前会调它做第二道校验。
	# 桩必须应答：不应答就会落进下面的 while 死循环，web_submit 永不返回。
	#
	# 判定必须与真二进制同语义（真解析 JSON），不能只 grep 关键字：
	# 只检查 '"tasks": [' 会放行 {invalid} 这种括号配平但语法错误的配置，
	# 仿真就会「全绿」却证明不了拦截有效——那比没有断言更糟。
	# 仿真在 macOS 上跑，python3 可用，用它精确模拟 Go 的 json.Unmarshal。
	if [ -z "\$2" ] || [ ! -f "\$2" ]; then
		exit 1
	fi
	if type python3 >/dev/null 2>&1; then
		python3 - "\$2" <<'PYCK'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding='utf-8'))
except Exception:
    sys.exit(1)
if not isinstance(d.get('tasks'), list):
    sys.exit(1)
sys.exit(0)
PYCK
		exit \$?
	fi
	# 没有 python3 时退化为结构体检，与 json_quick_check 同级别
	if grep -q '"tasks"[[:space:]]*:[[:space:]]*\[' "\$2" 2>/dev/null; then
		exit 0
	fi
	exit 1
	;;
status)
	echo '{"running":false}'
	exit 0
	;;
run)
	# 「立即签到」子命令。桩不真去签到，只把结束符写进日志，
	# 让 checkin_config.sh 里「已写过就不重复追加」的分支可被观测。
	echo XU6J03M6
	exit 0
	;;
esac
# 未知子命令直接退出，不要落进下面的常驻循环。
# 这一条是给未来加子命令的人留的护栏：桩若对未知命令沉默，
# 调用方会一直等，表现成「仿真挂死」而不是「桩没实现」——极难定位。
if [ "\$1" != "daemon" ]; then
	exit 1
fi
PIDFILE="$KS/configs/checkin/checkin.pid"
mkdir -p "\$(dirname "\$PIDFILE")"
echo \$\$ >"\$PIDFILE"
trap 'rm -f "\$PIDFILE"; exit 0' TERM INT
while :; do sleep 1; done
EOF
chmod 755 "$KS/bin/checkin_stub"
cat >"$KS/bin/checkin" <<EOF
#!/bin/sh
# 仿真桩：替代无法在 macOS 上执行的 Linux ARM 二进制
# 必须转发 "\$@"，否则 presets / version 这类子命令会被吞掉，
# 桩读不到参数就落进下面的 while 死循环，仿真会一直挂着。
exec "$KS/bin/checkin_stub" "\$@"
EOF
chmod 755 "$KS/bin/checkin"

PIDFILE="$KS/configs/checkin/checkin.pid"
rm -f "$PIDFILE"

dbus set checkin_enable=1
dbus set checkin_time=08:00
sh "$KS/scripts/checkin_config.sh" start >>"$LOG" 2>&1
sleep 1
PID=$(cat "$PIDFILE" 2>/dev/null)
if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
	ok "打开开关后 checkin_config.sh start 能启动进程（pidfile pid=${PID}）"
else
	ng "打开开关后 checkin_config.sh start 能启动进程" "pidfile 缺失或进程不存活（读到的 pid=${PID}）"
fi

: >"$RESP"
# 模拟 httpdb 调起：$1 是前端 AJAX 的随机数字 id，$2 是 params[0]
sh "$KS/scripts/checkin_status.sh" 1 >>"$LOG" 2>&1
if grep -q '运行正常' "$RESP" 2>/dev/null; then
	ok "checkin_status.sh 报告运行正常（回传正文含「运行正常」）"
else
	ng "checkin_status.sh 报告运行正常（回传正文含「运行正常」）" "响应为: $(cat "$RESP" 2>/dev/null)"
fi

# --- 回传链路本身 ---------------------------------------------------
# 这是本轮真机故障的核心：http_response 必须是「POST 到 /_resp/<id>」。
# 之前仿真把它桩成「往文件追加一行」，方向反了也测不出来。
: >"$RESP"
sh "$KS/scripts/checkin_status.sh" 987654 >>"$LOG" 2>&1
if grep -q "^/_resp/987654	" "$RESP" 2>/dev/null; then
	ok "checkin_status.sh 把结果 POST 到 /_resp/987654（\$1 即回传 id）"
else
	ng "checkin_status.sh 把结果 POST 到 /_resp/987654" "实际收到: $(cat "$RESP" 2>/dev/null)"
fi

# 网页「预设下拉框」走的就是这条：params:["presets"] → $1=id、$2=presets
: >"$RESP"
sh "$KS/scripts/checkin_tasks.sh" 246810 presets >>"$LOG" 2>&1
if grep -q "^/_resp/246810	" "$RESP" 2>/dev/null; then
	ok "checkin_tasks.sh presets 回传到 /_resp/246810（动作名在 \$2）"
else
	ng "checkin_tasks.sh presets 回传到 /_resp/246810" "实际收到: $(cat "$RESP" 2>/dev/null)"
fi

# 预设正文必须是 JSON 数组，否则前端 JSON.parse 后下拉框为空
BODY=$(grep "^/_resp/246810	" "$RESP" 2>/dev/null | cut -f2-)
case "$BODY" in
'['*']')
	ok "checkin_tasks.sh presets 回传正文是 JSON 数组"
	;;
*)
	ng "checkin_tasks.sh presets 回传正文是 JSON 数组" "实际正文: [$BODY]"
	;;
esac

# ★ 真机故障的物理根因回归测试 ★
# httpdb 把正文原样塞进 {"result": "%s"}，前端拿到的是那整串再做 JSON.parse。
# 正文里只要有一个未转义的 " 或换行，整串就非法，success 直接不进 ——
# 真机表现就是预设下拉框只剩占位项。所以断言必须打在这串"包裹后的原始响应"上。
RAW="$WRAP/resp_246810.json"
if [ -f "$RAW" ]; then
	if python3 - "$RAW" <<'PYCHK' 2>/dev/null
import json, sys
raw = open(sys.argv[1], encoding="utf-8").read()
outer = json.loads(raw)          # 外层解析失败说明正文没转义 —— 真机必炸
inner = json.loads(outer["result"])
assert isinstance(inner, list) and len(inner) > 0, "预设为空数组"
PYCHK
	then
		ok "包裹成 {\"result\": \"%s\"} 后仍是合法 JSON，且 result 可再解析为非空数组"
	else
		ng "包裹成 {\"result\": \"%s\"} 后仍是合法 JSON，且 result 可再解析为非空数组" \
			"原始响应: [$(cat "$RAW" 2>/dev/null | head -c 300)]"
	fi
else
	ng "包裹成 {\"result\": \"%s\"} 后仍是合法 JSON，且 result 可再解析为非空数组" "未捕获到 /_resp/246810 的响应体"
fi

# results / dump 同样要走 JSON 回传，同样必须扛住包裹
for _pair in "results:97531" "dump:86420"; do
	_act=${_pair%%:*}
	_id=${_pair##*:}
	: >"$RESP"
	sh "$KS/scripts/checkin_tasks.sh" "$_id" "$_act" >>"$LOG" 2>&1
	RAW="$WRAP/resp_${_id}.json"
	if [ -f "$RAW" ] && python3 - "$RAW" <<'PYCHK' 2>/dev/null
import json, sys
json.loads(json.loads(open(sys.argv[1], encoding="utf-8").read())["result"])
PYCHK
	then
		ok "checkin_tasks.sh ${_act} 回传可被前端两层解析"
	else
		ng "checkin_tasks.sh ${_act} 回传可被前端两层解析" \
			"原始响应: [$(cat "$RAW" 2>/dev/null | head -c 300)]"
	fi
done

# 未知动作要回可解析的 JSON，不能空着——空响应会让前端 JSON.parse 抛错
: >"$RESP"
sh "$KS/scripts/checkin_tasks.sh" 13579 nosuchaction >>"$LOG" 2>&1
RAW="$WRAP/resp_13579.json"
if [ -f "$RAW" ] && python3 - "$RAW" <<'PYCHK' 2>/dev/null
import json, sys
json.loads(json.loads(open(sys.argv[1], encoding="utf-8").read())["result"])
PYCHK
then
	ok "checkin_tasks.sh 未知动作仍回传可解析 JSON（包裹后两层都能解）"
else
	ng "checkin_tasks.sh 未知动作仍回传可解析 JSON（包裹后两层都能解）" \
		"原始响应: [$(cat "$RAW" 2>/dev/null | head -c 300)]"
fi

# 没有数字 id 时（命令行手动调试）应打印到标准输出，而不是往 3030 发请求
: >"$RESP"
OUT=$(sh "$KS/scripts/checkin_tasks.sh" presets 2>/dev/null)
if [ -z "$(cat "$RESP" 2>/dev/null)" ] && [ -n "$OUT" ]; then
	ok "无 id 调用时结果走标准输出、不发回传请求"
else
	ng "无 id 调用时结果走标准输出、不发回传请求" "回传文件: [$(cat "$RESP" 2>/dev/null)] 标准输出: [$OUT]"
fi

sh "$KS/scripts/checkin_config.sh" stop >>"$LOG" 2>&1
sleep 0.5
if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
	ng "checkin_config.sh stop 后进程消失" "pid=$PID 仍然存活"
else
	ok "checkin_config.sh stop 后进程消失"
fi

# ================================================================ 3. web_submit
section "3. web_submit 日志协议"

WEBLOG="$UPLOAD/checkin_log.txt"
rm -f "$WEBLOG"
dbus set checkin_enable=0
sh "$KS/scripts/checkin_config.sh" web_submit web_submit >>"$LOG" 2>&1
LASTLINE=$(tail -1 "$WEBLOG" 2>/dev/null)
eq "XU6J03M6" "$LASTLINE" "web_submit 产生的日志以 XU6J03M6 结尾"

# --- 真机入口回归 ---------------------------------------------------
# 网页调 checkin_config.sh 时，argv 是「数字 id + 动作名」：
#   {"id": <随机数>, "method":"checkin_config.sh", "params":["web_submit"]}
# 上面的调用只测了 init.d 那种「$1 就是动作名」的老入口。
# 下面这条才是真机走的路，也是本轮 bug 的现场：
# 旧代码只有 case $1，网页传进来的 $1 是数字，整个 case 一条都不命中，
# 结果日志文件里连分隔行都没有，前端干等到超时。
WEBLOG="$UPLOAD/checkin_log.txt"
rm -f "$WEBLOG"
: >"$RESP"
dbus set checkin_enable=0
sh "$KS/scripts/checkin_config.sh" 777001 web_submit >>"$LOG" 2>&1
if grep -q '应用配置' "$WEBLOG" 2>/dev/null; then
	ok "checkin_config.sh 数字id+web_submit 能进入提交分支（真机入口）"
else
	ng "checkin_config.sh 数字id+web_submit 能进入提交分支（真机入口）" "日志里没有「应用配置」，实际: $(cat "$WEBLOG" 2>/dev/null | tr '\n' '|')"
fi
LASTLINE=$(tail -1 "$WEBLOG" 2>/dev/null)
eq "XU6J03M6" "$LASTLINE" "真机入口的 web_submit 日志同样以 XU6J03M6 结尾"
if grep -q "^/_resp/777001	" "$RESP" 2>/dev/null; then
	ok "checkin_config.sh web_submit 回传到 /_resp/777001"
else
	ng "checkin_config.sh web_submit 回传到 /_resp/777001" "实际收到: $(cat "$RESP" 2>/dev/null)"
fi

# --- 立即签到入口 ---------------------------------------------------
# 网页「立即签到」传 params:["run"]，于是 $1=id、$2=run。
# 旧代码把 run) 写在 case $1 里，同样永远不命中。
rm -f "$WEBLOG"
: >"$RESP"
dbus set checkin_enable=0
sh "$KS/scripts/checkin_config.sh" 888002 run >>"$LOG" 2>&1
if grep -q "^/_resp/888002	" "$RESP" 2>/dev/null; then
	ok "checkin_config.sh 数字id+run 回传到 /_resp/888002（立即签到入口）"
else
	ng "checkin_config.sh 数字id+run 回传到 /_resp/888002" "实际收到: $(cat "$RESP" 2>/dev/null)"
fi
eq "XU6J03M6" "$(tail -1 "$WEBLOG" 2>/dev/null)" "立即签到执行后日志以 XU6J03M6 结尾（前端能停止轮询）"

# --- 未知动作必须回话 -----------------------------------------------
# 修复前：两层 case 都没有 *) 分支，脚本收到不认识的动作就什么都不做、
# 也不回传，httpdb 永远等不到 /_resp/<id> —— 前端一直转圈，最终报 -8。
# 典型触发场景是「旧页面 + 新插件」：页面发了个脚本不认识的动作名。

# (a) httpdb 入口：动作名在 $2，id 在 $1
: >"$RESP"
sh "$KS/scripts/checkin_config.sh" 999001 nosuchaction >>"$LOG" 2>&1
if grep -q "^/_resp/999001	" "$RESP" 2>/dev/null; then
	ok "checkin_config.sh 未知动作（httpdb 入口）有回传，不会让前端干等"
else
	ng "checkin_config.sh 未知动作（httpdb 入口）有回传，不会让前端干等" \
		"实际收到: $(cat "$RESP" 2>/dev/null | tr '\n' '|')（空=前端会一直轮询到超时）"
fi
BODY=$(grep "^/_resp/999001	" "$RESP" 2>/dev/null | cut -f2-)
if printf '%s' "$BODY" | grep -q "未知动作"; then
	ok "未知动作的回传正文说明了「未知动作」"
else
	ng "未知动作的回传正文说明了「未知动作」" "实际正文: ${BODY}"
fi
# 必须列出真实可选动作，否则用户看到「未知动作」也不知道该发什么
MISSING=""
for _a in start stop restart run web_submit; do
	printf '%s' "$BODY" | grep -q "$_a" || MISSING="${MISSING} ${_a}"
done
if [ -z "$MISSING" ]; then
	ok "未知动作的回传列出了全部 5 个可选动作"
else
	ng "未知动作的回传列出了全部 5 个可选动作" "缺少:${MISSING}，实际正文: ${BODY}"
fi
# 回传正文必须能被前端 JSON.parse：httpdb 用 {"result": "%s"} 包裹，
# 脚本侧要先 json_escape，否则前端 jQuery dataType:"json" 直接解析失败。
if printf '{"result": "%s"}' "$BODY" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then
	ok "未知动作的回传包裹成 {\"result\": \"%s\"} 后仍是合法 JSON"
else
	ng "未知动作的回传包裹成 {\"result\": \"%s\"} 后仍是合法 JSON" "正文: ${BODY}"
fi

# (b) 命令行入口：动作名在 $1，没有数字 id → 走 web_reply_json 的打印分支
CLI_OUT=$(sh "$KS/scripts/checkin_config.sh" nosuchaction 2>&1)
if printf '%s' "$CLI_OUT" | grep -q "未知动作"; then
	ok "checkin_config.sh 未知动作（命令行入口）也会打印提示"
else
	ng "checkin_config.sh 未知动作（命令行入口）也会打印提示" "实际输出: ${CLI_OUT}"
fi

# (c) 五个真实动作不能被兜底抢走：确认仍进入原分支。
#     只验「分支命中」，各动作的完整副作用上面已单独验过。
# start：用「开关打开后真的把进程拉起来」证明分支执行了。
# 不能只看日志——仿真的 logger 桩不落盘，日志断言会误判。
rm -f "$WEBLOG"
dbus set checkin_enable=1
sh "$KS/scripts/checkin_config.sh" 999002 start >>"$LOG" 2>&1
PID_START=$(cat "$KS/configs/checkin/checkin.pid" 2>/dev/null)
if [ -n "$PID_START" ] && kill -0 "$PID_START" 2>/dev/null; then
	ok "加了兜底后 start 仍走原分支（进程被拉起，没被 *) 吃掉）"
else
	ng "加了兜底后 start 仍走原分支" "start 后 pidfile 为空或进程不存活（pid=${PID_START}）"
fi
sh "$KS/scripts/checkin_config.sh" 999002b stop >>"$LOG" 2>&1
dbus set checkin_enable=0
rm -f "$WEBLOG"
sh "$KS/scripts/checkin_config.sh" 999003 web_submit >>"$LOG" 2>&1
if grep -q "应用配置" "$WEBLOG" 2>/dev/null; then
	ok "加了兜底后 web_submit 仍走原分支"
else
	ng "加了兜底后 web_submit 仍走原分支" "日志里没有「应用配置」"
fi
: >"$RESP"
rm -f "$WEBLOG"
sh "$KS/scripts/checkin_config.sh" 999004 run >>"$LOG" 2>&1
if grep -q "^/_resp/999004	" "$RESP" 2>/dev/null; then
	ok "加了兜底后 run 仍走原分支（回传到 /_resp/999004）"
else
	ng "加了兜底后 run 仍走原分支" "实际收到: $(cat "$RESP" 2>/dev/null | tr '\n' '|')"
fi
# 兜底不应让真实动作产生「未知动作」字样
if grep -q "未知动作" "$WEBLOG" 2>/dev/null; then
	ng "真实动作不会误报「未知动作」" "run 的日志里出现了「未知动作」"
else
	ok "真实动作不会误报「未知动作」"
fi

# ================================================================ 4. 任务同步
section "4. sync_tasks_json 汇总 dbus 任务键"

dbus set checkin_task_t1='{"id":"t1","name":"站点A","url":"https://a.example.com"}'
dbus set checkin_task_t2='{"id":"t2","name":"站点B","url":"https://b.example.com"}'
dbus set checkin_task_ids='t1,t2'
rm -f "$TASKS"
dbus set checkin_enable=0
sh "$KS/scripts/checkin_config.sh" web_submit web_submit >>"$LOG" 2>&1

if [ -f "$TASKS" ]; then
	N1=$(grep -o '"id"[[:space:]]*:[[:space:]]*"t1"' "$TASKS" 2>/dev/null | wc -l | tr -d ' ')
	N2=$(grep -o '"id"[[:space:]]*:[[:space:]]*"t2"' "$TASKS" 2>/dev/null | wc -l | tr -d ' ')
	NTOT=$(grep -o '"id"[[:space:]]*:' "$TASKS" 2>/dev/null | wc -l | tr -d ' ')
	# 两个任务各出现一次，且总数正好 2：既排除漏写，也排除重复写入
	if [ "$N1" = "1" ] && [ "$N2" = "1" ] && [ "$NTOT" = "2" ]; then
		ok "sync_tasks_json 把 2 个 checkin_task_<id> 汇总进 tasks.json"
	else
		ng "sync_tasks_json 把 2 个 checkin_task_<id> 汇总进 tasks.json" \
			"t1 出现 ${N1} 次，t2 出现 ${N2} 次，任务总数 ${NTOT}（期望各 1 次、共 2 个）"
	fi
	# 用 type 而不是 command -v：与插件脚本保持同一写法，避免在 ash 上踩同一个坑
	# 沙盒 PATH 不含 /usr/bin，用绝对路径探测，避免断言被静默跳过
	PY3C=$(py3_path)
	if [ -x "$PY3C" ]; then
		if "$PY3C" -m json.tool "$TASKS" >/dev/null 2>&1; then
			ok "生成的 tasks.json 是合法 JSON（python3 -m json.tool 校验通过）"
		else
			ng "生成的 tasks.json 是合法 JSON（python3 -m json.tool 校验通过）" "$("$PY3C" -m json.tool "$TASKS" 2>&1 | head -3)"
		fi
	else
		ok "生成的 tasks.json 是合法 JSON（跳过：无 python3）"
	fi
else
	ng "sync_tasks_json 把 2 个 checkin_task_<id> 汇总进 tasks.json" "tasks.json 未生成"
fi

# --- DEF-01 回归：含双引号 + 正则反斜杠的任务必须还原成合法 JSON ---
# 这条断言在桩不转义时永远会「通过」（没转义就不用还原），
# 所以桩已改成与真机一致（见桩里 get 分支的说明）。
#
# 判据必须走「解析后比较语义值」，不能用 grep 找反斜杠：
# 合法的 JSON 里本来就会出现 \" 与 \\s，靠 grep 分不清「该有的转义」和
# 「没还原干净的残留」——我第一版就是这么写错的。
# 这个值里同时含双引号与反斜杠，直接在 shell 单引号里写会经过多层转义，
# 极易写错且看不出错在哪。改用 heredoc 落到临时文件再 dbus set，
# 让「要测的那串字节」以最直白的形式出现在脚本里。
REGEX_TASK="$SANDBOX/regex_task.json"
cat >"$REGEX_TASK" <<'REGEX_TASK_EOF'
{"id":"regex","name":"含引号与正则","enable":true,"type":"http","url":"https://r.example.com","success_match":{"type":"regex","value":"\"ok\"\\s*:\\s*true"}}
REGEX_TASK_EOF
dbus set "checkin_task_regex=$(cat "$REGEX_TASK")"
dbus set checkin_task_ids='regex'
rm -f "$TASKS"
sh "$KS/scripts/checkin_config.sh" web_submit web_submit >>"$LOG" 2>&1

# 注意：这里的 type python3 必须用绝对路径探测——仿真沙盒的 PATH 被改写成
# 「桩目录 + 沙盒 bin/scripts」，不含 /usr/bin，直接 type python3 会找不到，
# 于是断言被静默跳过，看着「全绿」其实没验。这是断言比缺陷更危险的地方。
PY3=$(py3_path)
if [ -f "$TASKS" ] && [ -x "$PY3" ]; then
	DEF01=$("$PY3" - "$TASKS" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding='utf-8'))
except Exception as e:
    print('PARSE_FAIL:' + str(e)[:80]); sys.exit(0)
t = (d.get('tasks') or [{}])[0]
v = (t.get('success_match') or {}).get('value', '')
# 期望的正则原文（Python 里 \ 表示一个反斜杠）
want = '"ok"\\s*:\\s*true'
print('OK' if v == want else 'MISMATCH:' + repr(v))
PY
)
	case "$DEF01" in
	OK)
		ok "DEF-01 含双引号任务还原为合法 JSON，正则值为 \"ok\"\\s*:\\s*true"
		;;
	*)
		ng "DEF-01 含双引号任务还原为合法 JSON，正则值应为 \"ok\"\\s*:\\s*true" "$DEF01"
		;;
	esac
else
	ng "DEF-01 含双引号任务还原" "tasks.json 未生成或找不到 python3（PY3=${PY3}），无法断言"
fi

# --- DEF-04 回归：索引键 checkin_task_ids 不能被清理循环误删 ---
if dbus get checkin_task_ids >/dev/null 2>&1 && [ -n "$(dbus get checkin_task_ids)" ]; then
	ok "DEF-04 索引键 checkin_task_ids 未被清理循环误删"
else
	ng "DEF-04 索引键 checkin_task_ids 未被清理循环误删" "索引键已丢失"
fi

# --- 非法 JSON 必须被拒绝，且不覆盖原配置 ---
# 原实现只在有 python3 时校验，真机没有 python3 → 这段从不生效。
dbus set checkin_task_good='{"id":"good","name":"好任务","enable":true,"type":"http","url":"https://g.example.com"}'
dbus set checkin_task_ids='good'
rm -f "$TASKS"
sh "$KS/scripts/checkin_config.sh" web_submit web_submit >>"$LOG" 2>&1
GOOD_BEFORE=$(cat "$TASKS" 2>/dev/null)
dbus set checkin_task_bad='{invalid}'
dbus set checkin_task_ids='bad'
sh "$KS/scripts/checkin_config.sh" web_submit web_submit >>"$LOG" 2>&1
GOOD_AFTER=$(cat "$TASKS" 2>/dev/null)
if [ -n "$GOOD_BEFORE" ] && [ "$GOOD_BEFORE" = "$GOOD_AFTER" ]; then
	ok "非法 JSON 被拒绝且未覆盖原配置"
else
	ng "非法 JSON 被拒绝且未覆盖原配置" "原配置被改写"
fi

# 索引里去掉 t2 后，残留键 checkin_task_t2 应被清理
dbus set checkin_task_ids='t1'
sh "$KS/scripts/checkin_config.sh" web_submit web_submit >>"$LOG" 2>&1
LEFT=$(dbus get checkin_task_t2)
if [ -z "$LEFT" ]; then
	ok "任务 id 不在索引里时该残留键被清理（checkin_task_t2 已删除）"
else
	ng "任务 id 不在索引里时该残留键被清理（checkin_task_t2 已删除）" "checkin_task_t2 仍为: $LEFT"
fi

# --- DEF-05 回归：删光任务后不得复活（三组，B 与 C 是同一份 dbus 状态） ---
#
# 核心难点：B（用户删光，索引=none）与 C（旧版升级，索引键不存在）在
# 「有没有残留任务键」这一维度上完全相同，必须靠索引键的**存在性**区分：
#   C 索引键不存在 → dbus get 返回空 → 进 fallback 扫描 → 捞回残留任务（兼容旧版）
#   B 索引=none    → dbus get 非空 → 不进 fallback → 按索引取不到 → 同步 0 个
# 若把哨兵改成空串，B 会退化成 C，任务复活——这条断言就是守这个的。

# A 组：索引有值 → 1 个
dbus set checkin_task_zzmark='{"id":"zzmark","name":"A组","enable":true,"type":"http","url":"https://a.example.com"}'
dbus set checkin_task_ids='zzmark'
rm -f "$TASKS"
sh "$KS/scripts/checkin_config.sh" web_submit web_submit >>"$LOG" 2>&1
NA=$(grep -o '"id"[[:space:]]*:' "$TASKS" 2>/dev/null | wc -l | tr -d ' ')
if [ "$NA" = "1" ] && grep -q '"id"[[:space:]]*:[[:space:]]*"zzmark"' "$TASKS" 2>/dev/null; then
	ok "DEF-05 A 索引有值 → 同步 1 个任务"
else
	ng "DEF-05 A 索引有值 → 同步 1 个任务" "实际 ${NA} 个: $(cat "$TASKS" 2>/dev/null | tr -d '\n' | cut -c1-150)"
fi

# B 组：索引=none（模拟用户删光）→ 0 个，且残留任务键被清除
dbus set checkin_task_ids='none'
rm -f "$TASKS"
sh "$KS/scripts/checkin_config.sh" web_submit web_submit >>"$LOG" 2>&1
NB=$(grep -o '"id"[[:space:]]*:' "$TASKS" 2>/dev/null | wc -l | tr -d ' ')
B_LEFT=$(dbus get checkin_task_zzmark 2>/dev/null)
if [ "$NB" = "0" ]; then
	ok "DEF-05 B 索引=none → 同步 0 个任务（删光不复活）"
else
	ng "DEF-05 B 索引=none → 同步 0 个任务（删光不复活）" "实际 ${NB} 个"
fi
if [ -z "$B_LEFT" ]; then
	ok "DEF-05 B 残留任务键被清理（checkin_task_zzmark 已删除）"
else
	ng "DEF-05 B 残留任务键被清理（checkin_task_zzmark 已删除）" "仍为: $(printf '%s' "$B_LEFT" | cut -c1-80)"
fi

# C 组：索引键完全不存在（旧版升级）→ 仍 fallback 扫到 1 个
dbus set checkin_task_zzmark='{"id":"zzmark","name":"A组","enable":true,"type":"http","url":"https://a.example.com"}'
dbus remove checkin_task_ids
rm -f "$TASKS"
sh "$KS/scripts/checkin_config.sh" web_submit web_submit >>"$LOG" 2>&1
NC=$(grep -o '"id"[[:space:]]*:' "$TASKS" 2>/dev/null | wc -l | tr -d ' ')
if [ "$NC" = "1" ] && grep -q '"id"[[:space:]]*:[[:space:]]*"zzmark"' "$TASKS" 2>/dev/null; then
	ok "DEF-05 C 索引键不存在 → fallback 仍扫到 1 个（旧版升级兼容）"
else
	ng "DEF-05 C 索引键不存在 → fallback 仍扫到 1 个（旧版升级兼容）" "实际 ${NC} 个"
fi

# --- DEF-07 回归：0 个任务时 dump 不能把索引键算成任务 ---
dbus remove checkin_task_zzmark
dbus set checkin_task_ids='none'
: >"$RESP"
sh "$KS/scripts/checkin_tasks.sh" 990011 dump >>"$LOG" 2>&1
DUMP=$(sed -n 's/^\/_resp\/990011[[:space:]]*//p' "$RESP" 2>/dev/null | tail -1)
# 回传正文经过 web_reply_json 的 json_escape，双引号是 \" 形态。
# 断言必须先还原转义再比对，否则会把「正确的回传」判成失败——
# 这是断言自身失真，比缺陷更误导人（我第一版就写错了）。
DUMP_RAW=$(printf '%s' "$DUMP" | sed -e 's/\\"/"/g' -e 's/\\\\/\\/g')
if printf '%s' "$DUMP_RAW" | grep -q '"count":0' && printf '%s' "$DUMP_RAW" | grep -q '"keys":\[\]'; then
	ok "DEF-07 0 个任务时 dump 返回 {count:0, keys:[]}"
else
	ng "DEF-07 0 个任务时 dump 返回 {count:0, keys:[]}" "实际: ${DUMP_RAW:-（无回传）}"
fi

# 恢复一个干净状态给后续卸载测试
dbus set checkin_task_ids=''

# ================================================================ 5. 卸载
section "5. 卸载插件"

sh "$KS/scripts/uninstall_checkin.sh" >"$SANDBOX/uninstall.log" 2>&1
cat "$SANDBOX/uninstall.log" >>"$LOG"

if [ -e "$KS/bin/checkin" ]; then
	ng "卸载后主程序被删除" "$KS/bin/checkin 仍存在"
else
	ok "卸载后主程序被删除"
fi

if [ -e "$KS/webs/Module_checkin.asp" ]; then
	ng "卸载后网页被删除" "Module_checkin.asp 仍存在"
else
	ok "卸载后网页被删除"
fi

if [ -e "$KS/init.d/M72checkin.sh" ]; then
	ng "卸载后开机启动链接被删除" "M72checkin.sh 仍存在"
else
	ok "卸载后开机启动链接被删除"
fi

REMAIN=$(dbus list checkin_ 2>/dev/null)
if [ -z "$REMAIN" ]; then
	ok "卸载后 dbus 里 checkin_ 前缀键被清空"
else
	ng "卸载后 dbus 里 checkin_ 前缀键被清空" "仍残留: $(echo "$REMAIN" | tr '\n' ' ')"
fi

# ================================================================ 汇总
printf '\n======================================\n'
printf '通过 %s 项，失败 %s 项\n' "$pass" "$failed"
if [ "$failed" -ne 0 ]; then
	printf '\n失败清单：\n%s' "$FAILS"
	printf '\n--- install.log（尾部 30 行）---\n'
	tail -30 "$SANDBOX/install.log" 2>/dev/null
	printf '\n--- uninstall.log（尾部 20 行）---\n'
	tail -20 "$SANDBOX/uninstall.log" 2>/dev/null
	# 失败时默认仍然清理；要看现场请自己加 KEEP_SANDBOX=1 重跑
	if [ -n "$KEEP_SANDBOX" ]; then
		printf '\n（沙盒已保留在 %s）\n' "$SANDBOX"
	fi
	exit 1
fi
echo "全部通过。"
exit 0
