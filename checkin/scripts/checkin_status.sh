#!/bin/sh
#
# checkin 状态查询脚本
#
# 网页通过 POST /_api/ 调用：{"method":"checkin_status.sh","params":[1]}
# http_response 把结果回给 3030 端口上的 httpdb，成为 AJAX 的 response.result。
# 前端每 5 秒轮询一次，所以这里只做轻量检查。
#
# 参数约定：$1 = 前端 AJAX 的随机数字 id（base.sh 里 ID=$1，回传路径 /_resp/$1）；
#           $2 = 前端 params[0]，本脚本用不到，不判断。

# 绝对路径优先，理由见 checkin_lib.sh 顶部说明。
for _lib in "${KSROOT:-/koolshare}/scripts/checkin_lib.sh" "/koolshare/scripts/checkin_lib.sh" "$(dirname "$0")/checkin_lib.sh"; do
	if [ -f "${_lib}" ]; then
		. "${_lib}"
		break
	fi
done
unset _lib

CONF_DIR="${KSROOT:-/koolshare}/configs/checkin"
PIDFILE="${CONF_DIR}/checkin.pid"
STATE="${CONF_DIR}/state.json"
LOGTIME=$(TZ=UTC-8 date -R "+%Y-%m-%d %H:%M:%S")

checkin_pid=""
if [ -f "${PIDFILE}" ]; then
	_p=$(cat "${PIDFILE}" 2>/dev/null)
	[ -n "${_p}" ] && kill -0 "${_p}" 2>/dev/null && checkin_pid="${_p}"
fi
[ -z "${checkin_pid}" ] && checkin_pid=$(pidof checkin 2>/dev/null)

# 上次执行日期：state.json 里的 last_run_date
LAST=""
if [ -f "${STATE}" ]; then
	LAST=$(grep -o '"last_run_date"[[:space:]]*:[[:space:]]*"[^"]*"' "${STATE}" 2>/dev/null | sed 's/.*"\([^"]*\)"$/\1/')
fi
[ -z "${LAST}" ] && LAST="从未执行"

if [ -n "${checkin_pid}" ]; then
	web_reply "【${LOGTIME}】运行正常（PID：${checkin_pid}），上次执行：${LAST}"
else
	web_reply "【${LOGTIME}】未运行，上次执行：${LAST}"
fi
