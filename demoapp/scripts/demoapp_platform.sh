#!/bin/sh
#
# 平台检测与校验
#
# 为什么需要这个文件：
#   koolshare 有三套软件中心，内核版本和 .valid 字符串都不一样：
#
#   软件中心      项目                .valid 关键字   内核        代表机型
#   ------------  ------------------  --------------  ----------  --------------------------
#   arm380        koolshare.github.io arm             2.6.36.4    RT-AC68U (380)
#   arm384/386    armsoft             arm384/arm386   2.6.36.4    RT-AC88U / RT-AC5300 (384)
#   hnd/axhnd     rogsoft             hnd             4.1.x       RT-AC86U / RT-AX88U / GT-AX11000
#   axhnd.675x    rogsoft             hnd             4.1.x armv7 TUF-AX3000 / RT-AX56U
#   qca           qcasoft             qca             4.4.60      RT-AX89X
#
#   内核判定写法取自官方插件：
#     arm384 系用 `-eq "26"`，hnd 系用 `-ge "41"`，不能混用。
#     直接照抄某一个平台会在另一个平台上误判。
#
# 用法（install.sh 里）：
#   . ${DIR}/scripts/demoapp_platform.sh
#   platform_detect     # 填充 MODEL / FW_TYPE_CODE / FW_TYPE_NAME / PLATFORM / LINUX_VER
#   platform_check      # 通过返回 0，不通过返回 1
#
# 装好后本文件在 /koolshare/scripts/demoapp_platform.sh，
# 运行时脚本可以 source 它拿平台信息。单独执行可查看当前机器信息：
#   sh /koolshare/scripts/demoapp_platform.sh

# ---------------------------------------------------------------- 机型
get_model() {
	local ODMPID=$(nvram get odmpid 2>/dev/null)
	local PRODUCTID=$(nvram get productid 2>/dev/null)
	if [ -n "${ODMPID}" ]; then
		MODEL="${ODMPID}"
	else
		MODEL="${PRODUCTID}"
	fi
	[ -z "${MODEL}" ] && MODEL="unknown"
}

# ---------------------------------------------------------------- 固件类型
get_fw_type() {
	local KS_TAG=$(nvram get extendno 2>/dev/null | grep -Eo "kool.+")
	if [ -d "/koolshare" ]; then
		if [ -n "${KS_TAG}" ]; then
			FW_TYPE_CODE="2"
			FW_TYPE_NAME="${KS_TAG}官改固件"
		else
			FW_TYPE_CODE="4"
			FW_TYPE_NAME="koolshare梅林改版固件"
		fi
	else
		if [ -n "$(uname -o 2>/dev/null | grep Merlin)" ]; then
			FW_TYPE_CODE="3"
			FW_TYPE_NAME="梅林原版固件"
		else
			FW_TYPE_CODE="1"
			FW_TYPE_NAME="华硕官方固件"
		fi
	fi
}

# ---------------------------------------------------------------- 内核 + 平台
get_kernel() {
	# 4.1.27 -> 41，2.6.36.4 -> 26，4.4.60 -> 44
	LINUX_VER=$(uname -r 2>/dev/null | awk -F"." '{print $1$2}')
	[ -z "${LINUX_VER}" ] && LINUX_VER="0"
}

get_platform() {
	local ARCH=$(uname -m 2>/dev/null)

	if [ "${LINUX_VER}" -ge "41" ]; then
		# 4.1.x：hnd / axhnd / axhnd.675x
		PLATFORM="hnd"
	elif [ "${LINUX_VER}" -eq "26" ]; then
		# 2.6.36.4：arm380 或 arm384，靠软件中心版本区分
		# arm384 用 1.5 代 api，有 ks_app_install.sh；arm380 是 1.0 代，没有
		if [ -f "/koolshare/scripts/ks_app_install.sh" ]; then
			PLATFORM="arm384"
		else
			PLATFORM="arm"
		fi
	elif [ "${LINUX_VER}" -eq "44" ]; then
		# 4.4.60：QCA
		PLATFORM="qca"
	else
		PLATFORM="${ARCH}"
	fi
}

platform_detect() {
	get_model
	get_fw_type
	get_kernel
	get_platform
}

# ---------------------------------------------------------------- 校验
# 读包内 .valid 判断当前平台是否允许安装。
# 这样同一个 install.sh 可以同时支持 hnd / arm384 / qca，
# 不用为每个平台维护一份。
platform_check() {
	platform_detect

	local VALID_FILE="${DIR}/.valid"
	local ALLOWED=""

	[ -f "${VALID_FILE}" ] && ALLOWED=$(tr '\n' ' ' <"${VALID_FILE}" 2>/dev/null)

	# 1. 必须是 koolshare 环境
	if [ ! -d "/koolshare" ]; then
		echo_date "本插件只能在 koolshare 软件中心环境安装！"
		echo_date "当前固件没有 /koolshare 目录（可能是梅林原版，没有软件中心）。"
		return 1
	fi

	# 2. 软件中心核心脚本必须在（1.5 代 api 特征）
	if [ ! -f "/koolshare/scripts/base.sh" ]; then
		echo_date "未找到 /koolshare/scripts/base.sh，软件中心可能未正确安装！"
		return 1
	fi

	# 3. 平台匹配
	case " ${ALLOWED} " in
	*" ${PLATFORM} "*)
		echo_date "机型：${MODEL} ${FW_TYPE_NAME}，平台 ${PLATFORM}，内核 ${LINUX_VER}，符合安装要求！"
		return 0
		;;
	*)
		echo_date "本插件不支持当前平台！"
		echo_date "当前平台：${PLATFORM}（内核 $(uname -r 2>/dev/null)，架构 $(uname -m 2>/dev/null)）"
		echo_date "插件支持：${ALLOWED:-（包内 .valid 为空）}"
		echo_date "支持机型列表：https://github.com/koolshare/rogsoft#rogsoft"
		return 1
		;;
	esac
}

# ---------------------------------------------------------------- 自检
# 只有被当作脚本直接执行时才打印；被 source 时不做任何事。
case "${0##*/}" in
*_platform.sh)
	platform_detect
	echo "机型       : ${MODEL}"
	echo "固件类型   : ${FW_TYPE_NAME} (code ${FW_TYPE_CODE})"
	echo "内核版本   : $(uname -r 2>/dev/null) -> ${LINUX_VER}"
	echo "架构       : $(uname -m 2>/dev/null)"
	echo "平台标识   : ${PLATFORM}"
	echo "koolshare  : $([ -d /koolshare ] && echo yes || echo no)"
	echo "软件中心   : $([ -f /koolshare/scripts/base.sh ] && echo yes || echo no)"
	;;
esac
