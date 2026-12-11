#!/bin/sh
#
# demoapp 安装脚本
#
# 执行环境：
#   * 工作目录 /tmp，插件包已解压到 /tmp/<module>/
#   * 由 start-stop-daemon 启动，返回非 0 会被判定安装失败
#   * 所有 echo 输出进入 /tmp/upload/soft_install_log.txt，前端轮询显示
#
# 必须做的事：
#   1. 平台校验（软件中心也会校验 .valid，这里是第二道防线）
#   2. 覆盖旧文件前先停掉旧进程
#   3. 拷贝文件 + 修正权限
#   4. 写 dbus：softcenter_module_<module>_{version,install,name,title,description}
#   5. 原来启用过的，装完自动恢复运行
#   6. 皮肤适配：ROG / TUF / ASUSWRT

source /koolshare/scripts/base.sh
alias echo_date='echo 【$(TZ=UTC-8 date -R +%Y年%m月%d日\ %X)】:'

MODEL=
FW_TYPE_CODE=
FW_TYPE_NAME=
PLATFORM=
LINUX_VER=
DIR=$(cd $(dirname $0); pwd)
module=${DIR##*/}

# 平台检测逻辑独立成文件，方便复用和单独调试
. ${DIR}/scripts/demoapp_platform.sh

exit_install() {
	local state=$1
	case $state in
	1)
		echo_date "退出安装！"
		rm -rf /tmp/${module}* >/dev/null 2>&1
		exit 1
		;;
	0 | *)
		rm -rf /tmp/${module}* >/dev/null 2>&1
		exit 0
		;;
	esac
}

# ---------------------------------------------------------------- 皮肤
# 新版固件用 nvram sc_skin 记录机型皮肤，值可能是：
#   ASUSWRT（普通）/ ROG（红）/ TUF（橙）/ TS（天选，青色）
# 我们的 asp 里用 #app[skin=xxx] 选择器写好了四套颜色，
# 页面自己会读 nvram，所以安装脚本这里只需要把 sc_skin 写对。
get_ui_type() {
	UI_TYPE=ASUSWRT
	local SC_SKIN=$(nvram get sc_skin)
	local TS_FLAG=$(grep -o "2ED9C3" /www/css/difference.css 2>/dev/null | head -n1)
	local ROG_FLAG=$(cat /www/form_style.css 2>/dev/null | grep -A1 ".tab_NW:hover{" | grep "background" | sed 's/,//g' | grep -o "2071044")
	local TUF_FLAG=$(cat /www/form_style.css 2>/dev/null | grep -A1 ".tab_NW:hover{" | grep "background" | sed 's/,//g' | grep -o "D0982C")
	local WRT_FLAG=$(cat /www/form_style.css 2>/dev/null | grep -A1 ".tab_NW:hover{" | grep "background" | sed 's/,//g' | grep -o "4F5B5F")

	if [ -n "${TS_FLAG}" ]; then
		UI_TYPE="TS"
	elif [ -n "${TUF_FLAG}" ]; then
		UI_TYPE="TUF"
	elif [ -n "${ROG_FLAG}" ]; then
		UI_TYPE="ROG"
	elif [ -n "${WRT_FLAG}" ]; then
		UI_TYPE="ASUSWRT"
	elif [ -n "${SC_SKIN}" ]; then
		UI_TYPE="${SC_SKIN}"
	fi

	if [ -z "${SC_SKIN}" -o "${SC_SKIN}" != "${UI_TYPE}" ]; then
		nvram set sc_skin="${UI_TYPE}"
		nvram commit
	fi
}

install_ui() {
	get_ui_type
	echo_date "当前皮肤：${UI_TYPE}"
	# 我们的 asp 用 #app[skin=...] 自适应四套皮肤，
	# 不需要像老插件那样 sed 改色，也不需要删 css 块。
	# 如果你的页面是抄的老插件（带 /* W3C rogcss */ 标记），
	# 那才需要下面这几行，按需打开：
	#
	# case "${UI_TYPE}" in
	# ROG|TUF|TS) sed -i '/asuscss/d' /koolshare/webs/Module_${module}.asp ;;
	# ASUSWRT)    sed -i '/rogcss/d'  /koolshare/webs/Module_${module}.asp ;;
	# esac
}

# ---------------------------------------------------------------- 主流程
install_now() {
	local TITLE="示例插件"
	local DESCR="koolshare 软件中心插件开发模板"
	local PLVER=$(cat ${DIR}/version 2>/dev/null)
	[ -z "${PLVER}" ] && PLVER="0.0.0"

	# 1. 已启用则先停
	local ENABLE=$(dbus get ${module}_enable)
	if [ "${ENABLE}" == "1" -a -f "/koolshare/scripts/${module}_config.sh" ]; then
		echo_date "先关闭${TITLE}，以保证更新成功！"
		sh /koolshare/scripts/${module}_config.sh stop >/dev/null 2>&1
	fi

	# 2. 清理旧的启动链接
	find /koolshare/init.d -name "*${module}*" 2>/dev/null | xargs rm -rf >/dev/null 2>&1

	# 3. 安装文件
	echo_date "安装插件相关文件..."
	cd /tmp
	mkdir -p /koolshare/bin /koolshare/res /koolshare/scripts /koolshare/webs
	[ -d "${DIR}/bin" ] && cp -rf ${DIR}/bin/* /koolshare/bin/
	[ -d "${DIR}/res" ] && cp -rf ${DIR}/res/* /koolshare/res/
	[ -d "${DIR}/scripts" ] && cp -rf ${DIR}/scripts/* /koolshare/scripts/
	[ -d "${DIR}/webs" ] && cp -rf ${DIR}/webs/* /koolshare/webs/
	cp -rf ${DIR}/uninstall.sh /koolshare/scripts/uninstall_${module}.sh

	# 4. 权限
	chmod 755 /koolshare/bin/* >/dev/null 2>&1
	chmod 755 /koolshare/scripts/${module}_*.sh >/dev/null 2>&1
	chmod 755 /koolshare/scripts/uninstall_${module}.sh >/dev/null 2>&1
	chmod 644 /koolshare/webs/Module_${module}.asp >/dev/null 2>&1
	chmod 644 /koolshare/res/icon-${module}.png >/dev/null 2>&1

	# 5. 开机启动：M 前缀 = WAN 就绪后执行
	if [ -f "/koolshare/scripts/${module}_config.sh" ]; then
		ln -sf /koolshare/scripts/${module}_config.sh /koolshare/init.d/M72${module}.sh
	fi

	# 6. dbus：版本号是软件中心判断「已安装 / 有更新」的唯一依据
	echo_date "设置插件默认参数..."
	dbus set ${module}_version="${PLVER}"
	dbus set softcenter_module_${module}_version="${PLVER}"
	dbus set softcenter_module_${module}_install="1"
	dbus set softcenter_module_${module}_name="${module}"
	dbus set softcenter_module_${module}_title="${TITLE}"
	dbus set softcenter_module_${module}_description="${DESCR}"

	# 首次安装写默认配置，升级时保留用户设置
	[ -z "$(dbus get ${module}_interval)" ] && dbus set ${module}_interval="10"

	# 7. 皮肤
	install_ui

	# 8. 原来启用的，装完恢复
	if [ "${ENABLE}" == "1" ]; then
		echo_date "重新启用${TITLE}！"
		sh /koolshare/scripts/${module}_config.sh restart
	fi

	echo_date "${TITLE}插件安装完毕！"
	exit_install
}

install() {
	if ! platform_check; then
		exit_install 1
	fi
	install_now
}

install
