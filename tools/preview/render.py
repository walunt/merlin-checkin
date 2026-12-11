#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
把插件 .asp 页面转成可离线渲染的静态 HTML，用于 Before/After 视觉对比。

背景
----
.asp 里含固件模板语法 <% nvram_get("sc_skin"); %>，浏览器不认识；页面还引用
大量固件资源（/res/softcenter.js、/state.js、index_style.css ...），本地没有。

本脚本的处理原则：**能用真文件就用真文件，只有真文件拿不到时才桩**。

  [真] index_style.css / form_style.css        -> 来自 asuswrt-merlin.ng 上游
  [真] state.js / general.js / popup.js /
       client_function.js / js/jquery.js       -> 同上
  [真] res/softcenter.js / res/softcenter.css  -> 来自 koolshare/rogsoft 仓库
  [真] images/backprev*.png / favicon.png      -> 来自 merlin 上游
  [桩] res/Browser.js                          -> 浏览器探测，缺失不影响布局
  [桩] css/element.css、res/layer/.../layer.css -> element-ui/layer 样式，缺失只影响弹层
  [桩] show_menu() / refreshpage()             -> 依赖固件 Session/require，桩环境跑不起来
  [桩] $.ajax 假后端                            -> 返回固定示例数据

**拿不到、且不伪造的**：switch_bar / switch_circle / switch_container /
switch_field / transition_style 这组开关控件样式，在所有已获取的固件与
koolshare CSS 里都是 0 命中（详见 README.md）。两个页面用的是完全相同的开关
标记，缺失对 Before/After 影响一致，所以如实保留其"塌陷"状态，不做美化。

用法:
    python3 render.py                 # 生成 build/before.html build/after.html
    python3 render.py --skin ROG      # 指定皮肤（默认 ASUSWRT）
"""

import argparse
import json
import os
import re
import shutil
import sys

HERE = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))          # ksplugin/
VENDOR = os.path.join(HERE, "vendor")
BUILD = os.path.join(HERE, "build")


# ------------------------------------------------------------------ 资源映射
# .asp 里的引用 -> vendor/ 下的真实文件。值为 None 表示本地确实没有，需要桩。
ASSET_MAP = {
    "index_style.css": "index_style.css",
    "form_style.css": "form_style.css",
    "/res/softcenter.css": "res/softcenter.css",
    "/res/softcenter.js": "res/softcenter.js",
    "/state.js": "state.js",
    "/js/jquery.js": "js/jquery.js",
    "/client_function.js": "client_function.js",
    "/general.js": "general.js",
    "/popup.js": "popup.js",
    "images/favicon.png": "images/favicon.png",
    "images/backprev.png": "images/backprev.png",
    "images/backprevclick.png": "images/backprevclick.png",
    # 本地缺失，桩掉（见模块 docstring）
    "/res/Browser.js": None,
    "css/element.css": None,
    "/res/layer/theme/default/layer.css": None,
}


def build_asset_tree():
    """
    把 vendor/ 铺到 build/ 下，并让页面里的绝对路径能解析。

    页面用 /res/x、/js/x、/images/x 这种根绝对路径，file:// 下会解析到文件系统
    根，打不开。所以这里不靠目录结构，而是由 rewrite_paths() 把引用改写成相对
    build/ 的路径；本函数只负责把需要的文件复制到 build/ 对应位置。
    """
    if os.path.isdir(BUILD):
        shutil.rmtree(BUILD)
    os.makedirs(BUILD)

    copied = []
    for src_rel in set(v for v in ASSET_MAP.values() if v):
        src = os.path.join(VENDOR, src_rel)
        dst = os.path.join(BUILD, src_rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(src, dst)
        copied.append(src_rel)
    return copied


def rewrite_paths(html):
    """把固件根绝对路径与同目录引用改写成本地相对路径。"""
    # /res/x -> res/x ; /js/x -> js/x ; /state.js -> state.js 等
    html = re.sub(r'(href|src)="/res/', r'\1="res/', html)
    html = re.sub(r'(href|src)="/js/', r'\1="js/', html)
    html = re.sub(r'(href|src)="/state\.js"', r'\1="state.js"', html)
    html = re.sub(r'(href|src)="/client_function\.js"', r'\1="client_function.js"', html)
    html = re.sub(r'(href|src)="/general\.js"', r'\1="general.js"', html)
    html = re.sub(r'(href|src)="/popup\.js"', r'\1="popup.js"', html)
    # 页面里的 /images/backprev.png
    html = re.sub(r'(href|src)="/images/', r'\1="images/', html)
    return html


def replace_template_syntax(html, skin):
    """替换固件模板语法。除 sc_skin 外，若有其它 <% %> 一并清空。"""
    html = re.sub(
        r"""<%\s*nvram_get\(\s*["']sc_skin["']\s*\)\s*;?\s*%>""",
        skin,
        html,
    )
    html = re.sub(r"<%[\s\S]*?%>", "", html)
    return html


def drop_missing_assets(html):
    """把本地确实没有的资源引用删掉，避免 file:// 下的 404 噪音。"""
    for ref, local in ASSET_MAP.items():
        if local is not None:
            continue
        pat = r'<link[^>]+href="%s"[^>]*>' % re.escape(ref.lstrip("/"))
        html = re.sub(pat, "", html, flags=re.I)
        pat = r'<script[^>]+src="%s"[^>]*>\s*</script>' % re.escape(ref.lstrip("/"))
        html = re.sub(pat, "", html, flags=re.I)
    return html


# --------------------------------------------------------------- 注入 harness
def build_harness(fixture):
    """生成注入用的 harness：show_menu 桩 + $.ajax 假后端 + 渲染后置动作。"""
    return """
<script>
/* ==========================================================================
   预览 harness —— 仅用于本地截图，不参与插件实际运行。
   作用：
     1. 覆盖依赖固件 Session/require 的 show_menu()、refreshpage()
     2. 把 $.ajax 换成固定返回的假后端（get_dbus_data 是 async:false，必须同步回调）
     3. 页面初始化完成后执行少量后置动作（展开编辑面板等）
   ========================================================================== */
(function () {
	"use strict";

	/* ---- 固件里依赖后端 session 的函数，本地跑不起来，给空实现 ---- */
	window.show_menu = function () {
		var mm = document.getElementById("mainMenu");
		var sm = document.getElementById("subMenu");
		if (mm) mm.innerHTML = "";
		if (sm) sm.innerHTML = "";
	};
	window.refreshpage = function () {};
	if (typeof window.tabtitle === "undefined") window.tabtitle = [];
	if (typeof window.tablink === "undefined") window.tablink = [];

	var FIX = %(fixture)s;

	/* ---- 假后端：按 method / url 返回固定数据 ---- */
	function fakeResult(postData) {
		var m = (postData && postData.method) || "";
		var p = (postData && postData.params) || [];
		if (m === "checkin_status.sh" || m === "demoapp_status.sh") {
			return FIX.status;
		}
		if (m === "checkin_tasks.sh" && p[0] === "results") {
			return JSON.stringify({ history: FIX.history });
		}
		if (m === "checkin_tasks.sh" && p[0] === "presets") {
			return JSON.stringify(FIX.presets);
		}
		return "";
	}

	var origAjax = window.jQuery && window.jQuery.ajax;
	window.jQuery.ajax = function (opt) {
		opt = opt || {};
		var url = opt.url || "";
		var resp;

		if (url.indexOf("/_api/checkin_") === 0) {
			resp = { result: [FIX.dbus] };
		} else if (url.indexOf("/_api/demoapp_") === 0) {
			resp = { result: [FIX.dbus] };
		} else if (url.indexOf("/_api/") === 0) {
			var pd = {};
			try { pd = JSON.parse(opt.data || "{}"); } catch (e) {}
			resp = { result: fakeResult(pd) };
		} else if (url.indexOf("/_temp/") === 0) {
			resp = "preview: no log file in local stub\\n";
		} else {
			return origAjax.apply(this, arguments);
		}

		/* async:false 必须同步回调，否则 dbus 拿不到数据 */
		if (opt.success) opt.success(resp);
		if (opt.complete) opt.complete({ status: 200 });
		return { done: function () { return this; }, fail: function () { return this; } };
	};

	/* ---- 初始化完成后执行后置动作 ---- */
	window.addEventListener("load", function () {
		setTimeout(function () {
			try {
				if (typeof FIX.after === "function") FIX.after();
			} catch (e) {
				console.log("preview after() 失败", e);
			}
			/* show_editor 会把页面滚下去，截图前复位 */
			document.scrollingElement.scrollTop = 0;
			if (document.body) document.body.scrollTop = 0;
		}, 300);
	});
})();
</script>
""" % {"fixture": json.dumps(fixture, ensure_ascii=False)}


def build_fixture():
    """示例数据。数值取自插件自带的 presets 与 scripts，保证形态真实。"""
    task_smzdm = {
        "id": "smzdm", "name": "什么值得买", "enable": True, "type": "http",
        "method": "GET",
        "url": "https://zhiyou.smzdm.com/user/checkin/jsonp_checkin?_=${ts}",
        "headers": {"Referer": "https://www.smzdm.com/"},
        "cookie": "sess=***; __ckguid=***",
        "timeout": 20,
        "success_match": {"type": "regex", "value": '"error_code"\\s*:\\s*0'},
    }
    task_workbuddy = {
        "id": "workbuddy", "name": "WorkBuddy", "enable": True, "type": "http",
        "method": "POST",
        "url": "https://copilot.tencent.com/v2/billing/meter/daily-checkin",
        "headers": {"Content-Type": "application/json", "Accept": "application/json"},
        "auth": "Bearer ***",
        "body": "{}",
        "timeout": 20,
        "success_match": {"type": "regex", "value": '"code"\\s*:\\s*0\\b'},
        "already_match": {"type": "contains", "value": "10001"},
    }
    task_github = {
        "id": "github", "name": "GitHub 每日签到", "enable": False, "type": "chain",
        "timeout": 30,
        "steps": [
            {"name": "取 token", "method": "GET",
             "url": "https://example.com/api/token",
             "success_match": {"type": "contains", "value": "ok"},
             "extract": [{"name": "token", "type": "regex", "value": 'token="([^"]+)"'}]},
            {"name": "签到", "method": "POST",
             "url": "https://example.com/api/checkin",
             "auth": "Bearer ${token}"},
        ],
    }

    dbus = {
        "checkin_enable": "1",
        "checkin_run_on_boot": "1",
        "checkin_time": "08:00",
        "checkin_token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.preview-only",
        "checkin_timeout": "20",
        "checkin_version": "0.1.0",
        "checkin_task_ids": "smzdm,workbuddy,github",
        "checkin_task_smzdm": json.dumps(task_smzdm, ensure_ascii=False),
        "checkin_task_workbuddy": json.dumps(task_workbuddy, ensure_ascii=False),
        "checkin_task_github": json.dumps(task_github, ensure_ascii=False),
        # demoapp 的键
        "demoapp_enable": "1",
        "demoapp_interval": "10",
        "demoapp_version": "0.1.0",
    }

    history = [
        {"task_id": "smzdm", "task_name": "什么值得买", "status": "ok",
         "message": "签到成功，获得 3 积分", "time": "2026-11-06 08:00:12"},
        {"task_id": "workbuddy", "task_name": "WorkBuddy", "status": "already",
         "message": "今日已签到（10001）", "time": "2026-11-06 08:00:14"},
        {"task_id": "github", "task_name": "GitHub 每日签到", "status": "fail",
         "message": "连接超时", "time": "2026-11-05 08:00:31"},
    ]

    presets = [
        {"key": "smzdm", "title": "什么值得买"},
        {"key": "workbuddy", "title": "WorkBuddy"},
        {"key": "generic", "title": "通用（空白模板）"},
        {"key": "newsite", "title": "新站点（自定义）"},
    ]

    status = "【2026-11-06 08:00:00】运行正常（PID：12345），上次执行：2026-11-06"

    fixture = {
        "dbus": dbus,
        "history": history,
        "presets": presets,
        "status": status,
        # 字符串化的后置动作，见下方拼接
        "after": "__AFTER_HOOK__",
    }
    return fixture


def make_after_hook(page):
    """页面初始化后要做的事：展开编辑面板，让截图体现完整形态。"""
    if page == "checkin":
        return (
            "function () {"
            "  try { show_editor('smzdm'); } catch (e) { console.log(e); }"
            "}"
        )
    return "null"


def render(src, dst, skin, page):
    with open(src, "r", encoding="utf-8") as f:
        html = f.read()

    html = replace_template_syntax(html, skin)
    html = rewrite_paths(html)
    html = drop_missing_assets(html)

    fixture = build_fixture()
    harness = build_harness(fixture)
    harness = harness.replace('"__AFTER_HOOK__"', make_after_hook(page))

    # harness 必须排在页面内联脚本之前（覆盖 show_menu），
    # 但页面内联脚本里定义了 show_editor，后置动作在 load 事件里调用，顺序没问题。
    html = html.replace("</head>", harness + "\n</head>")

    with open(dst, "w", encoding="utf-8") as f:
        f.write(html)
    return dst


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--skin", default="ASUSWRT", help="皮肤，默认 ASUSWRT")
    args = ap.parse_args()

    copied = build_asset_tree()
    print("复制固件资源 %d 个到 build/" % len(copied))

    after = render(
        os.path.join(ROOT, "checkin", "webs", "Module_checkin.asp"),
        os.path.join(BUILD, "after.html"),
        args.skin, "checkin",
    )
    before = render(
        os.path.join(ROOT, "demoapp", "webs", "Module_demoapp.asp"),
        os.path.join(BUILD, "before.html"),
        args.skin, "demoapp",
    )

    print("生成:", before)
    print("生成:", after)
    print("皮肤:", args.skin)
    return 0


if __name__ == "__main__":
    sys.exit(main())
