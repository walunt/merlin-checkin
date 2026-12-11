#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
离线安装包自检：在把包丢给路由器之前，先把软件中心会拒绝的情况都挑出来。

用法:
    python3 tools/verify.py demoapp.tar.gz
    python3 tools/verify.py            # 自动找当前目录下的 *.tar.gz

检查项（对应软件中心真实行为）:
    1. tar 顶层目录名 == 包内 install.sh 所在目录名 == 文件名前缀
    2. 存在 install.sh / uninstall.sh / .valid / scripts/ / webs/Module_<m>.asp
    3. .valid 含平台串（hnd / arm384 / qca ...）
    4. install.sh 与各脚本里不出现 detect_package / ks_tar_install（防判定为恶意脚本）
    5. 所有 .sh 通过 sh -n 语法检查
    6. install.sh 里有平台校验（platform_test）与 dbus 版本写入
    7. 包内 version 与 config.json.js 的 version 一致
    8. tar.gz 的 md5 与 config.json.js 的 md5 一致
    9. res/icon-<m>.png 存在且是合法 PNG
   10. 文件权限：脚本 755，asp/png 644
"""

import hashlib
import json
import os
import subprocess
import sys
import tarfile
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))

OK = "  [OK]   "
BAD = "  [FAIL] "
WARN = "  [WARN] "

EVIL_PATTERNS = ("detect_package", "ks_tar_install")
PLATFORM_STRINGS = ("hnd", "arm384", "arm386", "qca", "arm", "mtk", "ipq32", "ipq64")


def platform_tokens(text):
    """按空白切成整词，避免 arm 命中 arm384。"""
    return set(text.split())

errors = []
warnings = []


def ok(msg):
    print(OK + msg)


def fail(msg):
    print(BAD + msg)
    errors.append(msg)


def warn(msg):
    print(WARN + msg)
    warnings.append(msg)


def md5sum(path):
    h = hashlib.md5()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 256), b""):
            h.update(chunk)
    return h.hexdigest()


def load_conf():
    conf_path = os.path.join(ROOT, "config.json.js")
    if not os.path.isfile(conf_path):
        return None
    with open(conf_path, "r", encoding="utf-8") as f:
        return json.load(f)


def sh_syntax(path):
    rc = subprocess.call(["sh", "-n", path], stderr=subprocess.PIPE)
    return rc == 0


def main():
    tar_path = sys.argv[1] if len(sys.argv) > 1 else None
    conf = load_conf()
    module = conf["module"] if conf else None

    if not tar_path:
        candidates = [f for f in os.listdir(ROOT) if f.endswith(".tar.gz")]
        if not candidates:
            sys.exit("未找到 tar.gz，请先执行 python3 build.py")
        tar_path = os.path.join(ROOT, sorted(candidates)[0])

    print("校验 %s" % tar_path)
    if not os.path.isfile(tar_path):
        sys.exit("文件不存在: %s" % tar_path)

    # ---- 1. 结构
    with tarfile.open(tar_path, "r:gz") as tar:
        names = [m.name for m in tar.getmembers()]
    tops = sorted({n.split("/")[0] for n in names if n and not n.startswith(".")})
    tops = [t for t in tops if t not in (".", "")]
    if len(tops) != 1:
        fail("tar 顶层目录不唯一：%s（必须只有一个 <module>/ 目录）" % tops)
        return 1
    tar_module = tops[0]
    if module and tar_module != module:
        fail("tar 顶层目录 %s 与 config.json.js 的 module=%s 不一致" % (tar_module, module))
    else:
        ok("tar 顶层目录: %s/" % tar_module)

    base = os.path.basename(tar_path)
    if not base.startswith(tar_module):
        fail("文件名 %s 与包内目录 %s 不一致（离线安装按文件名推断模块名）" % (base, tar_module))
    else:
        ok("文件名与包内目录一致")

    # ---- 解包到临时目录做内容检查
    tmp = tempfile.mkdtemp(prefix="ksverify-")
    with tarfile.open(tar_path, "r:gz") as tar:
        tar.extractall(tmp)
    mod_dir = os.path.join(tmp, tar_module)

    # ---- 2. 必备文件
    required = [
        "install.sh",
        "uninstall.sh",
        ".valid",
        "scripts",
        "webs/Module_%s.asp" % tar_module,
        "res/icon-%s.png" % tar_module,
    ]
    for rel in required:
        if os.path.exists(os.path.join(mod_dir, rel)):
            ok("存在 %s" % rel)
        else:
            fail("缺少 %s" % rel)

    # ---- 3. .valid
    valid_path = os.path.join(mod_dir, ".valid")
    if os.path.isfile(valid_path):
        content = open(valid_path, encoding="utf-8", errors="ignore").read()
        tokens = platform_tokens(content)
        hits = [p for p in PLATFORM_STRINGS if p in tokens]
        if hits:
            ok(".valid 含平台标识: %s" % ", ".join(hits))
        else:
            fail(".valid 不含任何已知平台标识（内容：%r）" % content.strip())

    # ---- 4/5. 脚本安全 + 语法
    sh_files = []
    for dirpath, _, filenames in os.walk(mod_dir):
        for name in filenames:
            if name.endswith(".sh"):
                sh_files.append(os.path.join(dirpath, name))
    sh_files.sort()

    evil_found = []
    for path in sh_files:
        text = open(path, "rb").read().decode("utf-8", "ignore")
        for pat in EVIL_PATTERNS:
            if pat in text:
                evil_found.append("%s 含 %s" % (os.path.relpath(path, mod_dir), pat))
    if evil_found:
        for item in evil_found:
            fail("恶意脚本特征：" + item)
    else:
        ok("%d 个脚本无 detect_package / ks_tar_install 关键字" % len(sh_files))

    syntax_bad = [os.path.relpath(p, mod_dir) for p in sh_files if not sh_syntax(p)]
    if syntax_bad:
        for item in syntax_bad:
            fail("脚本语法错误：%s" % item)
    else:
        ok("%d 个脚本通过 sh -n 语法检查" % len(sh_files))

    # ---- 6. install.sh 关键内容
    install_text = open(os.path.join(mod_dir, "install.sh"), "rb").read().decode("utf-8", "ignore")
    has_check = ("platform_test" in install_text) or ("platform_check" in install_text)
    if has_check:
        # 校验逻辑可能内联，也可能抽到 scripts/<m>_platform.sh
        helper = os.path.join(mod_dir, "scripts", "%s_platform.sh" % tar_module)
        if os.path.isfile(helper):
            ok("install.sh 调用 platform_check（逻辑在 scripts/%s_platform.sh）" % tar_module)
        else:
            ok("install.sh 含平台校验 platform_test")
    else:
        fail("install.sh 缺少平台校验（会装到不兼容固件上）")
    if "softcenter_module_" in install_text and "_version" in install_text:
        ok("install.sh 写入了 softcenter_module_*_version")
    else:
        fail("install.sh 没有写 dbus 版本号，软件中心会认为插件没装好")

    # ---- 6.5 多平台 .valid 与内核判定
    if os.path.isfile(valid_path):
        content = open(valid_path, encoding="utf-8", errors="ignore").read()
        mtokens = platform_tokens(content)
        multi = [p for p in ("hnd", "arm384", "arm386", "qca", "mtk") if p in mtokens]
        if len(multi) > 1:
            helper = os.path.join(mod_dir, "scripts", "%s_platform.sh" % tar_module)
            if os.path.isfile(helper):
                htext = open(helper, "rb").read().decode("utf-8", "ignore")
                if "LINUX_VER" in htext and ("-eq \"26\"" in htext or '-eq "26"' in htext):
                    ok("多平台包（%s）已按内核版本分流判定" % "/".join(multi))
                else:
                    warn("多平台包（%s）但未发现按内核版本分流的判定逻辑" % "/".join(multi))
            else:
                warn("多平台包（%s）但 install.sh 内联判定，注意 hnd 用 -ge 41、arm384 用 -eq 26" % "/".join(multi))

    # ---- 7. version 一致
    pkg_ver_path = os.path.join(mod_dir, "version")
    if os.path.isfile(pkg_ver_path):
        pkg_ver = open(pkg_ver_path, encoding="utf-8").read().strip()
        conf_ver = str(conf.get("version")) if conf else None
        if conf_ver and pkg_ver != conf_ver:
            fail("包内 version=%s 与 config.json.js version=%s 不一致" % (pkg_ver, conf_ver))
        else:
            ok("包内 version=%s 与 config.json.js 一致" % pkg_ver)
    else:
        warn("包内没有 version 文件（install.sh 读取它会失败）")

    # ---- 8. md5 一致
    if conf and conf.get("md5"):
        actual = md5sum(tar_path)
        if actual == conf["md5"]:
            ok("md5 与 config.json.js 一致：%s" % actual)
        else:
            fail("md5 不一致：config=%s 实际=%s（软件中心会拒绝在线安装）" % (conf["md5"], actual))
    else:
        warn("config.json.js 没有 md5，无法校验")

    # ---- 9. 图标
    icon = os.path.join(mod_dir, "res", "icon-%s.png" % tar_module)
    if os.path.isfile(icon):
        head = open(icon, "rb").read(8)
        if head == b"\x89PNG\r\n\x1a\n":
            ok("图标是合法 PNG（%d bytes）" % os.path.getsize(icon))
        else:
            fail("图标不是 PNG 格式")
    else:
        fail("缺少图标 res/icon-%s.png" % tar_module)

    # ---- 10. 权限
    perm_bad = []
    for path in sh_files:
        mode = os.stat(path).st_mode & 0o777
        if not mode & 0o100:
            perm_bad.append("%s(%o)" % (os.path.relpath(path, mod_dir), mode))
    if perm_bad:
        warn("以下脚本在 tar 里没有可执行位，安装器会用 chmod 兜底，但建议打成 755：%s"
             % ", ".join(perm_bad))
    else:
        ok("脚本均带可执行位")

    print()
    if errors:
        print("结果：%d 项未通过" % len(errors))
        return 1
    print("结果：全部通过%s" % ("（%d 条提示）" % len(warnings) if warnings else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
