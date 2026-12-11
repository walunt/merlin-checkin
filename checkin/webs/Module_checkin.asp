<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta http-equiv="X-UA-Compatible" content="IE=Edge"/>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8" />
<meta HTTP-EQUIV="Pragma" CONTENT="no-cache"/>
<meta HTTP-EQUIV="Expires" CONTENT="-1"/>
<link rel="shortcut icon" href="images/favicon.png"/>
<link rel="icon" href="images/favicon.png"/>
<title>软件中心 - 签到助手</title>
<link rel="stylesheet" type="text/css" href="index_style.css"/>
<link rel="stylesheet" type="text/css" href="form_style.css"/>
<link rel="stylesheet" type="text/css" href="css/element.css">
<link rel="stylesheet" type="text/css" href="/res/softcenter.css">
<link rel="stylesheet" type="text/css" href="/res/layer/theme/default/layer.css">
<script type="text/javascript" src="/res/Browser.js"></script>
<script type="text/javascript" src="/res/softcenter.js"></script>
<script type="text/javascript" src="/state.js"></script>
<script language="JavaScript" type="text/javascript" src="/js/jquery.js"></script>
<script type="text/javascript" src="/client_function.js"></script>
<script type="text/javascript" src="/general.js"></script>
<script type="text/javascript" src="/popup.js"></script>
<style>
a:focus { outline: none; }

/* ============================================================
 * 视觉覆盖层（1.8，依据 docs/16-视觉方案.md + docs/15-视觉验收-1.6.md）
 *
 * 为什么必须写在页面里而不是改固件：审计 55 组前景/背景，25 组不达标，
 * 其中绝大多数不是页面配色写错，而是被固件全局规则抢走了控制权：
 *   .FormTable thead th{color:#000}   → 表头黑字，1.8:1
 *   .FormTable td span{color:#FFCC00} → 四个徽章状态色全部失效
 *   a:link                            → 皮肤链接色被覆盖，删除链接看不出危险
 *   a:focus{outline:none}             → 键盘焦点完全不可见
 * 做法：先抢回选择器（提高特异性/局部作用域），再上达标颜色。
 * 全部色值与对比度见 docs/16 §3~§8，勿单独改这里却不更新文档。
 * ============================================================ */
:root {
	--ck-bg-page: #334246;
	--ck-bg-card: #3C4D52;
	--ck-bg-row: #475A5F;
	--ck-bg-row-hover: #4E6165;
	--ck-bg-head: #2F3A3E;
	--ck-text-1: #FFFFFF;
	--ck-text-2: #E0E8EB;
	--ck-text-3: #C4D0D5;
	--ck-text-disabled: #A8B6BC;
	--ck-link: #9ADCF0;
	--ck-link-hover: #A8E4F5;
	--ck-link-danger: #FFBDBD;
	--ck-border: #6C7B7F;
	--ck-divider: #66787D;
	--ck-border-strong: #9BB0B7;
	--ck-focus: #A8E4F5;
}

/* 表头：固件 .FormTable thead th{color:#000000} 优先级更高，这里必须覆盖 */
.ck_table thead th,
#ck_task_body th {
	color: var(--ck-text-1) !important;
	background: var(--ck-bg-head);
}
.ck_table td { border-bottom: 1px solid var(--ck-divider); }

/* 分组标题条：「基本设定」「签到任务」两块。固件 form_style.css 给 .FormTable thead td
   写了 #92A0A5→#66757C 的渐变，白字压在浅端只有 2.69:1。保留渐变调性，把两端压深到 4.77:1。 */
#app .FormTable thead td {
	background: linear-gradient(to bottom, #66757C 0%, #4D595D 100%);
	color: var(--ck-text-1);
}

/* 徽章：.FormTable td span 会把所有 span 染成 #FFCC00，
   所以徽章一律带 class 并提权；四个状态色改为深底亮字（徽章内 ≥6.9:1） */
.ck_table .ck_badge {
	display: inline-block; padding: 2px 8px; border-radius: 3px;
	font-size: 12px; line-height: 18px; font-weight: 500;
	color: inherit; /* 让下面的类决定颜色，抵消 span 全局色 */
}
.ck_table .ck_badge_ok      { background:#0E3A26; color:#6FE0A8 !important; }
.ck_table .ck_badge_already { background:#12334D; color:#7CC6F5 !important; }
.ck_table .ck_badge_fail    { background:#4A1E22; color:#FF9B9B !important; }
.ck_table .ck_badge_never   { background:#2E3B40; color:#C4D0D5 !important; }

/* 链接：固件 a:link 会覆盖皮肤色 */
.ck_table a.ck_link,
.ck_actions a.ck_btn { color: var(--ck-link) !important; }
.ck_table a.ck_link:hover { color: var(--ck-link-hover) !important; }
.ck_table a.ck_link_danger { color: var(--ck-link-danger) !important; }
.ck_actions a.ck_btn:hover { color: var(--ck-text-1) !important; background: #5B7075; }

/* 次文与提示：原来的 2.4~3.5:1 全部不达标，统一提到 4.6:1 以上 */
.ck_table .ck_url,
.ck_table .ck_hint,
.ck_table .ck_empty,
.ck_field label,
.ck_field .ck_hint,
/* 「基本设定」表同样有提示行（路由器当前时间等），它不在 .ck_table 里，
   只写 .ck_table 会漏掉——真机实测那行只有 2.42:1。 */
#app .ck_hint { color: var(--ck-text-3) !important; }
.ck_field label { color: var(--ck-text-2) !important; }
tr:hover .ck_url { color: var(--ck-text-2) !important; }

/* 占位符：浏览器默认灰在深底上只有 3.27:1 */
.ck_field input::placeholder,
.ck_field textarea::placeholder { color: var(--ck-text-3); opacity: 1; }
/* 「默认执行时刻」「访问令牌」这两个输入框在固件表格布局里，不在 .ck_field 内，
   只写上面那条规则时它们的 placeholder 是浏览器默认 #757575（1.17:1，几乎看不见）。 */
#app input::placeholder,
#app textarea::placeholder { color: var(--ck-text-3); opacity: 1; }

/* 输入框与卡片边框：原来的半透明白合成后只有 1.3~1.65:1 */
/* 注意：原规则是 .ck_field input[type=text]（0,2,1），只写 .ck_field input（0,1,1）
   会被它压住——第一次上线就是这样没生效，真机实测边框仍是 rgba(255,255,255,.2)。 */
#app .ck_field input[type=text], #app .ck_field textarea, #app .ck_field select,
#app #checkin_time, #app #checkin_token {
	border: 1px solid var(--ck-border-strong);
}
#ck_editor, .ck_card { border: 1px solid var(--ck-border); }

/* 键盘焦点：固件 a:focus{outline:none} 让键盘用户完全看不到焦点（无障碍硬伤） */
#app a:focus, #app input:focus, #app select:focus, #app textarea:focus {
	outline: 2px solid var(--ck-focus) !important;
	outline-offset: 2px;
}

/* 开关：非文本控件按 ≥3:1 验收。开=深轨+亮描边+白滑块，关=亮轨+深滑块 */
#switch_tr .switch_bar,
.ck_table .switch_bar { background: #A8B6BC; }
#switch_tr input:checked + .switch_container .switch_bar,
.ck_table input:checked + .switch_container .switch_bar {
	background: #1E7FB0;
	box-shadow: 0 0 0 2px #6FD0FF;
}
#switch_tr .switch_circle,
.ck_table .switch_circle { background: #2F3A3E; }
#switch_tr input:checked + .switch_container .switch_circle,
.ck_table input:checked + .switch_container .switch_circle { background: #FFFFFF; }

.SimpleNote { padding: 5px 10px; }
.popup_bar_bg_ks {
	position: fixed;
	margin: auto;
	top: 0;
	left: 0;
	width: 100%;
	height: 100%;
	z-index: 99;
	filter: alpha(opacity=90);
	background-repeat: repeat;
	visibility: hidden;
	overflow: hidden;
	background: rgba(68, 79, 83, 0.85) none repeat scroll 0 0 !important;
	background-position: 0 0;
	background-size: cover;
	opacity: .94;
}
.loadingBarBlock { width: 740px; }
/* 日志弹层：标题条用表头深底，正文等宽 11/16，四周 16px 留白 */
#loadingBarBlock td { padding: 16px; background: var(--ck-bg-card); border-radius: 6px; }
#loading_block_title {
	padding: 8px 10px; background: var(--ck-bg-head); border-radius: 4px;
	font-size: 13px !important; line-height: 20px; color: var(--ck-text-1);
}
#log_content {
	line-height: 16px; padding: 8px 10px 8px 10px !important;
	background: #2F3A3E !important; color: var(--ck-text-1);
	border: 1px solid var(--ck-border) !important; border-radius: 4px;
	/* 日志是只读的，右下角那个拖拽手柄只会让人以为能拉大，去掉 */
	resize: none;
	overflow: auto;
}

/*
 * 2.1 视觉收尾（2026-12-10 真机看图发现的问题）：
 * 1) 卡片读作「凹进去」——外层 td bgcolor=#4D595D 比卡片 #3C4D52 还亮。
 *    把内容区底板压到 #334246，卡片才是「浮起」的一层。
 * 2) 日志弹层表格本体仍是固件黑底，只在 td 上抹了卡片色，四周留一圈黑。
 * 3) 提交区 .apply_gen 是固件 #4D595D 深色带，浮在卡片外像另一块面板。
 * 4) 顶部输入框 placeholder 已修，但 Cookie 框 rows=2 装不下长 Cookie。
 */
#app td[bgcolor="#4D595D"], #app td[bgcolor="#4d595d"] {
	background-color: #334246 !important;
}
#loadingBarBlock { background: var(--ck-bg-card) !important; }
/* 弹层三块（标题条 / 日志框 / 关闭按钮）原来各有各的缩进（26 / 31 / 16px），
   眼睛一看就是歪的。统一：都由 td 的 16px 内边距决定，块内不再加 margin。 */
.ck_logwrap { margin: 0 !important; }
#log_content { width: 100% !important; box-sizing: border-box !important; }
#loading_block_spilt { margin: 0 0 8px 0 !important; width: 100% !important; }
#ok_button { margin-top: 8px; }

/* 状态行：固件 .FormTable td span 把 #checkin_status 染成 #FFCC00（4.8:1，能过线
   但在一片低饱和卡片里最刺眼）。健康状态用正文白，异常仍由脚本自己在文本里说明。 */
#app #checkin_status { color: var(--ck-text-1) !important; }

/* 卡片里那张 FormTable 带 border="1"，画出一圈比卡片边框还亮的灰框，
   读作「卡片里又套了一个框」。把它的边框和行分隔统一到 --ck-divider。
   注意必须写成「卡片直接子表」：table.FormTable td 会连内嵌的 ck_table 一起命中。 */
#app .ck_card > table.FormTable { border-color: var(--ck-divider) !important; }
#app .ck_card > table.FormTable > tbody > tr > td,
#app .ck_card > table.FormTable > tbody > tr > th {
	border-color: var(--ck-divider) !important;
}

#ok_button { background: transparent !important; }
#app .apply_gen { background: transparent !important; }
.loading_block_spilt { background: #656565; height: 1px; width: 98%; }

/* 任务表格 */
.ck_table { width: 100%; border-collapse: collapse; margin-top: 6px; }
.ck_table th {
	text-align: left;
	font-weight: normal;
	padding: 7px 6px;
	font-size: 13px;
	border-bottom: 1px solid rgba(255,255,255,0.12);
	white-space: nowrap;
}
.ck_table td {
	padding: 7px 6px;
	font-size: 13px;
	border-bottom: 1px solid rgba(255,255,255,0.07);
	vertical-align: middle;
}
.ck_table tr:hover td { background: rgba(255,255,255,0.04); }
.ck_url { color: var(--ck-text-3); font-size: 12px; word-break: break-all; }
.ck_empty { padding: 18px 6px; color: var(--ck-text-3); font-size: 12px; }

/* 状态徽章 */
.ck_badge {
	display: inline-block;
	padding: 1px 8px;
	border-radius: 9px;
	font-size: 12px;
	line-height: 18px;
	white-space: nowrap;
}
.ck_badge_ok { background: rgba(60,180,110,0.18); color: #4ecb8d; }
.ck_badge_already { background: rgba(90,160,220,0.18); color: #6cb6f0; }
.ck_badge_fail { background: rgba(220,90,90,0.18); color: #ef7d7d; }
.ck_badge_never { background: rgba(160,160,160,0.15); color: #9aa7ad; }

/* 小链接按钮 */
.ck_link {
	cursor: pointer;
	margin-right: 10px;
	font-size: 13px;
	color: #7fd0e8;
	text-decoration: none;
}
.ck_link:hover { text-decoration: underline; }
.ck_link_danger { color: #ef7d7d; }

/* 编辑面板 */
#ck_editor {
	display: none;
	margin-top: 16px;
	padding: 16px;
	border: 1px solid var(--ck-border);
	border-radius: 6px;
	background: var(--ck-bg-card);
}
#ck_editor h3 {
	font-size: 14px;
	font-weight: normal;
	margin: 0 0 10px 0;
}
.ck_field { margin-bottom: 9px; }
.ck_field label {
	display: block;
	font-size: 12px;
	color: #b9c6cc;
	margin-bottom: 3px;
}
.ck_field input[type=text],
.ck_field textarea,
.ck_field select {
	width: 100%;
	box-sizing: border-box;
	font-size: 12px;
	font-family: 'Lucida Console', Consolas, monospace;
	padding: 5px 6px;
	border: 1px solid rgba(255,255,255,0.2);
	border-radius: 3px;
	background: rgba(0,0,0,0.22);
	color: #e6eef1;
	outline: none;
}
.ck_field textarea { resize: vertical; }
.ck_field input[type=text]:focus,
.ck_field textarea:focus,
.ck_field select:focus { border-color: #7fd0e8; }
.ck_field select option { background: #2f3a3e; color: #e6eef1; }
.ck_hint { font-size: 12px; color: var(--ck-text-3); margin-top: 3px; line-height: 18px; }

/* 1.6 列表新增：下次执行 / 周期 / 历史展开 / 每个任务的启停开关
 *
 * 注意：固件 form_style.css 里有 `.FormTable td span { color:#FFCC00;
 * background-color:#475a5f }`，优先级 (0,1,2) 高于单类选择器 (0,1,0)，
 * 曾把「下次执行」「历史记录」里所有 span 一律染成黄色、还盖上一层底色。
 * 所以这里的颜色/底色统一加 `.ck_table` 作用域（(0,2,0) 起），别再写裸类名。 */
.ck_table .ck_plan_on { color: #cfe4ea; background: transparent; }
.ck_table .ck_plan_off { color: #c3d0d4; background: transparent; }
.ck_table .ck_plan_retry { color: #f5cf8a; font-size: 12px; background: transparent; }
.ck_table .ck_plan_done { color: #7fe6b4; font-size: 11px; background: transparent; }
.ck_sw_label { display: inline-block; cursor: pointer; }
.ck_week_box { padding-top: 2px; }
.ck_week_box label {
	display: inline-block;
	margin: 0 12px 4px 0;
	font-size: 12px;
	color: #cfdade;
	cursor: pointer;
}
.ck_week_box input { vertical-align: middle; margin: 0 3px 0 0; }
.ck_hist_row td { background: rgba(0,0,0,0.18); padding: 6px 10px; }
.ck_table .ck_hist_head { color: #cfdade; font-size: 12px; margin-bottom: 4px; background: transparent; }
.ck_hist_item { font-size: 12px; line-height: 1.8; }
.ck_table .ck_hist_time { color: #c3d0d4; margin-right: 10px; white-space: nowrap; background: transparent; }
.ck_table .ck_hist_st { display: inline-block; min-width: 46px; margin-right: 8px; color: #dfe8eb; background: transparent; }
.ck_table .ck_hist_msg { color: #dfe8eb; background: transparent; }
/* 卡片化：任务表与编辑器各自成块，靠亮度差 + 16px 留白分层，不用阴影（固件环境下阴影不稳） */
.ck_card {
	background: var(--ck-bg-card);
	border: 1px solid var(--ck-border);
	border-radius: 6px;
	padding: 16px;
	margin-top: 16px;
}
/* 编辑器内三组调度控件：时刻与周期 / 频率细节 / 重试与补跑 */
.ck_group {
	border: 1px solid var(--ck-border);
	border-radius: 4px;
	padding: 12px;
	margin-bottom: 12px;
	background: rgba(0,0,0,0.10);
}
.ck_group_title {
	font-size: 12px;
	line-height: 18px;
	color: var(--ck-text-3);
	letter-spacing: .5px;
	margin-bottom: 8px;
}
.ck_row2 { display: flex; gap: 12px; }
.ck_row2 > div { flex: 1; }
.ck_actions { margin-top: 12px; }
.ck_btn {
	display: inline-block;
	cursor: pointer;
	padding: 5px 14px;
	font-size: 13px;
	border-radius: 3px;
	border: 1px solid rgba(255,255,255,0.25);
	background: rgba(255,255,255,0.08);
	color: var(--ck-text-2);
	margin-right: 8px;
}
.ck_btn:hover { background: rgba(255,255,255,0.15); }
.ck_btn_primary { border-color: var(--ck-link); color: var(--ck-link-hover); }

</style>
<script type="text/javascript">
/*
 * 页面数据流（软件中心 1.5 代 API）：
 *   GET  /_api/checkin_        读 dbus 中以 checkin_ 开头的所有值
 *   POST /_api/  {method:...}  执行 /koolshare/scripts/ 下的脚本
 *   GET  /_temp/checkin_log.txt 读 /tmp/upload/checkin_log.txt（日志）
 *
 * 任务配置的存储约定（与 checkin_config.sh 的 sync_tasks_json 对应）：
 *   checkin_task_ids        逗号分隔的任务 id 索引
 *   checkin_task_<id>       该任务的紧凑 JSON
 * 提交时把所有任务键一起 POST 上去，由脚本汇总成 tasks.json 给 Go 程序读。
 */
var params_chk = ['checkin_enable', 'checkin_run_on_boot'];
// params_inp 必须与页面上的输入框严格一一对应（F9 / 架构 §4.6 的 R6）：
// 数组里有、DOM 里没有，save() 取 .value 就会抛 TypeError，整个提交断掉。
// 1.5 的 checkin_timeout 早已从「基本设定」移除（任务级超时改用 ck_timeout），
// 这里同步删掉，避免再出现「数组比 DOM 多一项」的隐患。
var params_inp = ['checkin_time', 'checkin_token'];
var dbus = {};
var tasks = [];          // 当前编辑中的任务数组
var results = {};        // task_id -> 最近一次结果
var hist = {};           // task_id -> 历史记录数组（旧的在前，state.json 原样顺序）
var plan = {};           // task_id -> plan 行（下次执行 / 待重试 / 今日完成）
var presets = [];        // 内置预设
var editing_id = null;   // 正在编辑的任务 id，null 表示新增
var draft = null;        // 编辑器里的工作副本：只有点「确定」才写回 tasks[]
var refresh_flag;
var count_down;
var plan_timer = null;   // plan 轮询定时器（同一时刻只保留一个）
var WEEK_NAMES = ["一", "二", "三", "四", "五", "六", "日"];

// 初始化分步容错：早期版本里 show_menu 依赖软件中心的菜单框架，
// 直接用 URL 打开插件页（没有菜单容器）时它会抛异常，把后面所有
// 步骤一起带走——页面停在「正在获取状态...」，任务列表和预设下拉全空，
// 看起来像插件没装好。现在每一步各自 try，任何一步失败都不拖累其它步骤。
function init_step(fn, label) {
	try {
		fn();
	} catch (e) {
		if (window.console && console.log) console.log("init 步骤失败：" + label, e);
	}
}

function init() {
	init_step(function () { show_menu(menu_hook); }, "show_menu");
	init_step(get_dbus_data, "get_dbus_data");
	init_step(load_tasks, "load_tasks");
	init_step(render_tasks, "render_tasks");
	init_step(get_status, "get_status");
	init_step(load_results, "load_results");
	init_step(load_presets, "load_presets");
	init_step(load_plan, "load_plan");
	init_step(register_event, "register_event");
}

function register_event() {
	$(".popup_bar_bg_ks").click(function () {
		count_down = -1;
	});
	$(window).resize(function () {
		if ($('.popup_bar_bg_ks').css("visibility") == "visible") {
			document.scrollingElement.scrollTop = 0;
			var page_h = window.innerHeight || document.documentElement.clientHeight || document.body.clientHeight;
			var page_w = window.innerWidth || document.documentElement.clientWidth || document.body.clientWidth;
			var log_h = E("loadingBarBlock").clientHeight;
			var log_w = E("loadingBarBlock").clientWidth;
			$('#loadingBarBlock').offset({
				top: (page_h - log_h) / 2,
				left: (page_w - log_w) / 2 + 90
			});
		}
	});
}

function get_dbus_data() {
	$.ajax({
		type: "GET",
		url: "/_api/checkin_",
		dataType: "json",
		async: false,
		success: function (data) {
			dbus = (data.result && data.result[0]) || {};
			conf2obj();
		}
	});
}

function conf2obj() {
	var i;
	for (i = 0; i < params_chk.length; i++) {
		if (dbus[params_chk[i]] !== undefined) {
			E(params_chk[i]).checked = dbus[params_chk[i]] != "0";
		}
	}
	for (i = 0; i < params_inp.length; i++) {
		if (dbus[params_inp[i]] !== undefined && dbus[params_inp[i]] !== "") {
			$("#" + params_inp[i]).val(dbus[params_inp[i]]);
		}
	}
	if (dbus["checkin_version"]) {
		// 版本号旁固定标注制作者（项目约定：版本号旁标注「本系统由核桃制作」）
		E("checkin_version").innerHTML = " " + dbus["checkin_version"] + " · 本系统由核桃制作";
	}
}

/* 从 dbus 对象还原任务数组 */
function load_tasks() {
	tasks = [];
	var ids = dbus["checkin_task_ids"] || "";
	if (!ids) {
		// 索引缺失时退化为扫描所有 checkin_task_ 键
		var arr = [];
		for (var k in dbus) {
			if (k.indexOf("checkin_task_") === 0 && k !== "checkin_task_ids") {
				arr.push(k.substring("checkin_task_".length));
			}
		}
		ids = arr.join(",");
	}
	var list = ids.split(",");
	for (var i = 0; i < list.length; i++) {
		var id = trim(list[i]);
		if (!id) continue;
		var raw = dbus["checkin_task_" + id];
		if (!raw) continue;
		try {
			tasks.push(typeof raw === "string" ? JSON.parse(raw) : raw);
		} catch (e) {
			// 单条坏数据不影响其他任务
			console.log("任务 " + id + " 解析失败", e);
		}
	}
}

function trim(s) {
	return (s || "").replace(/^[\s\r\n\t]+|[\s\r\n\t]+$/g, "");
}

function esc(s) {
	if (s === undefined || s === null) return "";
	return String(s)
		.replace(/&/g, "&amp;")
		.replace(/</g, "&lt;")
		.replace(/>/g, "&gt;")
		.replace(/"/g, "&quot;");
}

/* ================= 1.6 调度字段的展示辅助 =================
 * 生效时刻、周期文案、下次执行都只做「显示」，真正判定在 Go 的 scheduleOf；
 * 页面绝不自算下次时间，否则迟早跟 daemon 分叉（架构 §3.3 / §4.4）。
 */
function is_num(v) {
	return typeof v === "number" && isFinite(v);
}

/* 任务生效时刻：time 非空 = 独立时刻；空 = 继承全局默认时刻 */
function task_time_label(t) {
	var own = trim(t.time);
	var v = own ? own : (trim(E("checkin_time").value) || "08:00");
	return esc(v) + (own ? "（独立）" : "（全局）");
}

function freq_label(t) {
	var f = t.freq || "daily";
	if (f === "weekly") {
		var wd = t.weekdays || [];
		var names = [];
		for (var i = 0; i < wd.length; i++) {
			if (wd[i] >= 1 && wd[i] <= 7) names.push(WEEK_NAMES[wd[i] - 1]);
		}
		return names.length ? ("每周" + names.join("、")) : "每周（未选日）";
	}
	if (f === "interval") {
		return "每" + (is_num(t.interval_days) && t.interval_days > 0 ? t.interval_days : 1) + "天";
	}
	return "每天";
}

/* plan 回包里的时间串 "2026-12-10 08:00:00" -> "12-10 08:00" */
function fmt_plan_time(s) {
	var m = /^\d{4}-(\d{2}-\d{2})[ T](\d{2}:\d{2})/.exec(s || "");
	return m ? (m[1] + " " + m[2]) : (s || "");
}

/* 单个任务的「下次执行」单元格内容 */
function plan_html_for(t) {
	if (!t.enable) return '<span class="ck_plan_off">已停用</span>';
	var p = plan[t.id];
	if (!p) return '<span class="ck_plan_off">—</span>';
	var html = "";
	if (p.pending_retry) {
		html += '<span class="ck_plan_retry">重试 ' + esc(fmt_plan_time(p.pending_retry)) + '</span>';
	} else if (p.next_run) {
		html += '<span class="ck_plan_on">' + esc(fmt_plan_time(p.next_run)) + '</span>';
	} else {
		html += '<span class="ck_plan_off">—</span>';
	}
	if (p.done_today) html += '<div class="ck_plan_done">今日已完成</div>';
	return html;
}

/* 状态列：与「总开关」同款标记，点击即保存（F-03） */
function task_switch_html(i, t) {
	// 标记与「总开关」逐层对齐（switch_field > label > input + switch_container），
	// 因为开关样式来自固件 css/element.css，改结构就有塌陷风险。
	var checked = t.enable ? ' checked="checked"' : '';
	return '<div class="switch_field" style="display:inline-block;float:none;">' +
		'<label class="ck_sw_label" for="ck_en_' + i + '" title="点击启用 / 停用">' +
		'<input id="ck_en_' + i + '" class="switch" type="checkbox" style="display: none;"' + checked +
		' onchange="toggle_task(' + i + ', this)">' +
		'<div class="switch_container">' +
		'<div class="switch_bar"></div>' +
		'<div class="switch_circle transition_style"><div></div></div>' +
		'</div></label></div>';
}

function hist_status_text(s) {
	if (s === "ok") return "成功";
	if (s === "already") return "已签到";
	if (s === "fail") return "失败";
	return "未知";
}

/* 渲染任务列表（6 列：任务 / 地址 / 状态 / 下次执行 / 上次结果 / 操作） */
function render_tasks() {
	var html = "";
	if (tasks.length === 0) {
		html = '<tr><td colspan="6" class="ck_empty">还没有签到任务。点下方「新增任务」或「从预设添加」开始。</td></tr>';
	} else {
		for (var i = 0; i < tasks.length; i++) {
			var t = tasks[i];
			var r = results[t.id];
			// F-09：徽章可点，展开该任务最近 10 条记录
			var cls, txt;
			if (!r) {
				cls = "ck_badge_never"; txt = "尚未执行";
			} else if (r.status === "ok") {
				cls = "ck_badge_ok"; txt = "成功";
			} else if (r.status === "already") {
				cls = "ck_badge_already"; txt = "已签到";
			} else {
				cls = "ck_badge_fail"; txt = "失败";
			}
			var badge = '<span class="ck_badge ' + cls + '" style="cursor:pointer"' +
				' title="点击查看最近 10 条记录" onclick="toggle_hist(' + i + ')">' + txt + '</span>';
			html += '<tr id="ck_row_' + i + '">';
			html += '<td>' + esc(t.name || t.id) +
				'<div class="ck_url">' + esc(t.id) + ' · ' + esc(t.type || "http") + '</div>' +
				'<div class="ck_url">' + task_time_label(t) + ' · ' + esc(freq_label(t)) + '</div></td>';
			html += '<td class="ck_url">' + esc(t.url || "") + '</td>';
			html += '<td>' + task_switch_html(i, t) + '</td>';
			html += '<td class="ck_plan" id="ck_next_' + i + '">' + plan_html_for(t) + '</td>';
			html += '<td>' + badge + '</td>';
			html += '<td style="white-space:nowrap">' +
				'<a class="ck_link" href="javascript:void(0);" onclick="edit_task(\'' + esc(t.id) + '\')">编辑</a>' +
				'<a class="ck_link ck_link_danger" href="javascript:void(0);" onclick="delete_task(\'' + esc(t.id) + '\')">删除</a>' +
				'</td>';
			html += '</tr>';
			html += '<tr class="ck_hist_row" id="ck_hist_' + i + '" style="display:none;">' +
				'<td colspan="6" class="ck_hist_cell"></td></tr>';
		}
	}
	E("ck_task_body").innerHTML = html;
	E("ck_task_count").innerHTML = tasks.length;
}

/* F-09：展开 / 收起某个任务的历史（只渲染列表，不请求） */
function toggle_hist(i) {
	var row = E("ck_hist_" + i);
	if (!row) return;
	if (row.style.display !== "none") {
		row.style.display = "none";
		return;
	}
	var t = tasks[i];
	if (!t) return;
	var cell = row.getElementsByTagName("td")[0];
	var list = hist[t.id] || [];
	var start = list.length > 10 ? list.length - 10 : 0;
	var html = '<div class="ck_hist_head">「' + esc(t.name || t.id) + '」最近 ' +
		(list.length - start) + ' 条记录（最早的在上）　' +
		'<a class="ck_link" href="javascript:void(0);" onclick="toggle_hist(' + i + ')">收起</a></div>';
	if (!list.length) {
		html += '<div class="ck_hist_item ck_plan_off">还没有执行记录。</div>';
	} else {
		for (var k = start; k < list.length; k++) {
			html += '<div class="ck_hist_item">' +
				'<span class="ck_hist_time">' + esc(list[k].time || "") + '</span>' +
				'<span class="ck_hist_st">' + esc(hist_status_text(list[k].status)) + '</span>' +
				'<span class="ck_hist_msg">' + esc(list[k].message || "") + '</span>' +
				'</div>';
		}
	}
	cell.innerHTML = html;
	row.style.display = "";
}

/* 读取最近执行结果 */
function load_results() {
	var id = parseInt(Math.random() * 100000000);
	var postData = { "id": id, "method": "checkin_tasks.sh", "params": ["results"], "fields": "" };
	$.ajax({
		type: "POST",
		cache: false,
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		success: function (response) {
			if (!response.result) return;
			try {
				var st = JSON.parse(response.result);
				results = {};
				hist = {};
				var h = st.history || [];
				// results 只留每个任务最后一条（徽章用）；
				// hist 保留全部（F-09 展开最近 10 条用，state.json 本身只留 30 条）
				for (var i = 0; i < h.length; i++) {
					var tid = h[i].task_id;
					if (!tid) continue;
					results[tid] = h[i];
					if (!hist[tid]) hist[tid] = [];
					hist[tid].push(h[i]);
				}
				render_tasks();
			} catch (e) {
				console.log("结果解析失败", e);
			}
		}
	});
}

/* ================= 下次执行（F-08 / 架构 §4.4） =================
 * 数据来自 checkin_tasks.sh ["plan"]，next_run 由 Go 的 scheduleOf 计算，
 * 页面只负责显示，绝不在前端自己推日期。
 *
 * 轮询节奏（工单要求）：成功 5 秒；失败退到 15 秒。
 * 关键点：每 5 秒只重绘「下次执行」单元格 + 路由器当前时间，
 * 不调用 render_tasks()，否则整张表（含输入中的编辑器）每 5 秒重建一次。
 */
function schedule_plan(ms) {
	if (plan_timer) { clearTimeout(plan_timer); plan_timer = null; }
	plan_timer = setTimeout("load_plan();", ms);
}

function load_plan() {
	var id = parseInt(Math.random() * 100000000);
	var postData = { "id": id, "method": "checkin_tasks.sh", "params": ["plan"], "fields": "" };
	$.ajax({
		type: "POST",
		cache: false,
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		success: function (response) {
			var ok = false;
			// 老插件没有 plan 动作时会回 {"ok":false,...} 或 -8/-2 之类的数字，
			// 一律当作「暂时取不到」，退到 15 秒重试，页面保持「—」不崩。
			if (response && typeof response.result === "string") {
				try {
					var p = JSON.parse(response.result);
					if (p && p.tasks) {
						plan = {};
						for (var i = 0; i < p.tasks.length; i++) {
							if (p.tasks[i] && p.tasks[i].id) plan[p.tasks[i].id] = p.tasks[i];
						}
						if (p.now) {
							E("ck_router_time").innerHTML = "路由器当前时间：" + esc(p.now);
						}
						paint_plan();
						ok = true;
					}
				} catch (e) {
					console.log("plan 解析失败", e);
				}
			}
			schedule_plan(ok ? 5000 : 15000);
		},
		error: function (xhr) {
			console.log(xhr);
			schedule_plan(15000);
		}
	});
}

/* 只刷新「下次执行」单元格，不重建列表 */
function paint_plan() {
	for (var i = 0; i < tasks.length; i++) {
		var el = E("ck_next_" + i);
		if (el) el.innerHTML = plan_html_for(tasks[i]);
	}
}


/* 读取内置预设 */
function load_presets() {
	var id = parseInt(Math.random() * 100000000);
	var postData = { "id": id, "method": "checkin_tasks.sh", "params": ["presets"], "fields": "" };
	$.ajax({
		type: "POST",
		cache: false,
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		success: function (response) {
			if (!response.result) return;
			try {
				presets = JSON.parse(response.result) || [];
				var sel = E("ck_preset");
				var html = '<option value="">从预设添加...</option>';
				for (var i = 0; i < presets.length; i++) {
					html += '<option value="' + esc(presets[i].key) + '">' + esc(presets[i].title) + '</option>';
				}
				sel.innerHTML = html;
			} catch (e) {
				console.log("预设解析失败", e);
			}
		}
	});
}

function on_preset_change() {
	var key = E("ck_preset").value;
	if (!key) return;
	for (var i = 0; i < presets.length; i++) {
		if (presets[i].key !== key) continue;
		var t = JSON.parse(JSON.stringify(presets[i].task));
		// 预设 id 可能与已有任务冲突，加后缀区分（真正入列表在「确定」时）
		var base = t.id, n = 2;
		while (find_task(t.id)) {
			t.id = base + "_" + n;
			n++;
		}
		draft = t;
		E("ck_preset").value = "";
		show_editor(null);
		return;
	}
}

function find_task(id) {
	for (var i = 0; i < tasks.length; i++) {
		if (tasks[i].id === id) return tasks[i];
	}
	return null;
}

function delete_task(id) {
	for (var i = 0; i < tasks.length; i++) {
		if (tasks[i].id !== id) continue;
		tasks.splice(i, 1);
		break;
	}
	if (editing_id === id) {
		editing_id = null;
		draft = null;
		E("ck_editor").style.display = "none";
	}
	render_tasks();
}

/* 生成任务 id。
 * 旧实现是 "task" + (tasks.length + 1)，删掉一条再新建就会复用旧 id；
 * 复用出来的新任务会继承旧任务 state.json 里的 done_day，当天被判定
 * 「今天已经跑过」而静默不执行（DEF-16，真机复现 5 次）。
 * 改为「时间戳后 6 位 + 递增序号」，删除后新建不会再撞回旧 id。
 * 字符集限制为小写字母数字下划线：它会进 onclick="edit_task('...')"
 * 和 dbus 键名 checkin_task_<id>。 */
var __id_seq = 0;
function new_id() {
	var suffix = String(Date.now() % 1000000);
	while (suffix.length < 6) suffix = "0" + suffix;
	var id, guard = 0;
	do {
		__id_seq = (__id_seq + 1) % 100;
		id = "task" + suffix + (__id_seq < 10 ? "0" : "") + __id_seq;
		guard++;
	} while ((find_task(id) || (draft && draft.id === id)) && guard < 100);
	return id;
}

function add_task() {
	var t = {
		id: new_id(),
		name: "新任务",
		enable: true,
		type: "http",
		method: "GET",
		url: "",
		headers: {},
		cookie: "",
		auth: "",
		body: "",
		success_match: { type: "contains", value: "" },
		already_match: null,
		timeout: 20
	};
	// 只放进编辑器草稿：点「确定」才进列表，点「取消」就当没发生过。
	draft = t;
	show_editor(null);
}

/* 列表里的「编辑」入口。
 * 0.3.2 里 render_tasks() 拼的是 onclick="edit_task('id')"，但函数本身
 * 在重构时丢了，点「编辑」只抛 ReferenceError: edit_task is not defined，
 * 编辑器面板永远不出现（真机 2026-12-09 用户复现）。 */
function edit_task(id) {
	return show_editor(id);
}

function show_editor(id) {
	var t;
	if (id === null || id === undefined) {
		t = draft;                       // 新增 / 预设：用外部准备好的草稿
		if (!t) return;
	} else {
		var src = find_task(id);
		if (!src) return;
		draft = JSON.parse(JSON.stringify(src));   // 编辑副本：取消即丢弃
		t = draft;
	}
	editing_id = (id === null || id === undefined) ? null : id;

	E("ck_edit_title").innerHTML = (editing_id === null) ? "新增任务" : ("编辑任务：" + esc(t.name || ""));
	E("ck_id").value = t.id || "";
	E("ck_name").value = t.name || "";
	// 1.6 起 Go 只接受 http / chain / adapter；老配置里若残留 script，
	// 下拉框没有对应 option 会变成空值，保存时把 type 写成空串同样会被拒。
	// 这里显式回落成 http 并提示用户重选，避免「一保存整份配置就失败」。
	var ty = t.type || "http";
	if (ty !== "http" && ty !== "chain" && ty !== "adapter") ty = "http";
	E("ck_type").value = ty;
	E("ck_method").value = (t.method || "GET").toUpperCase();
	E("ck_url").value = t.url || "";
	E("ck_cookie").value = t.cookie || "";
	E("ck_auth").value = t.auth || "";
	E("ck_body").value = t.body || "";
	E("ck_headers").value = t.headers ? JSON.stringify(t.headers) : "";
	E("ck_timeout").value = t.timeout || 20;
	E("ck_steps").value = t.steps ? JSON.stringify(t.steps, null, 2) : "";

	// 调度字段：缺失 = 继承默认值。注意 0 是有意义的值（不重试 / 不补跑），
	// 所以必须用 typeof 判断而不是真值判断，否则显式 0 会被当成「没填」。
	E("ck_time").value = t.time || "";
	E("ck_freq").value = t.freq || "daily";
	var wd = (t.weekdays && t.weekdays.length) ? t.weekdays : [1, 2, 3, 4, 5, 6, 7];
	for (var d = 1; d <= 7; d++) {
		E("ck_wd_" + d).checked = (wd.indexOf(d) >= 0);
	}
	E("ck_interval_days").value = is_num(t.interval_days) ? String(t.interval_days) : "";
	E("ck_retry_times").value = is_num(t.retry_times) ? String(t.retry_times) : "";
	E("ck_retry_interval").value = is_num(t.retry_interval) ? String(t.retry_interval) : "";
	E("ck_catchup_hours").value = is_num(t.catchup_hours) ? String(t.catchup_hours) : "";

	E("ck_success_type").value = (t.success_match && t.success_match.type) || "contains";
	E("ck_success_value").value = (t.success_match && t.success_match.value) || "";
	E("ck_already_type").value = (t.already_match && t.already_match.type) || "contains";
	E("ck_already_value").value = (t.already_match && t.already_match.value) || "";

	E("ck_editor").style.display = "block";
	sync_type_fields();
	sync_freq_fields();
	if (t.type && t.type !== ty) {
		set_note("原任务类型「" + t.type + "」已不再支持，已切到 http；请确认请求地址后再保存。", true);
	}
	document.scrollingElement.scrollTop = E("ck_editor").offsetTop - 60;
}

/* 按任务类型显示对应字段 */
function sync_type_fields() {
	var type = E("ck_type").value;
	E("ck_http_fields").style.display = (type === "http") ? "block" : "none";
	E("ck_chain_fields").style.display = (type === "chain") ? "block" : "none";
	// adapter（内置适配器）由预设生成：地址/请求头/脚本都不需要，
	// 只保留名称、Cookie、超时与判定字段，避免用户误填把适配器改成 http。
	if (type === "adapter") {
		set_note("内置适配器任务：签名与请求由插件完成，只需填 Cookie。", false);
	}
}

/* 按周期类型显隐：weekly 显示 7 个勾选框，interval 显示天数输入（F1） */
function sync_freq_fields() {
	var f = E("ck_freq").value;
	E("ck_week_fields").style.display = (f === "weekly") ? "block" : "none";
	E("ck_interval_fields").style.display = (f === "interval") ? "block" : "none";
	/* 每天时「频率细节」组里两个字段都隐藏，整组也收起，否则只剩一个空标题 */
	var grp = E("ck_freq_group");
	if (grp) grp.style.display = (f === "daily") ? "none" : "block";
	if (f === "interval") update_interval_hint();
}

/* 「每 N 天」的参考信息：上次执行来自 results，下次来自 plan（都只显示，不参与判定） */
function update_interval_hint() {
	var el = E("ck_interval_hint");
	if (!el) return;
	var last = "—", next = "—";
	if (editing_id !== null) {
		var r = results[editing_id];
		if (r && r.time) last = r.time;
		var p = plan[editing_id];
		if (p && p.next_run) next = p.next_run;
	}
	el.innerHTML = "上次执行：" + esc(last) + "　下次：" + esc(next) +
		"<br>「每 N 天」从最近一次收尾日（成功或放弃）起算，满 N 天到期。";
}

/* 读取可选整数：留空 = 未设置（不写进任务 JSON，沿用后端默认值） */
function read_opt_int(id, min, max, err) {
	var raw = trim(E(id).value);
	if (raw === "") return { ok: true, val: null };
	if (!/^\d+$/.test(raw)) return { ok: false, err: err };
	var n = parseInt(raw, 10);
	if (isNaN(n) || n < min || n > max) return { ok: false, err: err };
	return { ok: true, val: n };
}

function apply_editor() {
	var t = draft;
	if (!t) return;

	var headers = {};
	var hv = trim(E("ck_headers").value);
	if (hv) {
		try {
			headers = JSON.parse(hv);
		} catch (e) {
			set_note("请求头不是合法的 JSON，请检查格式。", true);
			return;
		}
	}

	var steps = null;
	if (E("ck_type").value === "chain") {
		var sv = trim(E("ck_steps").value);
		if (!sv) {
			set_note("多步任务需要填写步骤 JSON。", true);
			return;
		}
		try {
			steps = JSON.parse(sv);
		} catch (e) {
			set_note("步骤 JSON 格式有误，请检查。", true);
			return;
		}
	}

	var name = trim(E("ck_name").value);
	if (!name) {
		set_note("任务名称不能为空。", true);
		return;
	}

	t.name = name;
	t.type = E("ck_type").value;
	t.method = E("ck_method").value;
	t.url = trim(E("ck_url").value);
	t.headers = headers;
	t.cookie = trim(E("ck_cookie").value);
	t.auth = trim(E("ck_auth").value);
	t.body = E("ck_body").value;
	t.timeout = parseInt(E("ck_timeout").value, 10) || 20;
	delete t.script;   // script 类型已从 Go 删除（F8），老字段一并清掉

	var sv2 = trim(E("ck_success_value").value);
	t.success_match = sv2 ? { type: E("ck_success_type").value, value: sv2 } : null;
	var av2 = trim(E("ck_already_value").value);
	t.already_match = av2 ? { type: E("ck_already_type").value, value: av2 } : null;

	if (steps) {
		t.steps = steps;
	} else {
		delete t.steps;
	}

	if (t.type === "http" && !t.url) {
		set_note("HTTP 任务需要填写请求地址。", true);
		return;
	}

	// ---- 1.6 调度字段：先校验，不合法一律不入列表（架构 §2.4 前端层）----
	// 时刻：留空 = 继承全局；填了就允许 8:00 这种写法，但必须能归一成 HH:MM。
	var time_val = trim(E("ck_time").value);
	if (time_val) {
		var mt = /^(\d{1,2}):(\d{2})$/.exec(time_val);
		if (!mt) {
			set_note("时刻格式应为 HH:MM（例如 08:00），或留空使用默认时刻。", true);
			return;
		}
		var hh = parseInt(mt[1], 10), mi = parseInt(mt[2], 10);
		if (hh > 23 || mi > 59) {
			set_note("时刻格式应为 HH:MM（00:00 ~ 23:59）。", true);
			return;
		}
		time_val = (hh < 10 ? "0" + hh : "" + hh) + ":" + mt[2];
	}

	var freq_val = E("ck_freq").value;
	if (freq_val !== "daily" && freq_val !== "weekly" && freq_val !== "interval") {
		set_note("周期类型不合法，请重新选择。", true);
		return;
	}

	var weekdays = [];
	if (freq_val === "weekly") {
		for (var wd = 1; wd <= 7; wd++) {
			if (E("ck_wd_" + wd).checked) weekdays.push(wd);
		}
		if (weekdays.length === 0) {
			set_note("「每周」至少要选一天。", true);
			return;
		}
	}

	var v_int = { ok: true, val: null };
	if (freq_val === "interval") {
		v_int = read_opt_int("ck_interval_days", 1, 30, "间隔天数应为 1~30 的整数。");
		if (!v_int.ok) { set_note(v_int.err, true); return; }
	}
	var v_rt = read_opt_int("ck_retry_times", 0, 5, "失败重试次数应为 0~5 的整数。");
	if (!v_rt.ok) { set_note(v_rt.err, true); return; }
	var v_ri = read_opt_int("ck_retry_interval", 1, 120, "重试间隔应为 1~120 分钟。");
	if (!v_ri.ok) { set_note(v_ri.err, true); return; }
	var v_ch = read_opt_int("ck_catchup_hours", 0, 24, "补跑窗口应为 0~24 小时。");
	if (!v_ch.ok) { set_note(v_ch.err, true); return; }

	// 只写生效字段：留空就删掉，让后端按默认值解释（§2.2「不把默认值回写」）。
	if (time_val) t.time = time_val; else delete t.time;
	t.freq = freq_val;
	if (freq_val === "weekly") t.weekdays = weekdays; else delete t.weekdays;
	if (freq_val === "interval" && v_int.val !== null) t.interval_days = v_int.val;
	else delete t.interval_days;
	if (v_rt.val !== null) t.retry_times = v_rt.val; else delete t.retry_times;
	if (v_ri.val !== null) t.retry_interval = v_ri.val; else delete t.retry_interval;
	if (v_ch.val !== null) t.catchup_hours = v_ch.val; else delete t.catchup_hours;

	var is_new = (editing_id === null);
	if (is_new) {
		// 提交前再确认一次 id 不撞（期间可能新增过别的任务）
		var base = t.id, n = 2;
		while (find_task(t.id)) { t.id = base + "_" + n; n++; }
		tasks.push(t);
	} else {
		var idx = -1;
		for (var i = 0; i < tasks.length; i++) {
			if (tasks[i].id === editing_id) { idx = i; break; }
		}
		if (idx >= 0) tasks[idx] = t; else tasks.push(t);
	}

	editing_id = null;
	draft = null;
	E("ck_editor").style.display = "none";
	set_note(is_new ? "新任务已加入列表，记得点下方「提交」保存到路由器。" : "任务已更新，记得点下方「提交」保存到路由器。", false);
	render_tasks();
}

function cancel_editor() {
	// 取消：草稿直接丢掉。列表里的任务对象从头到尾没被改过，
	// 所以不需要回滚——这也修掉了「点新增没确定，列表就多一条」的旧行为。
	draft = null;
	editing_id = null;
	E("ck_editor").style.display = "none";
	render_tasks();
}

function set_note(msg, is_error) {
	var el = E("ck_note");
	el.innerHTML = esc(msg);
	el.style.color = is_error ? "#FFBDBD" : "#C4D0D5";
}

function get_status() {
	var id = parseInt(Math.random() * 100000000);
	var postData = { "id": id, "method": "checkin_status.sh", "params": [1], "fields": "" };
	$.ajax({
		type: "POST",
		cache: false,
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		success: function (response) {
			if (response.result) {
				E("checkin_status").innerHTML = esc(response.result);
				setTimeout("get_status();", 5000);
			}
		},
		error: function (xhr) {
			console.log(xhr);
			setTimeout("get_status();", 15000);
		}
	});
}

/* 保存到路由器。
 * onDone 可选：任务启停开关复用同一条保存链路（F-03），但它不需要弹日志层，
 * 而是自己决定成功后刷新什么；不传 onDone 时保持原行为（点「提交」→ 看日志）。 */
function save(onDone) {
	var dbus_new = {};
	var i;
	var el;

	// 页面元素缺失时必须跳过而不是抛异常：
	// 曾经 params_inp 里留着 checkin_timeout，但「基本设定」表里已经没有这个
	// 输入框，E("checkin_timeout") 得到 null，.value 直接抛 TypeError，
	// 整个 save() 在第一行循环就断了——用户点「提交」毫无反应，
	// 任务永远存不进 dbus（真机表现为任务库恒为空）。
	for (i = 0; i < params_chk.length; i++) {
		el = E(params_chk[i]);
		if (el) dbus_new[params_chk[i]] = el.checked ? '1' : '0';
	}
	for (i = 0; i < params_inp.length; i++) {
		el = E(params_inp[i]);
		if (el) dbus_new[params_inp[i]] = el.value;
	}

	// 任务索引 + 每个任务一个键（避开单键长度上限）
	var ids = [];
	for (i = 0; i < tasks.length; i++) {
		var t = tasks[i];
		if (!t.id) continue;
		ids.push(t.id);
		dbus_new["checkin_task_" + t.id] = JSON.stringify(t);
	}
	// 删光任务时 ids 为空。不能发空字符串——httpdb 遇到空值会直接
	// dbus remove 这个键，脚本侧 dbus get 得到空，就会进入 fallback
	// 扫描（checkin_config.sh:96），把残留的 checkin_task_* 全部捞回来，
	// 已删除的任务复活。发哨兵值让索引保持非空，fallback 就不会触发。
	dbus_new["checkin_task_ids"] = ids.length ? ids.join(",") : "none";

	E("checkin_apply").disabled = true;
	var id = parseInt(Math.random() * 100000000);
	var postData = { "id": id, "method": "checkin_config.sh", "params": ["web_submit"], "fields": dbus_new };
	$.ajax({
		type: "POST",
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		success: function (response) {
			E("checkin_apply").disabled = false;
			if (typeof onDone === "function") { onDone(true); return; }
			get_log(0);
		},
		error: function (xhr) {
			E("checkin_apply").disabled = false;
			console.log(xhr);
			if (typeof onDone === "function") { onDone(false); return; }
		}
	});
}

/* F-03：列表里的任务启停开关。点击 = 立即走 web_submit 保存并重启 daemon，
 * 所以必须把「已生效」写在提示行里，避免用户以为只是改了显示。
 * 保存过程中禁用该开关，防连续点击重复提交。 */
function toggle_task(i, cb) {
	var t = tasks[i];
	if (!t) return;
	var want = cb ? cb.checked : !t.enable;
	if (cb) cb.disabled = true;
	t.enable = want;
	set_note("正在保存：任务「" + (t.name || t.id) + "」" + (want ? "启用" : "停用") + " ...", false);
	save(function (ok) {
		if (cb) cb.disabled = false;
		if (!ok) {
			t.enable = !want;
			if (cb) cb.checked = !want;
			set_note("保存失败，开关已还原。请确认插件运行正常后重试。", true);
			return;
		}
		set_note("已生效：任务「" + (t.name || t.id) + "」已" + (want ? "启用" : "停用") +
			"，配置已保存到路由器。", false);
		load_plan();
		load_results();
	});
}

/* 立即签到一次 */
function run_now() {
	E("checkin_run").disabled = true;
	var id = parseInt(Math.random() * 100000000);
	var postData = { "id": id, "method": "checkin_config.sh", "params": ["run"], "fields": "" };
	$.ajax({
		type: "POST",
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		success: function (response) {
			E("checkin_run").disabled = false;
			get_log(0);
		},
		error: function (xhr) {
			E("checkin_run").disabled = false;
			console.log(xhr);
		}
	});
}

function showWBLoadingBar() {
	document.scrollingElement.scrollTop = 0;
	E("loading_block_title").innerHTML = "应用中，请稍后 ...";
	E("LoadingBar").style.visibility = "visible";
	var page_h = window.innerHeight || document.documentElement.clientHeight || document.body.clientHeight;
	var page_w = window.innerWidth || document.documentElement.clientWidth || document.body.clientWidth;
	var log_h = E("loadingBarBlock").clientHeight;
	var log_w = E("loadingBarBlock").clientWidth;
	$('#loadingBarBlock').offset({
		top: (page_h - log_h) / 2,
		left: (page_w - log_w) / 2 + 90
	});
}

function hideWBLoadingBar() {
	E("LoadingBar").style.visibility = "hidden";
	E("ok_button").style.visibility = "hidden";
	if (refresh_flag == "1") {
		refreshpage();
	}
}

function count_down_close() {
	if (count_down == "0") {
		hideWBLoadingBar();
	}
	if (count_down < 0) {
		E("ok_button1").value = "手动关闭";
		return false;
	}
	E("ok_button1").value = "自动关闭（" + count_down + "）";
	--count_down;
	setTimeout("count_down_close();", 1000);
}

/* 解析日志全文。
 * 日志格式：若干行正文 + XU6J03M6 作为分段标记，可重复出现。
 *   done  —— 是否已出现结束符（出现即本轮写完）
 *   text  —— 展示给用户的内容：全文，只把标记本身去掉
 * 没有任何标记时（daemon 刚启动、还没写过结束符）done=false，text 为全文。
 *
 * 历史说明：1.6 及更早用 search() 取第一个标记判定结束；主程序在提交之后
 * 追加的自动执行日志因此停在「提交那一刻」，必须关掉弹层重开才看得到。 */
function log_tail(response) {
	var MARK = "XU6J03M6";
	var body = response || "";
	var last = body.lastIndexOf(MARK);
	if (last < 0) {
		return { done: false, text: body };
	}
	// 显示全文，只把分段标记本身去掉：用户既想看到「提交」那段（应用配置、
	// 已同步几个任务），也想看到之后自动执行的记录，只显示最后一段会丢信息。
	return { done: true, text: body.split(MARK).join("") };
}

function get_log(flag) {
	E("ok_button").style.visibility = "hidden";
	showWBLoadingBar();
	$.ajax({
		url: '/_temp/checkin_log.txt',
		type: 'GET',
		cache: false,
		dataType: 'text',
		success: function (response) {
			var retArea = E("log_content");
			/* 用「最后一个」结束符判断本轮是否写完。
			 * 脚本在每次提交结束时写一个 XU6J03M6，主程序之后又往同一文件
			 * 追加自动执行的日志行。旧实现用 search() 取第一个匹配就判定
			 * 结束并停止轮询，于是弹层停在「提交那一刻」的日志上，之后
			 * 自动执行的记录要关掉弹层重开才看得到（DEF-18）。
			 * 改为 lastIndexOf：只要出现过标记就算本轮可读，后续追加的
			 * 内容也随之一并显示（见 log_tail）。 */
			var tail = log_tail(response);
			if (tail.done) {
				retArea.value = tail.text;
				E("ok_button").style.visibility = "visible";
				retArea.scrollTop = retArea.scrollHeight;
				if (flag == 1) {
					count_down = -1;
					refresh_flag = 0;
				} else {
					count_down = 6;
					refresh_flag = 1;
				}
				count_down_close();
				return false;
			}
			setTimeout("get_log(" + flag + ");", 200);
			retArea.value = tail.text;
			retArea.scrollTop = retArea.scrollHeight;
		},
		error: function (xhr) {
			E("loading_block_title").innerHTML = "暂无签到助手日志信息 ...";
			E("log_content").value = "日志文件为空，请关闭本窗口！";
			E("ok_button").style.visibility = "visible";
			return false;
		}
	});
}

function menu_hook(title, tab) {
	tabtitle[tabtitle.length - 1] = new Array("", "签到助手");
	tablink[tablink.length - 1] = new Array("", "Module_checkin.asp");
}
</script>
</head>
<body id="app" skin="ASUSWRT" onload="init();">
	<div id="TopBanner"></div>
	<div id="Loading" class="popup_bg"></div>
	<div id="LoadingBar" class="popup_bar_bg_ks" style="z-index: 200;">
		<table cellpadding="5" cellspacing="0" id="loadingBarBlock" class="loadingBarBlock" align="center">
			<tr>
				<td height="100">
				<div id="loading_block_title" style="margin:0 0 8px 0;font-size:12pt;"></div>
				<div id="loading_block_spilt" style="margin:10px 0 10px 5px;" class="loading_block_spilt"></div>
				<div class="ck_logwrap">
					<textarea cols="50" rows="25" wrap="off" readonly="readonly" id="log_content" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false" style="border:1px solid #000;width:100%; font-family:'Lucida Console'; font-size:11px;background:transparent;color:#FFFFFF;outline: none;padding-left:3px;padding-right:3px;overflow-x:hidden"></textarea>
				</div>
				<div id="ok_button" class="apply_gen" style="visibility:hidden;">
					<input id="ok_button1" class="button_gen" type="button" onclick="hideWBLoadingBar()" value="确定">
				</div>
				</td>
			</tr>
		</table>
	</div>
	<table class="content" align="center" cellpadding="0" cellspacing="0">
		<tr>
			<td width="17">&nbsp;</td>
			<td valign="top" width="202">
				<div id="mainMenu"></div>
				<div id="subMenu"></div>
			</td>
			<td valign="top">
				<div id="tabMenu" class="submenuBlock"></div>
				<table width="98%" border="0" align="left" cellpadding="0" cellspacing="0">
					<tr>
						<td align="left" valign="top">
							<table width="820px" border="0" cellpadding="5" cellspacing="0" bordercolor="#6b8fa3" class="FormTitle" id="FormTitle">
								<tr>
									<td bgcolor="#4D595D" colspan="3" valign="top">
										<div>&nbsp;</div>
										<div class="formfonttitle">签到助手<label id="checkin_version"></label></div>
										<div style="float:right; width:15px; height:25px;margin-top:-20px">
											<img id="return_btn" onclick="reload_Soft_Center();" align="right" style="cursor:pointer;position:absolute;margin-left:-30px;margin-top:-25px;" title="返回软件中心" src="/images/backprev.png" onMouseOver="this.src='/images/backprevclick.png'" onMouseOut="this.src='/images/backprev.png'"></img>
										</div>
										<div style="margin:10px 0 10px 5px;" class="splitLine"></div>
										<div class="SimpleNote">
											<li>插件每天在你设定的时刻，自动依次执行下面启用的签到任务。</li>
											<li>每个任务就是一次 HTTP 请求：填好地址和 Cookie，再写一句「响应里出现什么算成功」即可。换站点不用改代码，加一行任务就行。</li>
											<li>Cookie 和令牌保存在路由器本地（文件权限 600），不会外传。请自行保管，不要截图分享。</li>
										</div>

										<!-- ================= 全局设定 ================= -->
										<div class="ck_card">
										<table width="100%" border="1" align="center" cellpadding="4" cellspacing="0" class="FormTable">
											<thead>
												<tr>
													<td colspan="2">基本设定</td>
												</tr>
											</thead>
											<tr id="switch_tr">
												<th>开关</th>
												<td colspan="2">
													<div class="switch_field" style="display:table-cell;float: left;">
														<label for="checkin_enable">
															<input id="checkin_enable" class="switch" type="checkbox" style="display: none;">
															<div class="switch_container">
																<div class="switch_bar"></div>
																<div class="switch_circle transition_style">
																	<div></div>
																</div>
															</div>
														</label>
													</div>
													<div style="float: right;margin-top:5px;margin-right:30px;">
														<a type="button" class="ks_btn" href="javascript:void(0);" onclick="run_now()" id="checkin_run" style="cursor: pointer;margin-left:5px;border:none">立即签到</a>
														<a type="button" class="ks_btn" href="javascript:void(0);" onclick="get_log(1)" style="cursor: pointer;margin-left:5px;border:none">查看日志</a>
													</div>
												</td>
											</tr>
											<tr>
												<th>状态</th>
												<td>
													<span id="checkin_status">正在获取状态...</span>
													<div class="ck_hint" id="ck_router_time" style="margin-top:2px;">路由器当前时间：—</div>
												</td>
											</tr>
											<tr>
												<th title="未单独设置执行时刻的任务使用这个时刻，格式 HH:MM">默认执行时刻</th>
												<td>
													<input type="text" id="checkin_time" class="input_15_table" value="08:00" style="width:100px;" placeholder="08:00">
													<span class="ck_hint" style="display:inline;margin-left:8px;">格式 HH:MM，路由器时间；未单独设置时刻的任务使用它</span>
												</td>
											</tr>
											<tr>
												<th title="路由器重启后，如果当天还没签到过就补跑一次">启动补跑</th>
												<td>
													<label for="checkin_run_on_boot">
														<input id="checkin_run_on_boot" class="switch" type="checkbox" style="display: none;">
														<div class="switch_container">
															<div class="switch_bar"></div>
															<div class="switch_circle transition_style">
																<div></div>
															</div>
														</div>
													</label>
												</td>
											</tr>
											<tr>
												<th title="WorkBuddy 等站点需要的访问令牌，任务里用 ${token} 引用">访问令牌</th>
												<td>
													<input type="text" id="checkin_token" class="input_15_table" value="" style="width:70%;" placeholder="可选，任务中用 ${token} 引用">
													<div class="ck_hint">令牌存在路由器本地，不写进任务配置，避免导出配置时泄露。</div>
												</td>
											</tr>
										</table>
										</div><!-- /.ck_card 基本设定 -->

										<!-- ================= 任务列表 ================= -->
										<div class="ck_card">
										<table width="100%" border="1" align="center" cellpadding="4" cellspacing="0" class="FormTable">
											<thead>
												<tr>
													<td colspan="2">签到任务（<span id="ck_task_count">0</span> 个）</td>
												</tr>
											</thead>
											<tr>
												<td colspan="2">
													<table class="ck_table">
														<thead>
															<tr>
																<th style="width:22%">任务</th>
																<th style="width:28%">地址</th>
																<th style="width:9%">状态</th>
																<th style="width:15%">下次执行</th>
																<th style="width:12%">上次结果</th>
																<th style="width:14%">操作</th>
															</tr>
														</thead>
														<tbody id="ck_task_body">
															<tr><td colspan="6" class="ck_empty">正在加载任务...</td></tr>
														</tbody>
													</table>

													<div class="ck_actions">
														<a class="ck_btn" href="javascript:void(0);" onclick="add_task()">新增任务</a>
														<select id="ck_preset" class="ck_btn" style="width:190px;padding:5px 6px;" onchange="on_preset_change()">
															<option value="">从预设添加...</option>
														</select>
													</div>
													<div class="ck_hint" id="ck_note" style="margin-top:6px;"></div>
												</td>
											</tr>
										</table>
										</div><!-- /.ck_card 任务列表 -->

										<!-- ================= 编辑面板 ================= -->
										<div id="ck_editor">
											<h3 id="ck_edit_title">编辑任务</h3>

											<div class="ck_row2">
												<div class="ck_field">
													<label>任务 ID（唯一，保存后不要随意改）</label>
													<input type="text" id="ck_id" value="" readonly="readonly">
												</div>
												<div class="ck_field">
													<label>显示名称</label>
													<input type="text" id="ck_name" value="" placeholder="例如：什么值得买">
												</div>
											</div>

											<div class="ck_row2">
												<div class="ck_field">
													<label>任务类型</label>
													<select id="ck_type" onchange="sync_type_fields()">
														<option value="adapter">adapter —— 内置适配器（免填地址，如什么值得买）</option>
														<option value="http">http —— 单次请求（绝大多数站点）</option>
														<option value="chain">chain —— 多步请求（先登录再签到）</option>
													</select>
												</div>
												<div class="ck_field">
													<label>超时（秒）</label>
													<input type="text" id="ck_timeout" value="20" placeholder="20">
												</div>
											</div>

											<!-- 1.6 调度字段：每任务执行时刻与周期（F-01 / F-02）。
											     字段名与默认值严格对应 docs/12-架构-签到增强.md §2.1；
											     留空 = 不写入该字段 = 沿用后端默认值，所以输入框一律不预填默认值。 -->
											<div class="ck_group">
											<div class="ck_group_title">时刻与周期</div>
											<div class="ck_row2">
												<div class="ck_field">
													<label>执行时刻（可选，HH:MM）</label>
													<input type="text" id="ck_time" value="" placeholder="留空 = 使用默认时刻">
													<div class="ck_hint">留空用顶部「默认执行时刻」；填了就是本任务独立时刻，如 08:00。</div>
												</div>
												<div class="ck_field">
													<label>执行周期</label>
													<select id="ck_freq" onchange="sync_freq_fields()">
														<option value="daily">每天</option>
														<option value="weekly">每周指定几天</option>
														<option value="interval">每隔 N 天</option>
													</select>
												</div>
											</div>

											</div><!-- /.ck_group 时刻与周期 -->

											<div class="ck_group" id="ck_freq_group" style="display:none">
											<div class="ck_group_title">频率细节</div>
											<div class="ck_field" id="ck_week_fields" style="display:none">
												<label>星期（可多选，至少一天）</label>
												<div class="ck_week_box">
													<label><input type="checkbox" id="ck_wd_1" checked="checked">周一</label>
													<label><input type="checkbox" id="ck_wd_2" checked="checked">周二</label>
													<label><input type="checkbox" id="ck_wd_3" checked="checked">周三</label>
													<label><input type="checkbox" id="ck_wd_4" checked="checked">周四</label>
													<label><input type="checkbox" id="ck_wd_5" checked="checked">周五</label>
													<label><input type="checkbox" id="ck_wd_6" checked="checked">周六</label>
													<label><input type="checkbox" id="ck_wd_7" checked="checked">周日</label>
												</div>
											</div>

											<div class="ck_field" id="ck_interval_fields" style="display:none">
												<label>间隔天数（1~30）</label>
												<input type="text" id="ck_interval_days" value="" placeholder="1">
												<div class="ck_hint" id="ck_interval_hint"></div>
											</div>

											</div><!-- /.ck_group 频率细节 -->

											<div class="ck_group">
											<div class="ck_group_title">重试与补跑</div>
											<div class="ck_row2">
												<div class="ck_field">
													<label>失败重试次数（0~5）</label>
													<input type="text" id="ck_retry_times" value="" placeholder="默认 3">
													<div class="ck_hint">0 = 当天失败后不再自动重试。</div>
												</div>
												<div class="ck_field">
													<label>重试间隔（分钟，1~120）</label>
													<input type="text" id="ck_retry_interval" value="" placeholder="默认 10">
													<div class="ck_hint">留空 = 默认 10 分钟。</div>
												</div>
											</div>

											<div class="ck_field">
												<label>错过补跑（小时，0~24）</label>
												<input type="text" id="ck_catchup_hours" value="" placeholder="默认 24">
												<div class="ck_hint">断电 / 断网错过原定时刻时，在这个窗口内补跑一次；0 = 不补跑，留空 = 默认 24 小时。</div>
											</div>

											</div><!-- /.ck_group 重试与补跑 -->

											<!-- Cookie 与类型无关：内置适配器任务（如什么值得买）
											     也必须填 Cookie，所以放在 http 字段块外面，
											     否则选 adapter 时整个 Cookie 输入框被隐藏，
											     用户根本没法给适配器任务换 Cookie（0.3.4）。 -->
											<div class="ck_field">
												<label>Cookie</label>
												<textarea id="ck_cookie" rows="4" placeholder="从浏览器开发者工具里复制完整的 Cookie"></textarea>
												<div class="ck_hint">adapter / http / chain 都由它身份识别，适配器任务至少要填这一项。</div>
											</div>

											<!-- http 字段 -->
											<div id="ck_http_fields">
												<div class="ck_row2">
													<div class="ck_field">
														<label>请求方法</label>
														<select id="ck_method">
															<option value="GET">GET</option>
															<option value="POST">POST</option>
														</select>
													</div>
													<div class="ck_field">
														<label>请求地址</label>
														<input type="text" id="ck_url" value="" placeholder="https://example.com/api/checkin">
													</div>
												</div>
												<div class="ck_field">
													<label>请求头（JSON，可选）</label>
													<textarea id="ck_headers" rows="2" placeholder='{"Referer":"https://example.com/"}'></textarea>
													<div class="ck_hint">例如什么值得买需要 Referer，WorkBuddy 需要 Content-Type 和 Accept。</div>
												</div>
												<div class="ck_row2">
													<div class="ck_field">
														<label>Authorization（可选）</label>
														<input type="text" id="ck_auth" value="" placeholder="Bearer ${token}">
														<div class="ck_hint">${token} 取顶部「访问令牌」的值。</div>
													</div>
													<div class="ck_field">
														<label>请求体（POST 用，可选）</label>
														<input type="text" id="ck_body" value="" placeholder="{}">
													</div>
												</div>
											</div>

											<!-- chain 字段 -->
											<div id="ck_chain_fields" style="display:none">
												<div class="ck_field">
													<label>步骤（JSON 数组）</label>
													<textarea id="ck_steps" rows="10" placeholder='[
  {"name":"login","method":"POST","url":"https://example.com/api/login",
   "body":"{\"user\":\"${var_user}\"}",
   "extract":[{"var":"tk","type":"json","path":"data.token"}]},
  {"name":"checkin","method":"POST","url":"https://example.com/api/checkin",
   "auth":"Bearer ${tk}",
   "success_match":{"type":"contains","value":"\"ok\":true"}}
]'></textarea>
													<div class="ck_hint">前一步的 extract 结果供后续步骤引用。type 可选 json / regex / header。</div>
												</div>
											</div>

											<!-- 判定规则 -->
											<div class="ck_row2">
												<div class="ck_field">
													<label>成功判定</label>
													<select id="ck_success_type">
														<option value="contains">响应包含这段文字</option>
														<option value="regex">响应匹配这个正则</option>
													</select>
													<input type="text" id="ck_success_value" value="" placeholder='"error_code":0' style="margin-top:4px;">
												</div>
												<div class="ck_field">
													<label>已签到判定（可选）</label>
													<select id="ck_already_type">
														<option value="contains">响应包含这段文字</option>
														<option value="regex">响应匹配这个正则</option>
													</select>
													<input type="text" id="ck_already_value" value="" placeholder="10001" style="margin-top:4px;">
													<div class="ck_hint">命中则记为「今日已签到」，不算失败。</div>
												</div>
											</div>

											<div class="ck_actions">
												<a class="ck_btn ck_btn_primary" href="javascript:void(0);" onclick="apply_editor()">确定</a>
												<a class="ck_btn" href="javascript:void(0);" onclick="cancel_editor()">取消</a>
											</div>
										</div>

										<div class="apply_gen">
											<input class="button_gen" id="checkin_apply" onClick="save()" type="button" value="提交" />
										</div>
									</td>
								</tr>
							</table>
						</td>
					</tr>
				</table>
			</td>
			<td width="10" align="center" valign="top"></td>
		</tr>
	</table>
	<div id="footer"></div>
</body>
</html>
