#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 Module_checkin.asp 转成本地可渲染页面（真实固件资源 + 桩后端）。
只写 /tmp，不碰仓库里的 tools/preview。"""
import json, os, re, shutil, sys

ROOT = "<项目根目录>"
VENDOR = os.path.join(ROOT, "tools/preview/vendor")
BUILD = sys.argv[2] if len(sys.argv) > 2 else "/tmp/ck16/build"
ASP = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "checkin/webs/Module_checkin.asp")

ASSETS = [
    "index_style.css", "form_style.css", "res/softcenter.css", "res/softcenter.js",
    "state.js", "js/jquery.js", "client_function.js", "general.js", "popup.js",
    "images/favicon.png", "images/backprev.png", "images/backprevclick.png",
]

def task(**kw):
    d = {"id": "x", "name": "x", "enable": True, "type": "http", "method": "GET",
         "url": "", "headers": {}, "cookie": "c=1", "auth": "", "body": "",
         "success_match": {"type": "contains", "value": "ok"}, "already_match": None,
         "timeout": 20}
    d.update(kw)
    return d

FIX = {
    "now": "2026-12-09 20:21:07",
    "tasks": [
        task(id="smzdm", name="什么值得买", type="adapter", adapter="smzdm_app",
             url="", time="08:00", freq="weekly", weekdays=[1, 4],
             retry_times=3, retry_interval=10, catchup_hours=24),
        task(id="workbuddy", name="WorkBuddy", url="https://copilot.tencent.com/x",
             cookie="w=1", timeout=20),
        task(id="github", name="GitHub 每日签到", enable=False, type="chain",
             steps=[{"name": "a", "url": "https://example.com/a"}]),
    ],
    "plan": {
        "now": "2026-12-09 20:21:07",
        "tasks": [
            {"id": "smzdm", "enabled": True, "next_run": "2026-12-10 08:00:00",
             "done_today": True, "last_status": "ok", "pending_retry": ""},
            {"id": "workbuddy", "enabled": True, "next_run": "2026-12-09 21:30:00",
             "done_today": False, "last_status": "fail",
             "pending_retry": "2026-12-09 20:31:00"},
            {"id": "github", "enabled": False, "next_run": "",
             "done_today": False, "last_status": "", "pending_retry": ""},
        ],
    },
    "history": [],
    "status": "【2026-12-09 20:21:00】运行正常（PID：1782），上次执行：2026-12-09",
}

# smzdm 12 条（验证「最近 10 条」截断），workbuddy 1 条，github 0 条
for i in range(12):
    FIX["history"].append({
        "task_id": "smzdm", "task_name": "什么值得买",
        "status": "ok" if i % 3 else "fail",
        "message": "第 %d 条记录：签到成功，获得 3 积分" % (i + 1),
        "time": "2026-11-%02d 08:00:%02d" % (i + 1, i + 10),
    })
FIX["history"].append({
    "task_id": "workbuddy", "task_name": "WorkBuddy", "status": "already",
    "message": "今日已签到（10001）", "time": "2026-12-09 08:00:14",
})

HARNESS = """
<script>
/* 本地测试 harness：桩后端 + 记录请求，不参与插件运行 */
(function () {
	var FIX = %(fixture)s;
	window.__CALLS = [];
	window.__LAST_POST = null;
	window.show_menu = function () {
		var mm = document.getElementById("mainMenu"), sm = document.getElementById("subMenu");
		if (mm) mm.innerHTML = ""; if (sm) sm.innerHTML = "";
	};
	window.refreshpage = function () {};
	if (typeof window.tabtitle === "undefined") window.tabtitle = [];
	if (typeof window.tablink === "undefined") window.tablink = [];

	function fakeResult(pd) {
		var m = (pd && pd.method) || "";
		var p = (pd && pd.params) || [];
		if (m === "checkin_status.sh") return FIX.status;
		if (m === "checkin_tasks.sh" && p[0] === "results")
			return JSON.stringify({ schema_version: 2, history: FIX.history });
		if (m === "checkin_tasks.sh" && p[0] === "presets") return "[]";
		if (m === "checkin_tasks.sh" && p[0] === "plan") return JSON.stringify(FIX.plan);
		if (m === "checkin_config.sh") { window.__LAST_POST = pd; return "1"; }
		return "";
	}

	var origAjax = window.jQuery.ajax;
	window.jQuery.ajax = function (opt) {
		opt = opt || {};
		var url = opt.url || "";
		var resp;
		if (url.indexOf("/_api/checkin_") === 0) {
			resp = { result: [FIX.dbus] };
		} else if (url.indexOf("/_api/") === 0) {
			var pd = {};
			try { pd = JSON.parse(opt.data || "{}"); } catch (e) {}
			window.__CALLS.push((pd.method || "") + ":" + ((pd.params || [])[0] || ""));
			resp = { result: fakeResult(pd) };
		} else if (url.indexOf("/_temp/") === 0) {
			resp = "test logger\\n";
		} else {
			return origAjax.apply(this, arguments);
		}
		if (opt.success) opt.success(resp);
		if (opt.complete) opt.complete({ status: 200 });
		return { done: function () { return this; }, fail: function () { return this; } };
	};
})();
</script>
"""

def main():
    if os.path.isdir(BUILD):
        shutil.rmtree(BUILD)
    os.makedirs(BUILD)
    for rel in ASSETS:
        src = os.path.join(VENDOR, rel)
        dst = os.path.join(BUILD, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(src, dst)

    html = open(ASP, encoding="utf-8").read()
    html = re.sub(r"""<%\s*nvram_get\(\s*["']sc_skin["']\s*\)\s*;?\s*%>""", "ASUSWRT", html)
    html = re.sub(r"<%[\s\S]*?%>", "", html)
    html = re.sub(r'(href|src)="/res/', r'\1="res/', html)
    html = re.sub(r'(href|src)="/js/', r'\1="js/', html)
    for f in ("state.js", "client_function.js", "general.js", "popup.js"):
        html = re.sub(r'(href|src)="/%s"' % re.escape(f), r'\1="%s"' % f, html)
    html = re.sub(r'(href|src)="/images/', r'\1="images/', html)
    # 本地拿不到的资源：Browser.js / element.css / layer.css，删引用避免 404
    for ref in ("/res/Browser.js", "css/element.css", "/res/layer/theme/default/layer.css"):
        html = re.sub(r'<link[^>]+href="%s"[^>]*>' % re.escape(ref.lstrip("/")), "", html, flags=re.I)
        html = re.sub(r'<script[^>]+src="%s"[^>]*>\s*</script>' % re.escape(ref.lstrip("/")), "", html, flags=re.I)

    fix = dict(FIX)
    fix["dbus"] = {
        "checkin_enable": "1", "checkin_run_on_boot": "1", "checkin_time": "09:15",
        "checkin_token": "tok-demo", "checkin_timeout": "20", "checkin_version": "0.1.0",
        "checkin_task_ids": "smzdm,workbuddy,github",
        "checkin_task_smzdm": json.dumps(FIX["tasks"][0], ensure_ascii=False),
        "checkin_task_workbuddy": json.dumps(FIX["tasks"][1], ensure_ascii=False),
        "checkin_task_github": json.dumps(FIX["tasks"][2], ensure_ascii=False),
    }
    harness = HARNESS % {"fixture": json.dumps(fix, ensure_ascii=False)}
    html = html.replace("</head>", harness + "\n</head>")
    out = os.path.join(BUILD, "index.html")
    open(out, "w", encoding="utf-8").write(html)
    print("built:", out)

if __name__ == "__main__":
    main()
