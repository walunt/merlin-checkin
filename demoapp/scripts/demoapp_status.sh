#!/bin/sh
#
# demoapp 状态查询脚本
#
# 网页通过 POST /_api/ 调用：{"method":"demoapp_status.sh","params":[1]}
# http_response 把结果回给 3030 端口上的 httpdb，成为 AJAX 的 response.result。
# 前端拿到后 5 秒轮询一次，所以这里只做轻量检查。

source ${KSROOT:-/koolshare}/scripts/base.sh

PIDFILE="${KSROOT:-/koolshare}/configs/demoapp/demoapp.pid"
LOGTIME=$(TZ=UTC-8 date -R "+%Y-%m-%d %H:%M:%S")

# 优先用 pidfile（脚本型主程序 pidof 抓不到），再退回 pidof（二进制型主程序）
demoapp_pid=""
if [ -f "${PIDFILE}" ]; then
	_p=$(cat "${PIDFILE}" 2>/dev/null)
	[ -n "${_p}" ] && kill -0 "${_p}" 2>/dev/null && demoapp_pid="${_p}"
fi
[ -z "${demoapp_pid}" ] && demoapp_pid=$(pidof demoapp 2>/dev/null)

if [ -n "${demoapp_pid}" ]; then
	http_response "【${LOGTIME}】示例插件运行正常！（PID：${demoapp_pid}）"
else
	http_response "【${LOGTIME}】示例插件未运行！"
fi
