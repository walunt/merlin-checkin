#!/bin/sh
# 真机环境探针 · 由 checkin-probe.js 调用
#
# 两种用法共用这一份脚本：
#   1) SSH 直跑：ssh admin@<ROUTER_IP> 'sh -s' < probe.sh
#   2) 打包成临时插件：本文件当作 install.sh，装完从 /_temp/ 读回结果
#
# 输出两类行：
#   普通行        人看的原始输出
#   @@FACT k=v    机器解析用的事实
# 结束时写 XU6J03M6，与插件日志协议一致，便于复用同一套轮询。

PATH=/koolshare/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

OUT=/tmp/upload/checkinprobe_result.txt
mkdir -p /tmp/upload 2>/dev/null
if ! : >"$OUT" 2>/dev/null; then
	OUT=/tmp/checkinprobe_result.txt
	: >"$OUT" 2>/dev/null
fi

emit() {
	printf '%s\n' "$*" 2>/dev/null
	[ -n "$OUT" ] && printf '%s\n' "$*" >>"$OUT" 2>/dev/null
}
fact() {
	printf '@@FACT %s=%s\n' "$1" "$2" 2>/dev/null
	[ -n "$OUT" ] && printf '@@FACT %s=%s\n' "$1" "$2" >>"$OUT" 2>/dev/null
}

emit "=== 签到助手 · 真机环境探针 ==="
emit "采集时间：$(date '+%Y-%m-%d %H:%M:%S %Z %z' 2>/dev/null)"

# ---------------------------------------------------------------- 1 设备
emit ""
emit "--- 1. 设备与固件 ---"
MODEL=$(nvram get odmpid 2>/dev/null)
[ -z "$MODEL" ] && MODEL=$(nvram get productid 2>/dev/null)
KERNEL=$(uname -r 2>/dev/null)
ARCH=$(uname -m 2>/dev/null)
BUILDNO=$(nvram get buildno 2>/dev/null)
EXTENDNO=$(nvram get extendno 2>/dev/null)
emit "model    = $MODEL"
emit "uname    = $(uname -a 2>/dev/null)"
emit "kernel   = $KERNEL"
emit "arch     = $ARCH"
emit "firmware = ${BUILDNO}-${EXTENDNO}"
emit "koolshare= $([ -d /koolshare ] && echo yes || echo no)  (实体: $([ -d /jffs/.koolshare ] && echo /jffs/.koolshare || echo 未知))"
fact model "$MODEL"
fact kernel "$KERNEL"
fact arch "$ARCH"
fact firmware "${BUILDNO}-${EXTENDNO}"

# ---------------------------------------------------------------- 2 时区
emit ""
emit "--- 2. 时区与时钟 ---"
D_LOCAL=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
D_UTC=$(date -u '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
D_OFFSET=$(date +%z 2>/dev/null)
D_ZONE=$(date +%Z 2>/dev/null)
D_RFC=$(date -R 2>/dev/null)
TZFILE=$(cat /etc/TZ 2>/dev/null)
emit "date        = $D_LOCAL"
emit "date -u     = $D_UTC"
emit "date -R     = $D_RFC"
emit "offset      = $D_OFFSET"
emit "zone        = $D_ZONE"
emit "/etc/TZ     = $TZFILE"
emit "nvram time_zone     = $(nvram get time_zone 2>/dev/null)"
emit "nvram time_zone_dst = $(nvram get time_zone_dst 2>/dev/null)"
fact date_local "$D_LOCAL"
fact date_utc "$D_UTC"
fact tz_offset "$D_OFFSET"
fact tz_zone "$D_ZONE"
fact etc_tz "$TZFILE"
fact nvram_time_zone "$(nvram get time_zone 2>/dev/null)"

# ---------------------------------------------------------------- 3 CA
emit ""
emit "--- 3. CA 证书（HTTPS 前提）---"
if [ -d /etc/ssl/certs ]; then
	N_CERTS=$(ls /etc/ssl/certs 2>/dev/null | wc -l | tr -d ' ')
	emit "/etc/ssl/certs 存在，条目数 = $N_CERTS"
	emit "前 5 项：$(ls /etc/ssl/certs 2>/dev/null | head -5 | tr '\n' ' ')"
	fact ssl_certs_dir yes
	fact ssl_certs_count "$N_CERTS"
else
	emit "/etc/ssl/certs 不存在"
	fact ssl_certs_dir no
	fact ssl_certs_count 0
fi
for f in /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-bundle.crt \
	/etc/ssl/cert.pem /etc/ssl/certs/cert.pem /jffs/ssl/certs/ca-certificates.crt \
	/etc/ssl/certs/smzdm.crt /jffs/.cert/cert.pem; do
	[ -f "$f" ] && emit "证书文件：$f ($(wc -c <"$f" 2>/dev/null | tr -d ' ') bytes)"
done
BUNDLE=$(ls /etc/ssl/certs/*.crt /etc/ssl/certs/*.pem 2>/dev/null | head -1)
emit "首个证书文件 = ${BUNDLE:-（无）}"
fact ssl_bundle "$BUNDLE"

# ---------------------------------------------------------------- 4 HTTPS
emit ""
emit "--- 4. HTTPS 实连测试 ---"
if type curl >/dev/null 2>&1; then
	CODE=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 https://user-api.smzdm.com/ 2>/tmp/probe_curl_err.txt)
	RC=$?
	CERR=$(cat /tmp/probe_curl_err.txt 2>/dev/null | head -2 | tr '\n' ' ')
	rm -f /tmp/probe_curl_err.txt
	emit "curl https://user-api.smzdm.com/ => http_code=$CODE rc=$RC"
	[ -n "$CERR" ] && emit "curl stderr: $CERR"
	fact https_code "$CODE"
	fact https_curl_rc "$RC"
	fact https_err "$CERR"
else
	emit "curl 不存在，跳过 HTTPS 实连"
	fact https_code missing
fi

# ---------------------------------------------------------------- 5 命令
emit ""
emit "--- 5. 命令可用性 ---"
for c in flock usleep curl wget python3 md5sum sha256sum awk sed tr cut grep \
	base64 tar gzip tee nvram dbus killall pidof; do
	if type "$c" >/dev/null 2>&1; then
		emit "  $c : $(type "$c" 2>&1 | head -1)"
		fact "cmd_$c" yes
	else
		emit "  $c : MISSING"
		fact "cmd_$c" no
	fi
done

# ---------------------------------------------------------------- 6 flock
emit ""
emit "--- 6. flock 实测（锁文件能不能真加上）---"
if type flock >/dev/null 2>&1; then
	rm -f /tmp/checkinprobe.lock 2>/dev/null
	(
		exec 1000>/tmp/checkinprobe.lock
		if flock -x 1000 2>/dev/null; then
			emit "flock -x 加锁成功"
			fact flock_works yes
			flock -u 1000 2>/dev/null
		else
			emit "flock -x 加锁失败"
			fact flock_works no
		fi
	)
	rm -f /tmp/checkinprobe.lock 2>/dev/null
else
	emit "flock 不存在，无法加锁"
	fact flock_works no
fi

# ---------------------------------------------------------------- 7 主程序
emit ""
emit "--- 7. Go 主程序 ---"
BIN=/koolshare/bin/checkin
if [ -f "$BIN" ]; then
	emit "ls   : $(ls -l "$BIN" 2>&1)"
	emit "magic: $(head -c 4 "$BIN" 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \n')"
	if [ -x "$BIN" ]; then
		V=$("$BIN" version 2>&1)
		RC=$?
		emit "checkin version => [$V] rc=$RC"
		fact checkin_version "$V"
		fact checkin_version_rc "$RC"
	else
		emit "$BIN 存在但不可执行"
		fact checkin_version_rc not_executable
	fi
else
	emit "$BIN 不存在"
	fact checkin_version_rc missing
fi

# ---------------------------------------------------------------- 8 空间
emit ""
emit "--- 8. 空间 ---"
emit "/tmp  : $(df -h /tmp 2>/dev/null | tail -1)"
emit "/jffs : $(df -h /jffs 2>/dev/null | tail -1)"

# ---------------------------------------------------------------- 9 配置
emit ""
emit "--- 9. 插件配置（不含凭据）---"
emit "checkin_enable   = $(dbus get checkin_enable 2>/dev/null)"
emit "checkin_time     = $(dbus get checkin_time 2>/dev/null)"
emit "checkin_timeout  = $(dbus get checkin_timeout 2>/dev/null)"
emit "checkin_task_ids = $(dbus get checkin_task_ids 2>/dev/null)"
emit "configs 目录     : $(ls -l /koolshare/configs/checkin/ 2>&1 | tr '\n' '|')"
emit "运行中           : $(pidof checkin 2>/dev/null)"
fact checkin_enable "$(dbus get checkin_enable 2>/dev/null)"
fact checkin_task_ids "$(dbus get checkin_task_ids 2>/dev/null)"
fact checkin_pid "$(pidof checkin 2>/dev/null)"

emit ""
emit "=== 探针结束 ==="
emit "XU6J03M6"

# ---------------------------------------------------------------- 说明
# 本文件被当作临时插件的 install.sh 使用。
#
# 这里**故意不做自清理**：
#   离线安装器会 grep 脚本内容，命中软件中心内部安装脚本的名字
#   （见 checkin_config.sh 顶部警告）就判定为恶意脚本并拒绝安装。
#   自清理逻辑必然要提到那些关键字，一写就装不上。
#
# 代价：探针会作为一个临时插件留在软件中心列表里，名字 checkinprobe。
# 这是可接受的——它不写 dbus 配置键、不改动 checkin 插件的任何文件。
# 验收结束后由人工在软件中心「卸载」即可，或用 tools/ 下的清理脚本。

# 作为 install.sh 使用时必须返回 0，否则软件中心判安装失败
exit 0
