#!/bin/sh
#
# checkin 卸载脚本
#
# 软件中心会把它拷贝成 /koolshare/scripts/uninstall_checkin.sh 后执行。
# 原则：只删自己装进去的东西，不碰软件中心和别人的文件。
# 顺序：先停进程 → 删文件 → 删启动链接 → 清 dbus → 删配置目录。

. "$(dirname $0)/checkin_lib.sh"
dbus_export checkin_
alias echo_date='echo 【$(TZ=UTC-8 date -R +%Y年%m月%d日\ %X)】:'

echo_date "停止签到助手..."
sh ${KSROOT:-/koolshare}/scripts/checkin_config.sh stop >/dev/null 2>&1
# 兜底：脚本缺失时直接杀进程
pidof checkin >/dev/null 2>&1 && killall checkin >/dev/null 2>&1

echo_date "删除插件文件..."
rm -rf ${KSROOT:-/koolshare}/bin/checkin
rm -rf ${KSROOT:-/koolshare}/res/icon-checkin.png
rm -rf ${KSROOT:-/koolshare}/scripts/checkin_*.sh
rm -rf ${KSROOT:-/koolshare}/webs/Module_checkin.asp
rm -rf ${KSROOT:-/koolshare}/scripts/uninstall_checkin.sh
rm -rf ${KSROOT:-/koolshare}/init.d/*checkin.sh
rm -rf ${KSROOT:-/koolshare}/configs/checkin
rm -rf /tmp/checkin*
rm -f /tmp/upload/checkin_log.txt
rm -f /var/lock/checkin.lock

echo_date "清理插件配置..."
values=$(dbus list checkin | cut -d "=" -f 1)
for value in $values; do
	dbus remove "$value"
done
values=$(dbus list softcenter_module_checkin | cut -d "=" -f 1)
for value in $values; do
	dbus remove "$value"
done

echo_date "签到助手卸载完成！"
