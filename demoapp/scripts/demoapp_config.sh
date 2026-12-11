#!/bin/sh
#
# demoapp 启停控制脚本
#
# 调用方式：
#   sh demoapp_config.sh start        开机启动（由 init.d/M72demoapp.sh 软链触发）
#   sh demoapp_config.sh stop         停止
#   sh demoapp_config.sh restart      重启
#   sh demoapp_config.sh web_submit   网页点「提交」时调用
#
# 网页提交约定（软件中心 1.5 代）：
#   POST /_api/  {method:"demoapp_config.sh", params:["web_submit"], fields:{...}}
#   httpdb 先写 dbus，再带 $1="web_submit" 调用本脚本
#   日志写 /tmp/upload/demoapp_log.txt，以 XU6J03M6 结尾，前端据此判断结束
#
# 注意：脚本里绝不要出现软件中心内部脚本的名字（安装器 / 离线安装器那两个），
#      离线安装器会 grep 这两个关键字，命中即判定恶意脚本并拒绝安装。

source /koolshare/scripts/base.sh
eval $(dbus export demoapp_)
LOG_FILE=/tmp/upload/demoapp_log.txt
LOCK_FILE=/var/lock/demoapp.lock
CONF_DIR=/koolshare/configs/demoapp
PIDFILE="${CONF_DIR}/demoapp.pid"
alias echo_date='echo 【$(TZ=UTC-8 date -R +%Y年%m月%d日\ %X)】:'

set_lock() {
	exec 1000>"${LOCK_FILE}"
	flock -x 1000
}

unset_lock() {
	flock -u 1000
	rm -rf "${LOCK_FILE}"
}

# 取 pid：优先 pidfile，退回 pidof
get_pid() {
	local _p=""
	if [ -f "${PIDFILE}" ]; then
		_p=$(cat "${PIDFILE}" 2>/dev/null)
		[ -n "${_p}" ] && kill -0 "${_p}" 2>/dev/null && echo "${_p}" && return 0
	fi
	pidof demoapp 2>/dev/null
}

start_demoapp() {
	# 开机启动前确保启动链接存在
	if [ ! -L "/koolshare/init.d/M72demoapp.sh" ]; then
		echo_date "添加开机启动..."
		ln -sf /koolshare/scripts/demoapp_config.sh /koolshare/init.d/M72demoapp.sh
	fi

	local OLD
	OLD=$(get_pid)
	if [ -n "${OLD}" ]; then
		echo_date "示例插件已在运行，pid：${OLD}"
		return 0
	fi

	echo_date "启动示例插件主程序..."
	mkdir -p "${CONF_DIR}"
	export DEMOAPP_INTERVAL="${demoapp_interval:-10}"
	cd "${CONF_DIR}" || exit 1
	/koolshare/bin/demoapp >/dev/null 2>&1 &

	local SDPID
	local i=10
	until [ -n "${SDPID}" ]; do
		i=$((i - 1))
		SDPID=$(get_pid)
		if [ "${i}" -lt 1 ]; then
			echo_date "示例插件进程启动失败！"
			echo_date "可能是内存不足，建议开启虚拟内存后重试！"
			return 1
		fi
		usleep 450000
	done
	echo_date "主进程启动成功，pid：${SDPID}"
	return 0
}

stop_demoapp() {
	local PID
	PID=$(get_pid)
	if [ -n "${PID}" ]; then
		echo_date "停止示例插件主进程，pid：${PID}"
		kill "${PID}" >/dev/null 2>&1
		local i=5
		while [ "${i}" -gt 0 ] && kill -0 "${PID}" 2>/dev/null; do
			i=$((i - 1))
			usleep 200000
		done
		kill -9 "${PID}" >/dev/null 2>&1
	fi
	# 兜底：二进制型主程序可能残留
	pidof demoapp >/dev/null 2>&1 && killall demoapp >/dev/null 2>&1
	rm -f "${PIDFILE}" >/dev/null 2>&1
}

case $1 in
start)
	set_lock
	if [ "${demoapp_enable}" == "1" ]; then
		logger "[软件中心]: 启动示例插件！"
		start_demoapp
	else
		logger "[软件中心]: 示例插件未开启，跳过开机启动！"
	fi
	unset_lock
	;;
stop)
	set_lock
	stop_demoapp
	unset_lock
	;;
restart)
	set_lock
	stop_demoapp
	[ "${demoapp_enable}" == "1" ] && start_demoapp
	unset_lock
	;;
esac

# 网页提交：$2 == web_submit 时进入
case $2 in
web_submit)
	set_lock
	true >"${LOG_FILE}"
	http_response "$1"
	if [ "${demoapp_enable}" == "1" ]; then
		echo_date "======================= 应用配置 ========================" | tee -a "${LOG_FILE}"
		stop_demoapp | tee -a "${LOG_FILE}"
		start_demoapp | tee -a "${LOG_FILE}"
	else
		echo_date "======================= 关闭插件 ========================" | tee -a "${LOG_FILE}"
		stop_demoapp | tee -a "${LOG_FILE}"
		echo_date "示例插件已停止运行。" | tee -a "${LOG_FILE}"
	fi
	echo XU6J03M6 | tee -a "${LOG_FILE}"
	unset_lock
	;;
esac
