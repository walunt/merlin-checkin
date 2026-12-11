#!/bin/sh
#
# checkin 辅助数据脚本（给网页读预设、读历史结果）
#
# 为什么任务配置走 dbus 而不是直接写文件：
#   软件中心的 httpdb 只提供 POST /_api/ 一个通道，它的工作方式是
#   把请求里的 fields 逐项 dbus set，再调用脚本。脚本拿不到原始 POST 体。
#   所以任务配置的传输通道必须是 dbus 键：
#       checkin_task_<任务id> = 该任务的紧凑 JSON
#   再由 checkin_config.sh 的 sync_tasks_json 汇总成 tasks.json 给 Go 程序读。
#
# 每个任务单独一个键而不是整份 JSON 塞一个键，是因为：
#   nvram 单个键有长度上限（约 4KB），Cookie 动辄几百字符，
#   多站点叠加会撑爆；拆成每任务一个键则各自独立、互不影响。
#
# 网页调用（软件中心 1.5 代）：
#   {"method":"checkin_tasks.sh","params":["presets"]}   读内置预设
#   {"method":"checkin_tasks.sh","params":["results"]}   读最近执行结果
#
# 参数约定（由固件 Module_Softcenter.asp + base.sh 反推确认）：
#   $1 = 前端 AJAX 的随机数字 id，base.sh 里 ID=$1，回传路径 /_resp/$1
#   $2 = 前端 params[0]，也就是下面 case 里判断的动作名

# 绝对路径优先：httpdb 调脚本时 $0 不保证是绝对路径，
# 用 $(dirname $0) 拼相对路径一旦落空，`.` 会直接终止脚本。
for _lib in "${KSROOT:-/koolshare}/scripts/checkin_lib.sh" "/koolshare/scripts/checkin_lib.sh" "$(dirname "$0")/checkin_lib.sh"; do
	if [ -f "${_lib}" ]; then
		. "${_lib}"
		break
	fi
done
unset _lib

CONF_DIR="${KSROOT:-/koolshare}/configs/checkin"
STATE="${CONF_DIR}/state.json"
BIN="${KSROOT:-/koolshare}/bin/checkin"

do_presets() {
	local presets='[]'
	if [ -x "${BIN}" ]; then
		presets=$("${BIN}" presets 2>/dev/null)
		[ -z "${presets}" ] && presets='[]'
	fi
	web_reply_json "${presets}"
}

do_results() {
	if [ -f "${STATE}" ]; then
		web_reply_json "$(cat "${STATE}" 2>/dev/null)"
	else
		web_reply_json '{"last_run_date":"","history":[]}'
	fi
}

do_plan() {
	# 1.6 新增：各任务下次执行 + 路由器当前时间（F-08）。
	#
	# 为什么不在脚本里算：next_run 必须与 daemon 的到期判定同源（§3.3），
	# 分开算必然出现「页面显示下周一、实际周三跑了」。所以这里只做转发。
	#
	# BIN 不可执行时回一个空结构，别让前端 JSON.parse 抛异常。
	local plan='{"now":"","tasks":[]}'
	if [ -x "${BIN}" ]; then
		plan=$("${BIN}" plan 2>/dev/null)
		[ -z "${plan}" ] && plan='{"now":"","tasks":[]}'
	fi
	web_reply_json "${plan}"
}

do_dump() {
	# 调试用：列出当前 dbus 里存在的任务键名。
	#
	# 只回键名、不回键值：键值里可能含引号和换行，拼进 JSON 极易出错
	# （空值还会让前端 JSON.parse("") 直接抛异常）。键名固定是
	# checkin_task_<任务id>，字符集安全，可以无转义地放进 JSON 数组。
	local names="" n=0 k
	for k in $(dbus list checkin_task_ 2>/dev/null | cut -d "=" -f 1); do
		# DEF-07：dbus list 是前缀匹配，checkin_task_ 会把索引键
		# checkin_task_ids 一起返回。不跳过它，0 个任务时 dump 会报 count=1。
		# 这是 DEF-04 的同一根因，三处使用点必须都处理。
		[ "${k}" = "checkin_task_ids" ] && continue
		names="${names}${names:+,}\"${k}\""
		n=$((n + 1))
	done
	web_reply_json "{\"count\":${n},\"keys\":[${names}]}"
}

case "$2" in
presets)
	do_presets
	;;
results)
	do_results
	;;
dump)
	do_dump
	;;
plan)
	do_plan
	;;
*)
	web_reply_json '{"ok":false,"msg":"未知动作，可选 presets / results / dump / plan"}'
	;;
esac
