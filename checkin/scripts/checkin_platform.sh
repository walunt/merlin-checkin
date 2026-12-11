#!/bin/sh
#
# checkin 平台自检脚本
#
# 用法：sh checkin_platform.sh
#
# 输出机型、固件类型、内核、架构、平台标识，用于确认 .valid 该写什么。
# 同时被 install.sh 的 platform_check 调用做二次校验。
#
# 平台差异（照抄某一家会踩坑）：
#   armsoft(arm384/386) 用内核 -eq 26 判定
#   rogsoft(hnd/axhnd)  用内核 -ge 41 判定
# 这里按内核版本自动分流，同一份代码同时支持两边。

MODEL=
FW_TYPE_CODE=
FW_TYPE_NAME=

get_model() {
	local ODMPID=$(nvram get odmpid)
	local PRODUCTID=$(nvram get productid)
	if [ -n "${ODMPID}" ]; then
		MODEL="${ODMPID}"
	else
		MODEL="${PRODUCTID}"
	fi
}

get_fw_type() {
	local KS_TAG=$(nvram get extendno | grep -Eo "kool.+")
	if [ -d "/koolshare" ]; then
		if [ -n "${KS_TAG}" ]; then
			FW_TYPE_CODE="2"
			FW_TYPE_NAME="${KS_TAG}官改固件"
		else
			FW_TYPE_CODE="4"
			FW_TYPE_NAME="koolshare梅林改版固件"
		fi
	else
		if [ "$(uname -o | grep Merlin)" ]; then
			FW_TYPE_CODE="3"
			FW_TYPE_NAME="梅林原版固件"
		else
			FW_TYPE_CODE="1"
			FW_TYPE_NAME="华硕官方固件"
		fi
	fi
}

# 返回 0 表示平台支持，1 表示不支持
platform_check() {
	local LINUX_VER=$(uname -r | awk -F"." '{print $1$2}')
	if [ ! -d "/koolshare" ]; then
		return 1
	fi
	# hnd/axhnd：内核 >= 4.1
	if [ "${LINUX_VER}" -ge "41" ] 2>/dev/null; then
		return 0
	fi
	# arm384/386：内核 2.6.36
	if [ "${LINUX_VER}" -eq "26" ] 2>/dev/null; then
		return 0
	fi
	return 1
}

show_info() {
	local LINUX_VER=$(uname -r | awk -F"." '{print $1$2}')
	local ARCH=$(uname -m)
	local PLATFORM="unknown"
	if [ "${LINUX_VER}" -ge "41" ] 2>/dev/null; then
		PLATFORM="hnd"
	elif [ "${LINUX_VER}" -eq "26" ] 2>/dev/null; then
		PLATFORM="arm384"
	fi

	echo "机型       : ${MODEL}"
	echo "固件类型   : ${FW_TYPE_NAME} (code ${FW_TYPE_CODE})"
	echo "内核版本   : $(uname -r) -> ${LINUX_VER}"
	echo "架构       : ${ARCH}"
	echo "平台标识   : ${PLATFORM}"
	if [ -d "/koolshare" ]; then
		echo "koolshare  : yes"
	else
		echo "koolshare  : no"
	fi
	if [ -f "/koolshare/webs/Module_softcenter.asp" ] || [ -d "/koolshare/res" ]; then
		echo "软件中心   : yes"
	else
		echo "软件中心   : no"
	fi
}

get_model
get_fw_type

case "$1" in
check)
	platform_check
	exit $?
	;;
*)
	show_info
	;;
esac
