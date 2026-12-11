#!/bin/sh
#
# checkin 安装脚本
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
. ${DIR}/scripts/checkin_platform.sh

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
# 1.15 起插件只用一套配色（页面不再读 nvram sc_skin，也不再按皮肤换色）。
# 早先这里会探测机型并把 sc_skin 写进 nvram，那是给四套皮肤适配用的，
# 已随皮肤功能一并删除——固件自己负责 sc_skin，插件不再动它。

install_now() {
	local TITLE="签到助手"
	local DESCR="网站与 App 定时自动签到，支持自定义站点"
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

	# 6. 配置目录：任务配置含 Cookie，权限收紧到 700/600
	echo_date "初始化配置目录..."
	mkdir -p /koolshare/configs/${module}
	chmod 700 /koolshare/configs/${module} >/dev/null 2>&1
	if [ ! -f "/koolshare/configs/${module}/tasks.json" ]; then
		# 首次安装：空任务列表，用户在网页上「从预设添加」即可
		printf '{\n  "schema_version": 1,\n  "tasks": []\n}\n' >/koolshare/configs/${module}/tasks.json
		chmod 600 /koolshare/configs/${module}/tasks.json >/dev/null 2>&1
	fi

	# 7. dbus：版本号是软件中心判断「已安装 / 有更新」的唯一依据
	echo_date "设置插件默认参数..."
	dbus set ${module}_version="${PLVER}"
	dbus set softcenter_module_${module}_version="${PLVER}"
	dbus set softcenter_module_${module}_install="1"
	dbus set softcenter_module_${module}_name="${module}"
	dbus set softcenter_module_${module}_title="${TITLE}"
	dbus set softcenter_module_${module}_description="${DESCR}"

	# 首次安装写默认值，升级时保留用户设置
	[ -z "$(dbus get ${module}_enable)" ] && dbus set ${module}_enable="0"
	[ -z "$(dbus get ${module}_time)" ] && dbus set ${module}_time="08:00"
	[ -z "$(dbus get ${module}_run_on_boot)" ] && dbus set ${module}_run_on_boot="0"
	[ -z "$(dbus get ${module}_timeout)" ] && dbus set ${module}_timeout="20"

	# 9. 原来启用的，装完恢复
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
