#!/bin/sh
#
# checkin 启停控制脚本
#
# 调用方式：
#   sh checkin_config.sh start        开机启动（由 init.d/M72checkin.sh 软链触发）
#   sh checkin_config.sh stop         停止
#   sh checkin_config.sh restart      重启
#   sh checkin_config.sh web_submit   网页点「提交」时调用
#   sh checkin_config.sh run [id]     立即签到一次（供网页「立即签到」调用）
#
# 网页提交约定（软件中心 1.5 代）：
#   POST /_api/  {method:"checkin_config.sh", params:["web_submit"], fields:{...}}
#   httpdb 先写 dbus，再带 $1="web_submit" 调用本脚本
#   日志写 /tmp/upload/checkin_log.txt，以 XU6J03M6 结尾，前端据此判断结束
#
# 注意：脚本里绝不要出现软件中心内部安装脚本的名字，
#      离线安装器会 grep 那两个关键字，命中即判定恶意脚本并拒绝安装。

# checkin_lib.sh 会载入固件 base.sh，并对 http_response/logger/dbus 做兜底。
# 绝对路径优先，理由见 checkin_lib.sh 顶部说明。
for _lib in "${KSROOT:-/koolshare}/scripts/checkin_lib.sh" "/koolshare/scripts/checkin_lib.sh" "$(dirname "$0")/checkin_lib.sh"; do
	if [ -f "${_lib}" ]; then
		. "${_lib}"
		break
	fi
done
unset _lib
dbus_export checkin_
LOG_FILE=/tmp/upload/checkin_log.txt
LOCK_FILE=/var/lock/checkin.lock
CONF_DIR=${KSROOT:-/koolshare}/configs/checkin
PIDFILE="${CONF_DIR}/checkin.pid"
BIN=${KSROOT:-/koolshare}/bin/checkin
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
	pidof checkin 2>/dev/null
}

# 把 dbus 里的标量配置导出成环境变量，供 Go 程序读取。
# 敏感值（token / var_*）走环境变量而不是配置文件，避免随配置导出泄露。
export_checkin_env() {
	export CHECKIN_TIME="${checkin_time:-08:00}"
	export CHECKIN_TOKEN="${checkin_token}"
	export CHECKIN_RUN_ON_BOOT="${checkin_run_on_boot:-0}"
	export CHECKIN_TIMEOUT="${checkin_timeout:-20}"
	export KSROOT="${KSROOT:-/koolshare}"
	export CHECKIN_LOG_FILE="${LOG_FILE}"
	export GOGC=40
	# 动态导出 checkin_var_* 为 CHECKIN_VAR_*
	for _k in $(dbus list checkin_var_ 2>/dev/null | cut -d "=" -f 1); do
		_v=$(dbus get "${_k}" 2>/dev/null)
		_n=$(echo "${_k}" | sed 's/^checkin_var_//' | tr 'a-z' 'A-Z')
		export "CHECKIN_VAR_${_n}=${_v}"
	done
}

# 把 dbus 里的 checkin_task_<id> 键汇总成 tasks.json，供 Go 程序读取。
#
# 为什么绕这一圈：
#   软件中心的 httpdb 只给 POST /_api/ 一个通道，它的做法是把 fields 逐项
#   dbus set 再调脚本，脚本拿不到原始 POST 体。所以网页提交的任务配置
#   必然落在 dbus 键上，再由这里汇总成文件。
#   一个任务一个键（而不是整份 JSON 塞一个键），是为了避开单键长度上限。
#
# 删除任务的处理：
#   httpdb 只能 dbus set 不能 dbus remove，所以网页把要删的任务从
#   checkin_task_ids 索引里去掉，这里按索引取任务，不在索引里的键视为
#   已删除并清理掉，避免残留。
sync_tasks_json() {
	local out="${CONF_DIR}/tasks.json"
	local tmp="${out}.tmp"
	local ids n=0

	mkdir -p "${CONF_DIR}" 2>/dev/null
	ids=$(dbus get checkin_task_ids 2>/dev/null)

	# 索引缺失（首次使用或从旧版升级）时退化为扫描全部任务键。
	#
	# 这里**故意不跳过** checkin_task_ids，与另外两处（清理循环、do_dump）不同。
	# 理由：dbus list 是前缀匹配，索引键会被扫成 "ids"，但后续按 id 去取
	# checkin_task_ids 时，值里没有 { 开头，被下面的「只接受对象形式」判掉，
	# 不会写进 tasks.json；而它不在 ids 里这件事也不影响清理循环（那里另跳过了）。
	#
	# 关键：这个 fallback 是旧版升级兼容的唯一入口。
	# 用户删光任务时前端发的是哨兵值 "none"（见 Module_checkin.asp），
	# 索引非空 → 不进这里 → 残留任务键被清理，任务不会复活（DEF-05）。
	# 若哪天有人把哨兵改回空字符串，删光任务就会退化成「索引缺失」，
	# 走这个 fallback 把残留键全捞回来——DEF-05 会原地复活。
	if [ -z "${ids}" ]; then
		ids=$(dbus list checkin_task_ 2>/dev/null | cut -d "=" -f 1 | sed 's/^checkin_task_//' | tr '\n' ',')
	fi

	printf '{\n  "schema_version": 1,\n  "tasks": [\n' >"${tmp}"

	# 按逗号拆 id 逐个取
	_old_ifs="$IFS"
	IFS=','
	for _id in ${ids}; do
		_id=$(echo "${_id}" | tr -d ' \t\r\n')
		[ -z "${_id}" ] && continue
		# id 必须是 dbus 键名安全字符，防止拼出奇怪的键
		case "${_id}" in
		*[!a-z0-9_]*) continue ;;
		esac
		_v=$(dbus get "checkin_task_${_id}" 2>/dev/null)
		[ -z "${_v}" ] && continue
		# 还原 dbus get 的 eval 安全转义（DEF-01）。
		#
		# dbus get 的输出是「可被 eval 还原」的形式：\ -> \\，同时 " -> \"。
		# 不还原就直接拼进 tasks.json，文件里会出现 \" 这种非法转义，
		# Go 侧报 invalid character '\\'，配置读取失败 → 零任务执行。
		#
		# 两步缺一不可：
		#   只做 s/\\"/"/g 会把正则里的 \s 变成 \\s，判定永远匹配不上，
		#   而且是**静默失败**——日志看着正常，签到永远不生效。这比报错更危险。
		#
		# 绝不能用 eval 还原：dbus get **不转义** $ 和反引号，
		# eval 会执行其中的命令替换，是 root 权限的命令注入。
		_v=$(printf '%s' "${_v}" | sed -e 's/\\\\/\\/g' -e 's/\\"/"/g')
		# 只接受对象形式的任务定义，避免脏数据写坏文件
		case "${_v}" in
		\{*) ;;
		*) continue ;;
		esac
		[ "${n}" -gt 0 ] && printf ',\n' >>"${tmp}"
		printf '    %s' "${_v}" >>"${tmp}"
		n=$((n + 1))
	done
	IFS="$_old_ifs"

	printf '\n  ]\n}\n' >>"${tmp}"

	# 清理不在索引里的残留任务键
	#
	# DEF-04：dbus list 是**前缀匹配**，checkin_task_ 会把索引键
	# checkin_task_ids 一起返回，此时 _sid = "ids"，必然不在索引里，
	# 于是每次提交都会把索引键自己删掉。必须显式跳过。
	for _k in $(dbus list checkin_task_ 2>/dev/null | cut -d "=" -f 1); do
		[ "${_k}" = "checkin_task_ids" ] && continue
		_sid=$(echo "${_k}" | sed 's/^checkin_task_//')
		case ",${ids}," in
		*",${_sid},"*) ;;
		*) dbus remove "${_k}" >/dev/null 2>&1 ;;
		esac
	done

	# 校验生成的 tasks.json，格式坏掉时**不覆盖**原配置。
	#
	# 原实现只在有 python3 时才校验，而真机（梅林固件）没有 python3，
	# 于是这段代码在目标平台上完全不生效：喂 {invalid} 也会照常覆盖，
	# 用户看到「已同步 1 个」但实际写进了一份坏配置。
	#
	# 改用 Go 主程序自己的解析器：它就在目标机器上，且与真正读配置的是同一份代码。
	# 先做一次不依赖任何外部程序的快速体检（首尾字符 + 括号配平），
	# 再用 Go 复核，两层都不通过就拒绝。
	if ! json_quick_check "${tmp}"; then
		echo_date "任务配置格式有误，保留原配置（本次解析到 ${n} 个任务）。"
		rm -f "${tmp}"
		return 1
	fi
	# 第二道防线依赖主程序可执行。若它缺失/不可执行，这条会被**静默短路**，
	# 只剩 json_quick_check 那层——而那一层会放行 {invalid} 这类语法错误。
	# 所以短路必须留下痕迹，不能让「校验没跑」看起来像「校验通过」。
	if [ ! -x "${BIN}" ]; then
		echo_date "警告：主程序 ${BIN} 不可执行，本次只做了结构校验，未做完整 JSON 校验。"
	elif ! "${BIN}" check-config "${tmp}" >/dev/null 2>&1; then
		echo_date "任务配置未通过主程序校验，保留原配置（本次解析到 ${n} 个任务）。"
		rm -f "${tmp}"
		return 1
	fi

	mv -f "${tmp}" "${out}"
	chmod 600 "${out}" 2>/dev/null
	echo_date "已同步 ${n} 个签到任务到配置文件。"
	return 0
}

start_checkin() {
	# 开机启动前确保启动链接存在
	if [ ! -L "/koolshare/init.d/M72checkin.sh" ]; then
		echo_date "添加开机启动..."
		ln -sf /koolshare/scripts/checkin_config.sh /koolshare/init.d/M72checkin.sh
	fi

	local OLD
	OLD=$(get_pid)
	if [ -n "${OLD}" ]; then
		echo_date "签到助手已在运行，pid：${OLD}"
		return 0
	fi

	echo_date "启动签到助手主程序..."
	mkdir -p "${CONF_DIR}"
	chmod 700 "${CONF_DIR}" >/dev/null 2>&1
	export_checkin_env
	cd "${CONF_DIR}" || exit 1
	"${BIN}" daemon >/dev/null 2>&1 &

	local SDPID
	local i=10
	until [ -n "${SDPID}" ]; do
		i=$((i - 1))
		SDPID=$(get_pid)
		if [ "${i}" -lt 1 ]; then
			echo_date "签到助手进程启动失败！"
			echo_date "可能是内存不足，建议开启虚拟内存后重试！"
			return 1
		fi
		usleep 450000
	done
	echo_date "主进程启动成功，pid：${SDPID}"
	return 0
}

stop_checkin() {
	local PID
	PID=$(get_pid)
	if [ -n "${PID}" ]; then
		echo_date "停止签到助手主进程，pid：${PID}"
		kill "${PID}" >/dev/null 2>&1
		local i=5
		while [ "${i}" -gt 0 ] && kill -0 "${PID}" 2>/dev/null; do
			i=$((i - 1))
			usleep 200000
		done
		kill -9 "${PID}" >/dev/null 2>&1
	fi
	# 兜底：二进制型主程序可能残留
	pidof checkin >/dev/null 2>&1 && killall checkin >/dev/null 2>&1
	rm -f "${PIDFILE}" >/dev/null 2>&1
}

do_start() {
	set_lock
	if [ "${checkin_enable}" == "1" ]; then
		logger "[软件中心]: 启动签到助手！"
		start_checkin
	else
		logger "[软件中心]: 签到助手未开启，跳过开机启动！"
	fi
	unset_lock
}

do_stop() {
	set_lock
	stop_checkin
	unset_lock
}

do_restart() {
	set_lock
	stop_checkin
	[ "${checkin_enable}" == "1" ] && start_checkin
	unset_lock
}

# 立即签到一次。先回响应让前端不卡，再执行；结果写日志由前端轮询。
do_run() {
	set_lock
	true >"${LOG_FILE}"
	web_reply "${ID:-$1}"
	export_checkin_env
	"${BIN}" run "${1}" >>"${LOG_FILE}" 2>&1
	# Go 程序自己会写结束符；二进制缺失或崩溃时这里补一个，
	# 否则前端会一直轮询下去。已写过就不重复追加，避免日志里留一行残字。
	if ! grep -q "XU6J03M6" "${LOG_FILE}" 2>/dev/null; then
		echo XU6J03M6 >>"${LOG_FILE}"
	fi
	unset_lock
}

# 网页提交：应用 dbus 里的配置，然后按开关状态重启或停止主程序
do_web_submit() {
	set_lock
	true >"${LOG_FILE}"
	web_reply "${ID:-$1}"

	echo_date "======================= 应用配置 ========================" | tee -a "${LOG_FILE}"
	echo_date "默认执行时刻：${checkin_time:-08:00}（未单独设置时刻的任务使用）" | tee -a "${LOG_FILE}"

	# 把 dbus 里的任务键汇总成 tasks.json（网页提交的任务配置落在 dbus 上）
	sync_tasks_json | tee -a "${LOG_FILE}"

	if [ "${checkin_enable}" == "1" ]; then
		stop_checkin | tee -a "${LOG_FILE}"
		start_checkin | tee -a "${LOG_FILE}"
	else
		echo_date "======================= 关闭插件 ========================" | tee -a "${LOG_FILE}"
		stop_checkin | tee -a "${LOG_FILE}"
		echo_date "签到助手已停止运行。" | tee -a "${LOG_FILE}"
	fi
	echo XU6J03M6 | tee -a "${LOG_FILE}"
	unset_lock
}

# ---------------------------------------------------------------- 分派
#
# 两个入口的参数位置不同，必须分开判断：
#
#   1) 网页 AJAX（httpdb 调起）：
#      {"id": <随机数>, "method":"checkin_config.sh", "params":["web_submit"]}
#      → $1 = 随机数字 id（base.sh 里 ID=$1，回传路径 /_resp/$1）
#      → $2 = params[0] = 动作名
#
#   2) init.d 开机脚本 / 命令行调试：
#      sh checkin_config.sh start
#      → $1 = 动作名，没有数字 id
#
# 判断依据就是 $1 是不是纯数字：是数字说明来自 httpdb。
#
# 回传通道用的 id 由 checkin_lib.sh 统一兜底成全局 ID（见那里的说明）。

case "${1:-}" in
'' | *[!0-9]*)
	# 不是 httpdb 调用：动作名在 $1
	case "${1:-}" in
	start) do_start ;;
	stop) do_stop ;;
	restart) do_restart ;;
	run) do_run "" ;;
	web_submit) do_web_submit ;;
	*)
		# 未知动作必须回话。
		#
		# 没有这个兜底时，脚本什么都不做也不回传，httpdb 那边就永远等不到
		# /_resp/<id>，前端 AJAX 一直挂到超时——用户看到的是「点了没反应、
		# 一直转圈」，而且没有任何可排查的提示（httpdb 最终报 -8）。
		# 典型触发场景：网页与插件版本不一致（旧页面 + 新插件）。
		#
		# 用 web_reply_json 而不是 web_reply：前端按 JSON 解析，纯文本会让
		# jQuery 的 dataType:"json" 直接解析失败，success 回调根本不进。
		web_reply_json '{"ok":false,"msg":"未知动作，可选 start / stop / restart / run / web_submit"}'
		;;
	esac
	;;
*)
	# httpdb 调用：动作名在 $2
	# ID 由 checkin_lib.sh 从 $1 捕获（base.sh 的 ID=$1），
	# web_reply_json 靠 ${ID:-} 判断回传通道，这里不要动它。
	case "${2:-}" in
	start) do_start ;;
	stop) do_stop ;;
	restart) do_restart ;;
	run) do_run "${3:-}" ;;
	web_submit) do_web_submit ;;
	*)
		web_reply_json '{"ok":false,"msg":"未知动作，可选 start / stop / restart / run / web_submit"}'
		;;
	esac
	;;
esac
