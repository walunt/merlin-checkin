#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
koolshare 软件中心插件构建脚本（Python 3）

用法:
    python3 build.py                 # 构建 config.json.js 中 module 指定的插件
    python3 build.py --module foo    # 显式指定插件目录名
    python3 build.py --no-verify     # 跳过构建后的自检
    python3 build.py --reproducible  # 固定 mtime/uid/gid，产出一致性 tar

产物:
    <module>/version     插件包内版本文件（安装脚本读取它写进 dbus）
    <module>.tar.gz      离线安装包（tar 内顶层目录必须是 <module>/）
    version              "版本号\nmd5" 两行文本
    config.json.js       回写 version / md5 / build_date
"""

import argparse
import gzip
import hashlib
import json
import os
import sys
import tarfile
from datetime import datetime

ROOT = os.path.dirname(os.path.realpath(__file__))


# ---------------------------------------------------------------- 工具函数
def md5sum(path):
    h = hashlib.md5()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 256), b""):
            h.update(chunk)
    return h.hexdigest()


def load_config(path):
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def dump_config(path, conf):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(conf, f, sort_keys=True, indent=4, ensure_ascii=False)
        f.write("\n")


def iter_entries(base):
    """按路径排序返回 base 及其所有子项，保证 tar 顺序稳定。"""
    entries = [base]
    collected = []
    for dirpath, dirnames, filenames in os.walk(base):
        for name in dirnames + filenames:
            collected.append(os.path.join(dirpath, name))
    collected.sort(key=lambda p: os.path.relpath(p, base).replace(os.sep, "/"))
    return entries + collected


def normalize_mode(info, arcname):
    """
    统一 tar 内的权限位，避免 umask / 本地编辑器把权限带进包里：
      目录           755
      *.sh、bin/ 下  755
      其它           644
    路由器上的 install.sh 也会 chmod 兜底，但包本身应该是正确的。
    """
    if info.isdir():
        info.mode = 0o755
        return
    base = os.path.basename(arcname)
    parent = arcname.rsplit("/", 2)[-2] if arcname.count("/") >= 1 else ""
    if base.endswith(".sh") or parent == "bin":
        info.mode = 0o755
    else:
        info.mode = 0o644


def make_tar(module_dir, module, out_path, reproducible=False, mtime=0):
    """
    打 tar.gz，顶层目录为 <module>/。
    reproducible=True 时固定 mtime/uid/gid/uname/gname，两次构建 md5 相同。
    """
    if os.path.exists(out_path):
        os.remove(out_path)

    with open(out_path, "wb") as raw:
        with gzip.GzipFile(
            filename="",
            mode="wb",
            fileobj=raw,
            compresslevel=9,
            mtime=(int(mtime) if reproducible else int(datetime.now().timestamp())),
        ) as gz:
            with tarfile.open(fileobj=gz, mode="w", format=tarfile.PAX_FORMAT) as tar:
                for entry in iter_entries(module_dir):
                    rel = os.path.relpath(entry, module_dir)
                    arcname = module if rel == "." else os.path.join(module, rel)
                    arcname = arcname.replace(os.sep, "/")
                    info = tar.gettarinfo(entry, arcname)
                    normalize_mode(info, arcname)
                    if reproducible:
                        info.uid = 0
                        info.gid = 0
                        info.uname = "root"
                        info.gname = "root"
                        info.mtime = int(mtime)
                        info.pax_headers = {}
                    if info.isfile():
                        with open(entry, "rb") as f:
                            tar.addfile(info, f)
                    else:
                        tar.addfile(info)


# ---------------------------------------------------------------- 校验
REQUIRED = [
    "install.sh",
    "uninstall.sh",
    ".valid",
    "webs/Module_%s.asp",
    "scripts",
    "bin/%s",
]

# ELF 头：magic(4) + EI_CLASS(1) + EI_DATA(1) ... e_machine 在偏移 18
ELF_MAGIC = b"\x7fELF"
ELFCLASS32 = 1
EM_ARM = 40


def check_binary(path):
    """校验主程序是「32 位 ARM 静态 ELF」且不是空壳。

    历史教训（2026-12-10）：.buildtmp 被清理后 GOTMPDIR 不存在，build_bin.sh 编译失败，
    但调用方用 `| tail` 吞掉了退出码，build.py 照样打出一个 42KB、不含二进制的包，
    自检还全过。装到路由器上就是插件启动失败。所以这里直接验二进制本身。
    """
    problems = []
    if not os.path.isfile(path):
        return ["缺少主程序 %s" % os.path.relpath(path, os.path.dirname(path))]
    size = os.path.getsize(path)
    if size < 500 * 1024:
        problems.append("主程序只有 %d 字节，不像一个完整二进制（压缩后应约 1.9MB）" % size)
    with open(path, "rb") as f:
        head = f.read(20)
    if head[:4] != ELF_MAGIC:
        problems.append("主程序不是 ELF 文件")
    elif len(head) >= 20:
        if head[4] != ELFCLASS32:
            problems.append("主程序不是 32 位 ELF（路由器跑不了）")
        if head[18] != EM_ARM:
            problems.append("主程序不是 ARM 架构（e_machine=%d）" % head[18])
    return problems


def precheck(module_dir, module):
    problems = []
    for item in REQUIRED:
        rel = item % module if "%s" in item else item
        path = os.path.join(module_dir, rel)
        if not os.path.exists(path):
            problems.append("缺少 %s" % rel)
    bin_path = os.path.join(module_dir, "bin", module)
    problems.extend(check_binary(bin_path))
    if problems:
        print("[FAIL] 包结构不完整或主程序不可用：")
        for p in problems:
            print("       - " + p)
        print("       提示：软件中心离线安装器 ks_tar_install.sh 会拒绝这类包。")
        return False
    return True


# ---------------------------------------------------------------- 主流程
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--module", default=None, help="插件目录名，默认取 config.json.js 的 module")
    ap.add_argument("--no-verify", action="store_true", help="跳过构建后自检")
    ap.add_argument("--reproducible", action="store_true", help="确定性构建")
    args = ap.parse_args()

    conf_path = os.path.join(ROOT, "config.json.js")
    if not os.path.isfile(conf_path):
        sys.exit("[FAIL] 未找到 config.json.js，请在插件仓库根目录执行本脚本。")

    conf = load_config(conf_path)
    module = args.module or conf.get("module")
    if not module:
        sys.exit("[FAIL] config.json.js 中缺少 module 字段。")

    version = str(conf.get("version", "0.0.1"))
    module_dir = os.path.join(ROOT, module)
    if not os.path.isdir(module_dir):
        sys.exit("[FAIL] 未找到插件目录：%s" % module_dir)

    if not precheck(module_dir, module):
        sys.exit(1)

    print("==> 构建 %s v%s" % (module, version))

    # 1. 把版本号写进包内，安装脚本会读取它并写入 dbus
    with open(os.path.join(module_dir, "version"), "w", encoding="utf-8") as f:
        f.write(version + "\n")

    # 2. 打 tar.gz
    tar_path = os.path.join(ROOT, module + ".tar.gz")
    mtime = os.environ.get("SOURCE_DATE_EPOCH", "0")
    make_tar(module_dir, module, tar_path, args.reproducible, mtime)
    digest = md5sum(tar_path)
    size = os.path.getsize(tar_path)
    print("    %s.tar.gz  %.1f KB  md5=%s" % (module, size / 1024.0, digest))

    # 3. 回写 config.json.js 与 version
    conf["module"] = module
    conf["version"] = version
    conf["md5"] = digest
    conf.setdefault("home_url", "Module_%s.asp" % module)
    conf.setdefault("title", module)
    conf.setdefault("description", module)
    conf["build_date"] = datetime.now().strftime("%Y-%m-%d_%H:%M:%S")
    dump_config(conf_path, conf)

    with open(os.path.join(ROOT, "version"), "w", encoding="utf-8") as f:
        f.write("%s\n%s\n" % (version, digest))

    # 4. 自检
    #
    # A4 修复：自检脚本缺失时**必须失败**，不再打印「跳过」后 exit 0。
    # 历史教训：tools/ 曾在上级目录，构建照常"成功"，自检形同不存在。
    # 确实要跳过时用 --no-verify 显式声明，让跳过这件事可见。
    if not args.no_verify:
        verifier = os.path.join(ROOT, "tools", "verify.py")
        if not os.path.isfile(verifier):
            sys.exit(
                "[FAIL] 未找到 %s —— 自检无法执行，拒绝产出「看起来成功」的包。\n"
                "       确实要跳过请显式加 --no-verify。" % verifier
            )
        print("==> 自检")
        import subprocess

        rc = subprocess.call([sys.executable, verifier, tar_path])
        if rc != 0:
            sys.exit("[FAIL] 自检未通过，见上方输出。")
    else:
        print("    (已按 --no-verify 跳过自检)")

    print("==> 完成：%s" % tar_path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
