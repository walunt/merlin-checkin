#!/bin/sh
#
# 从模板派生一个新插件：把 demoapp 全量改名成你的模块名。
#
# 用法:
#   sh tools/newmodule.sh myapp "我的插件" "插件描述"
#
# 做的事:
#   1. 复制 demoapp/ → <module>/
#   2. 所有文件内容里的 demoapp 替换成 <module>
#   3. demoapp_enable → <module>_enable 等 dbus 键随之改名（因为前缀一致）
#   4. 重命名 webs/Module_demoapp.asp、res/icon-demoapp.png
#   5. 生成新图标
#   6. 更新 config.json.js
#
# 模块名规范（软件中心要求）：
#   * 全小写英文，不能有空格、连字符、下划线
#     离线安装器用 `sed 's/\.tar\.gz//g' | awk -F"_" '{print $1}' | awk -F"-" '{print $1}'`
#     推断模块名，名字里有 _ 或 - 会被截断，导致装不上
#   * 建议 3-16 个字符，例如 myapp、netcheck、wolplus

set -e

MODULE="$1"
TITLE="${2:-$1}"
DESC="${3:-$1 插件}"

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC="$ROOT/demoapp"

if [ -z "$MODULE" ]; then
	echo "用法: sh tools/newmodule.sh <模块名> [标题] [描述]"
	exit 1
fi

case "$MODULE" in
*[!a-z0-9]*)
	echo "错误：模块名只能包含小写字母和数字（当前：$MODULE）"
	echo "      软件中心会用 _ 和 - 截断文件名来推断模块名，所以这两个字符不能出现。"
	exit 1
	;;
esac

if [ -e "$ROOT/$MODULE" ]; then
	echo "错误：目录 $MODULE 已存在"
	exit 1
fi

echo "==> 从模板派生 $MODULE"
cp -R "$SRC" "$ROOT/$MODULE"

# 文件名替换
mv "$ROOT/$MODULE/webs/Module_demoapp.asp" "$ROOT/$MODULE/webs/Module_$MODULE.asp"
mv "$ROOT/$MODULE/res/icon-demoapp.png" "$ROOT/$MODULE/res/icon-$MODULE.png"
mv "$ROOT/$MODULE/bin/demoapp" "$ROOT/$MODULE/bin/$MODULE"
mv "$ROOT/$MODULE/scripts/demoapp_config.sh" "$ROOT/$MODULE/scripts/${MODULE}_config.sh"
mv "$ROOT/$MODULE/scripts/demoapp_status.sh" "$ROOT/$MODULE/scripts/${MODULE}_status.sh"
mv "$ROOT/$MODULE/scripts/demoapp_platform.sh" "$ROOT/$MODULE/scripts/${MODULE}_platform.sh"

# 内容替换：文件名里带 demoapp 的已改，剩下的是文本引用
# 用 python 做替换：macOS 的 sed 处理 UTF-8 会报 illegal byte sequence
python3 - "$ROOT/$MODULE" "$MODULE" "$TITLE" <<'PYEOF'
import os, sys
root, module, title = sys.argv[1], sys.argv[2], sys.argv[3]
upper = module.upper()
for dirpath, _, filenames in os.walk(root):
    for name in filenames:
        path = os.path.join(dirpath, name)
        try:
            with open(path, "r", encoding="utf-8") as f:
                text = f.read()
        except (UnicodeDecodeError, IsADirectoryError):
            continue  # 二进制（图标等）跳过
        text = text.replace("demoapp", module).replace("DEMOAPP", upper)
        text = text.replace("示例插件", title)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
PYEOF

# 权限
chmod 755 "$ROOT/$MODULE/install.sh" "$ROOT/$MODULE/uninstall.sh" \
	"$ROOT/$MODULE/bin/$MODULE" "$ROOT/$MODULE"/scripts/*.sh
chmod 644 "$ROOT/$MODULE/.valid" "$ROOT/$MODULE/webs/"*.asp "$ROOT/$MODULE/res/"*.png

# 新图标
python3 "$ROOT/tools/gen_icon.py" "$MODULE" 128 >/dev/null

# config.json.js
cat >"$ROOT/config.json.js" <<EOF
{
    "module": "$MODULE",
    "version": "0.1.0",
    "md5": "",
    "home_url": "Module_$MODULE.asp",
    "title": "$TITLE",
    "description": "$DESC",
    "tags": "工具",
    "author": "your-name",
    "link": "",
    "changelog": ""
}
EOF

echo "==> 完成。接下来："
echo "    1. 改 $MODULE/bin/$MODULE 或换成编译好的二进制"
echo "    2. 改 $MODULE/scripts/${MODULE}_config.sh 里的业务逻辑"
echo "    3. 改 $MODULE/webs/Module_$MODULE.asp 的配置项"
echo "    4. 换掉 $MODULE/res/icon-$MODULE.png"
echo "    5. 换主程序：sh tools/build_bin.sh <你的Go源码目录>"
echo "    6. 改 $MODULE/.valid 决定支持哪些平台（hnd / arm384 / qca）"
echo "    7. python3 build.py && sh tools/simulate.sh $MODULE"
echo "       再跑一次 SIM_PLATFORM=arm384 sh tools/simulate.sh $MODULE 验证另一平台"
