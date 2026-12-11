<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta http-equiv="X-UA-Compatible" content="IE=Edge"/>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8" />
<meta HTTP-EQUIV="Pragma" CONTENT="no-cache"/>
<meta HTTP-EQUIV="Expires" CONTENT="-1"/>
<link rel="shortcut icon" href="images/favicon.png"/>
<link rel="icon" href="images/favicon.png"/>
<title>软件中心 - 示例插件</title>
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
.loading_block_spilt { background: #656565; height: 1px; width: 98%; }

/*
 * 皮肤配色：四个固件皮肤各一套，靠 body 上的 skin 属性切换。
 * 普通 ASUSWRT 是青灰色，ROG 是红色，TUF 是橙色，TS（天选）是青色。
 * 只写会变的部分（边框、强调色、按钮），页面结构不受影响。
 */
#app[skin=ASUSWRT] .demo-accent { border-color: #67767d; }
#app[skin=ASUSWRT] .demo-accent-bg { background: #2f3a3e; }
#app[skin=ASUSWRT] #log_content { outline: 1px solid #222; }

#app[skin=ROG] .demo-accent { border-color: #91071f; }
#app[skin=ROG] .demo-accent-bg { background: #91071f; }
#app[skin=ROG] #log_content { outline: 1px solid #91071f; }
#app[skin=ROG] .ks_btn { background: linear-gradient(to bottom, #91071f 0%, #700618 100%); }
#app[skin=ROG] .ks_btn:hover { background: linear-gradient(to bottom, #cf0a2c 0%, #91071f 100%); }

#app[skin=TUF] .demo-accent { border-color: #92650F; }
#app[skin=TUF] .demo-accent-bg { background: #92650F; }
#app[skin=TUF] #log_content { outline: 1px solid #92650F; }
#app[skin=TUF] .ks_btn { background: linear-gradient(to bottom, #92650F 0%, #74500b 100%); }
#app[skin=TUF] .ks_btn:hover { background: linear-gradient(to bottom, #D0982C 0%, #92650F 100%); }

#app[skin=TS] .demo-accent { border-color: #2ed9c3; }
#app[skin=TS] .demo-accent-bg { background: #2ed9c3; }
#app[skin=TS] #log_content { outline: 1px solid #2ed9c3; }
#app[skin=TS] .ks_btn { background: linear-gradient(to bottom, #2ed9c3 0%, #1a8f80 100%); }
</style>
<script type="text/javascript">
/*
 * 页面数据流（软件中心 1.5 代 API）：
 *   GET  /_api/demoapp_        读 dbus 中以 demoapp_ 开头的所有值
 *   POST /_api/  {method:...}  执行 /koolshare/scripts/ 下的脚本
 *   GET  /_temp/xxx_log.txt    读 /tmp/upload/xxx_log.txt（日志）
 *
 * 注意：本页面保留了 skin 属性，新版软件中心据此判断不需要再做 sed 换色。
 */
var params_chk = ['demoapp_enable'];
var params_inp = ['demoapp_interval'];
var dbus = {};
var refresh_flag;
var count_down;

function init() {
	show_menu(menu_hook);
	set_skin();
	get_dbus_data();
	get_status();
	register_event();
}

/*
 * 皮肤适配：
 * 固件在 nvram sc_skin 里记录当前皮肤（ASUSWRT / ROG / TUF / TS），
 * 页面的 CSS 用 #app[skin=xxx] 选择器写了四套配色，
 * 所以这里把值写到 <body id="app"> 上，颜色自动切换。
 *
 * 这样比老插件「安装时 sed 改色」好在：
 *   - 同一份 asp 适配所有机型，不用为 ROG/TUF 各维护一份
 *   - 用户换皮肤后刷新页面即可，不用重装插件
 */
function set_skin() {
	var SKN = '<% nvram_get("sc_skin"); %>';
	if (SKN) {
		$("#app").attr("skin", SKN);
	}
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
		url: "/_api/demoapp_",
		dataType: "json",
		async: false,
		success: function (data) {
			dbus = (data.result && data.result[0]) || {};
			conf2obj();
		}
	});
}

function conf2obj() {
	for (var i = 0; i < params_chk.length; i++) {
		if (dbus[params_chk[i]]) {
			E(params_chk[i]).checked = dbus[params_chk[i]] != "0";
		}
	}
	for (var i = 0; i < params_inp.length; i++) {
		if (dbus[params_inp[i]]) {
			$("#" + params_inp[i]).val(dbus[params_inp[i]]);
		}
	}
	if (dbus["demoapp_version"]) {
		E("demoapp_version").innerHTML = " " + dbus["demoapp_version"];
	}
}

function get_status() {
	var id = parseInt(Math.random() * 100000000);
	var postData = { "id": id, "method": "demoapp_status.sh", "params": [1], "fields": "" };
	$.ajax({
		type: "POST",
		cache: false,
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		success: function (response) {
			if (response.result) {
				E("demoapp_status").innerHTML = response.result;
				setTimeout("get_status();", 5000);
			}
		},
		error: function (xhr) {
			console.log(xhr);
			setTimeout("get_status();", 15000);
		}
	});
}

function save() {
	var dbus_new = {};
	for (var i = 0; i < params_chk.length; i++) {
		dbus_new[params_chk[i]] = E(params_chk[i]).checked ? '1' : '0';
	}
	for (var i = 0; i < params_inp.length; i++) {
		dbus_new[params_inp[i]] = E(params_inp[i]).value;
	}
	E("demoapp_apply").disabled = true;
	var id = parseInt(Math.random() * 100000000);
	var postData = { "id": id, "method": "demoapp_config.sh", "params": ["web_submit"], "fields": dbus_new };
	$.ajax({
		type: "POST",
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		success: function (response) {
			E("demoapp_apply").disabled = false;
			get_log();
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

function get_log(flag) {
	E("ok_button").style.visibility = "hidden";
	showWBLoadingBar();
	$.ajax({
		url: '/_temp/demoapp_log.txt',
		type: 'GET',
		cache: false,
		dataType: 'text',
		success: function (response) {
			var retArea = E("log_content");
			if (response.search("XU6J03M6") != -1) {
				retArea.value = response.replace("XU6J03M6", " ");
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
			retArea.value = response.replace("XU6J03M6", " ");
			retArea.scrollTop = retArea.scrollHeight;
		},
		error: function (xhr) {
			E("loading_block_title").innerHTML = "暂无示例插件日志信息 ...";
			E("log_content").value = "日志文件为空，请关闭本窗口！";
			E("ok_button").style.visibility = "visible";
			return false;
		}
	});
}

function menu_hook(title, tab) {
	tabtitle[tabtitle.length - 1] = new Array("", "示例插件");
	tablink[tablink.length - 1] = new Array("", "Module_demoapp.asp");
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
				<div id="loading_block_title" style="margin:10px auto;margin-left:10px;width:85%; font-size:12pt;"></div>
				<div id="loading_block_spilt" style="margin:10px 0 10px 5px;" class="loading_block_spilt"></div>
				<div style="margin-left:15px;margin-right:15px;margin-top:10px;overflow:hidden">
					<textarea cols="50" rows="25" wrap="off" readonly="readonly" id="log_content" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false" style="border:1px solid #000;width:99%; font-family:'Lucida Console'; font-size:11px;background:transparent;color:#FFFFFF;outline: none;padding-left:3px;padding-right:22px;overflow-x:hidden"></textarea>
				</div>
				<div id="ok_button" class="apply_gen" style="background:#000;visibility:hidden;">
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
							<table width="760px" border="0" cellpadding="5" cellspacing="0" bordercolor="#6b8fa3" class="FormTitle" id="FormTitle">
								<tr>
									<td bgcolor="#4D595D" colspan="3" valign="top">
										<div>&nbsp;</div>
										<div class="formfonttitle">示例插件<label id="demoapp_version"></label></div>
										<div style="float:right; width:15px; height:25px;margin-top:-20px">
											<img id="return_btn" onclick="reload_Soft_Center();" align="right" style="cursor:pointer;position:absolute;margin-left:-30px;margin-top:-25px;" title="返回软件中心" src="/images/backprev.png" onMouseOver="this.src='/images/backprevclick.png'" onMouseOut="this.src='/images/backprev.png'"></img>
										</div>
										<div style="margin:10px 0 10px 5px;" class="splitLine"></div>
										<div class="SimpleNote">
											<li>这是 koolshare 软件中心插件模板，把 demoapp 全局替换成你自己的模块名即可。</li>
											<li>开关、数值、日志三件套已经跑通，照着加你自己的配置项。</li>
										</div>
										<div id="demoapp_main">
										<table width="100%" border="1" align="center" cellpadding="4" cellspacing="0" class="FormTable">
											<thead>
												<tr>
													<td colspan="2">示例插件设定</td>
												</tr>
											</thead>
											<tr id="switch_tr">
												<th>开关</th>
												<td colspan="2">
													<div class="switch_field" style="display:table-cell;float: left;">
														<label for="demoapp_enable">
															<input id="demoapp_enable" class="switch" type="checkbox" style="display: none;">
															<div class="switch_container">
																<div class="switch_bar"></div>
																<div class="switch_circle transition_style">
																	<div></div>
																</div>
															</div>
														</label>
													</div>
													<div style="float: right;margin-top:5px;margin-right:30px;">
														<a type="button" class="ks_btn" href="javascript:void(0);" onclick="get_log(1)" style="cursor: pointer;margin-left:5px;border:none">查看日志</a>
													</div>
												</td>
											</tr>
											<tr>
												<th>状态</th>
												<td><span id="demoapp_status">正在获取状态...</span></td>
											</tr>
											<tr>
												<th title="示例插件的轮询间隔，单位秒">运行间隔（秒）</th>
												<td>
													<input type="text" id="demoapp_interval" class="input_15_table" value="10" style="width:120px;">
												</td>
											</tr>
										</table>
										</div>
										<div class="apply_gen">
											<input class="button_gen" id="demoapp_apply" onClick="save()" type="button" value="提交" />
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
