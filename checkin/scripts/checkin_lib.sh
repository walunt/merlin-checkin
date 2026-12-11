#!/bin/sh
#
# checkin 公共兼容层
#
# 为什么需要这个文件：
#   base.sh 是固件自带的脚本（/koolshare/scripts/base.sh），
#   不同固件版本里它提供的函数集合并不一致。
#   所以这里对用到的函数做存在性检测 + 兜底实现，
#   避免因为某个固件缺少某个函数导致整个插件不可用。
#
# 被 checkin_config.sh / checkin_status.sh / checkin_tasks.sh 引用。

# ---------------------------------------------------------------- 固件基础库
#
# base.sh 提供 http_response / KSROOT / PATH / ID / LANIP / _LOG / echo_date。
# 它在不同固件版本里的内容不完全一致，所以多路径探测后再载入。
#
# 为什么必须显式探测再 source：
#   `.` 一个不存在的文件在 ash 里会直接终止整个脚本，后面的代码一行都不执行，
#   网页那边的 AJAX 就只能一直等到超时——表现就是下拉框空、状态栏不动。
for _base in "${KSROOT:-/koolshare}/scripts/base.sh" "/koolshare/scripts/base.sh"; do
	if [ -f "${_base}" ]; then
		. "${_base}"
		break
	fi
done
unset _base

# base.sh 会用 ID=$1 记录回传通道的 id。它没载入成功时这里补一份，
# 否则函数里引用 ${ID} 会拿到空值、回传路径退化成 /_resp/。
: "${ID:=${1:-}}"

# http_response：把结果回传给 httpdb，成为网页 AJAX 的 response.result
#
# 固件实现（softcenter/softcenter/scripts/base.sh，24 行版）是：
#   http_response() { ARG0="$@"; curl -X POST -d "$ARG0" http://$LANIP:3030/_resp/$ID; }
#
# 也就是说：
#   * 正文（"$@"）由脚本自己作为 POST body 发出去；
#   * 目标路径 /_resp/$ID 里的 ID，是 base.sh 在载入时从 $1 捕获的
#     前端 AJAX 随机数字 id（base.sh 第 12 行 ID=$1）。
#   * 这是「脚本作为客户端主动 POST」，不是「服务端监听端口」。
#
# 方向搞反（用 nc -l 去监听 3030）会让 httpdb 永远收不到结果：
# 等待中的那条 AJAX 连接没人回话，前端 success 回调不触发，
# 预设下拉框就空着、状态栏就卡在初始文字上。
#
# 只在 base.sh 没有提供 http_response 时才启用这份同语义兜底。
if ! type http_response >/dev/null 2>&1; then
	http_response() {
		_rp_body="$*"
		: "${LANIP:=127.0.0.1}"
		_rp_id="${ID:-}"
		[ -z "${_rp_id}" ] && _rp_id="$1"
		case "${_rp_id}" in
		'' | *[!0-9]*)
			# 没有数字 id 说明不是 httpdb 调用，直接打印，不发请求
			printf '%s\n' "${_rp_body}"
			return 0
			;;
		esac
		if type curl >/dev/null 2>&1; then
			curl -s -X POST -d "${_rp_body}" "http://${LANIP}:3030/_resp/${_rp_id}" >/dev/null 2>&1
		else
			printf '%s\n' "${_rp_body}"
		fi
	}
fi

# web_reply：只在该脚本由 httpdb（网页 AJAX）调起时才回传结果。
#
# httpdb 调用脚本时的 argv 是：
#   argv[1] = 前端 AJAX 里的数字 id
#   argv[2] = 前端 params[0]，即动作名
# 依据：固件自己的 Module_Softcenter.asp 里写的是
#   {"id": id, "method": "ks_app_install.sh", "params":[arg], "fields": ""}
# 而回调里断言 response.result == id，脚本侧则是 http_response $1，
# 两相对照即知 $1 是 id、动作名在 $2。
#
# init.d 开机脚本和命令行手动调试调用时没有数字 id，
# 这时把结果打到标准输出，方便直接在终端看。
web_reply() {
	case "${ID:-}" in
	'' | *[!0-9]*)
		printf '%s\n' "$*"
		return 0
		;;
	esac
	http_response "$@"
}

# web_reply_json：回传一段 JSON 正文（presets / results / dump 这些给前端
# JSON.parse 用）。
#
# 为什么必须转义：
#   httpdb 下发结果用的模板是 {"result": "%s"}（从固件 httpdb 二进制里
#   取到的字符串常量），脚本正文是被原样塞进那一对双引号中间的字符串。
#   所以正文里的 " 和换行必须事先转成 \" 和 \n，否则拼出来的整体不是合法
#   JSON：前端 jQuery 的 dataType:"json" 会直接解析失败，success 回调根本不进，
#   表现就是预设下拉框只有「从预设添加...」，日志区空白。
#
#   固件自带的 dockroot / floatip / homeassistant / ddnsto 四个插件回 JSON 时
#   全都写成 RESP="{\\\"version\\\":...}"，即引号预先转义，与此一致。
#
# 纯文本（状态栏那种直接塞 innerHTML 的）不能走这个函数，否则页面上会看到
# 一堆 \" 和 \n 字面量 —— 那些继续用 web_reply。
json_escape() {
	printf '%s' "$1" |
		sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' -e 's/\r/\\r/g' |
		awk 'BEGIN { ORS = "" } { if (NR > 1) printf "\\n"; printf "%s", $0 }'
}

web_reply_json() {
	case "${ID:-}" in
	'' | *[!0-9]*)
		printf '%s\n' "$*"
		return 0
		;;
	esac
	http_response "$(json_escape "$*")"
}

# logger：写系统日志。缺失时退化为 echo，不影响主流程
if ! type logger >/dev/null 2>&1; then
	logger() {
		echo "$@"
	}
fi

# dbus：固件提供的可执行文件，不在 PATH 里时补上
if ! type dbus >/dev/null 2>&1 && [ -x "${KSROOT:-/koolshare}/bin/dbus" ]; then
	dbus() {
		"${KSROOT:-/koolshare}/bin/dbus" "$@"
	}
fi

# json_quick_check <file>
#
# 不依赖任何外部解释器的 JSON 结构体检，用于在写配置前拦下明显坏掉的内容。
#
# 为什么需要它：真机（梅林固件）没有 python3，原先 `type python3` 那层校验
# 在目标平台上从不执行。Go 侧的 check-config 是第二道闸门，但如果主程序
# 尚未安装/不可执行，就只剩这一层。
#
# 检查什么（只做「便宜且必错」的判断，不假装是完整解析器）：
#   1. 文件非空
#   2. 首字符 {、尾字符 }
#   3. 引号成对（跳过转义引号）
#   4. 大括号 / 中括号配平（跳过字符串内部）
#
# 不检查什么：键值对语法、数字格式、尾逗号。这些交给 Go 的 json.Unmarshal。
# 分层理由：shell 层负责「一眼就知道坏了」，Go 层负责「真正合法」。
json_quick_check() {
	local _f="$1"
	[ -s "${_f}" ] || return 1

	# 首尾字符判断前必须先去掉首尾空白：
	# 本函数产出的 tasks.json 以 "}\n" 结尾，直接 tail -c 1 拿到的是换行，
	# 会把每一份合法配置都判成坏的。
	local _head _tail
	_head=$(tr -d ' \t\r\n' <"${_f}" 2>/dev/null | head -c 1)
	_tail=$(tr -d ' \t\r\n' <"${_f}" 2>/dev/null | tail -c 1)
	[ "${_head}" = "{" ] || return 1
	[ "${_tail}" = "}" ] || return 1

	# 括号配平：用 awk 逐字符走一遍，维护「是否在字符串内」与「前一个是否转义」
	awk '
	{
		for (i = 1; i <= length($0); i++) {
			c = substr($0, i, 1)
			if (instr) {
				if (esc) { esc = 0 }
				else if (c == "\\") { esc = 1 }
				else if (c == "\"") { instr = 0 }
				continue
			}
			if (c == "\"") { instr = 1; continue }
			if (c == "{") brace++
			else if (c == "}") { brace--; if (brace < 0) bad = 1 }
			else if (c == "[") brack++
			else if (c == "]") { brack--; if (brack < 0) bad = 1 }
		}
	}
	END {
		if (instr || esc || brace != 0 || brack != 0 || bad) exit 1
		exit 0
	}' "${_f}" 2>/dev/null
}

# dbus_export：等价于 `eval $(dbus export <prefix>)`
# 不直接依赖 dbus export 子命令的输出格式，逐键取值更稳。
dbus_export() {
	local _prefix="$1"
	local _keys
	_keys=$(dbus list "${_prefix}" 2>/dev/null | cut -d "=" -f 1)
	for _k in ${_keys}; do
		_v=$(dbus get "${_k}" 2>/dev/null)
		eval "${_k}=\${_v}"
	done
}
