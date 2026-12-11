#!/bin/sh
#
# demoapp 卸载脚本
#
# 软件中心会把它拷贝成 /koolshare/scripts/uninstall_demoapp.sh 后执行。
# 原则：只删自己装进去的东西，不碰软件中心和别人的文件。
# 顺序：先停进程 → 删文件 → 删启动链接 → 清 dbus。

eval $(dbus export demoapp_)
source /koolshare/scripts/base.sh

echo_date "停止示例插件..."
sh /koolshare/scripts/demoapp_config.sh stop >/dev/null 2>&1

echo_date "删除插件文件..."
rm -rf /koolshare/bin/demoapp
rm -rf /koolshare/res/icon-demoapp.png
rm -rf /koolshare/scripts/demoapp_*.sh
rm -rf /koolshare/webs/Module_demoapp.asp
rm -rf /koolshare/scripts/uninstall_demoapp.sh
rm -rf /koolshare/init.d/*demoapp.sh
rm -rf /koolshare/configs/demoapp
rm -rf /tmp/demoapp*

echo_date "清理插件配置..."
values=$(dbus list demoapp | cut -d "=" -f 1)
for value in $values; do
	dbus remove "$value"
done
values=$(dbus list softcenter_module_demoapp | cut -d "=" -f 1)
for value in $values; do
	dbus remove "$value"
done

echo_date "示例插件卸载完成！"
