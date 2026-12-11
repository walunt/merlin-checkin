#!/usr/bin/env node
/* 美术总监 · 1.6 视觉验收截图（真机）
 * 用团队共享 shared/cdp.js，不另写一套。
 * 输出：docs/shots/1.6-visual/*.png  + 同目录 measure.json
 */
const fs = require('fs');
const path = require('path');
const { launch, openPage, sleep } = require('../shared/cdp.js');

const ROOT = '<项目根目录>';
const OUT = path.join(ROOT, 'docs/shots/1.6-visual');
const ROUTER = process.env.ROUTER_IP;
const USER = process.env.RUSER;
const PASS = process.env.RPASS || process.env.DSH_SECRET_ROUTER_RPASS;

/* 路由器地址与登录名一律从环境变量读：仓库里不写任何内网信息 */
if (!ROUTER) { console.error('缺少 ROUTER_IP（路由器地址）'); process.exit(2); }
if (!USER) { console.error('缺少 RUSER（路由器登录名）'); process.exit(2); }

const PORT = Number(process.env.CDP_PORT || 9531);

if (!PASS) { console.error('缺少 RPASS'); process.exit(2); }
fs.mkdirSync(OUT, { recursive: true });

async function login(page) {
  const u = JSON.stringify(USER), p = JSON.stringify(PASS);
  await page.eval('document.form.login_username.value=' + u + ';'
    + 'document.form.login_passwd.value=' + p + ';'
    + 'document.form.login_authorization.value=btoa(' + u + '+\':\'+' + p + ');'
    + 'document.form.login_captcha.value=btoa(\'\');'
    + 'document.form.login_username.disabled=false;'
    + 'document.form.login_passwd.disabled=false;'
    + 'document.form.next_page.value=\'\';'
    + 'document.form.submit();1');
  await sleep(6000);
  const url = await page.eval('location.href');
  if (String(url).indexOf('Main_Login') >= 0) throw new Error('登录失败，仍在登录页');
  return url;
}

const MEASURE = `(function(){
  var out = {};
  var pick = function(el){
    if (!el) return null;
    var cs = getComputedStyle(el);
    var r = el.getBoundingClientRect();
    return { color: cs.color, bg: cs.backgroundColor, fontSize: cs.fontSize,
      fontWeight: cs.fontWeight, lineHeight: cs.lineHeight, radius: cs.borderRadius,
      border: cs.borderTopColor + ' ' + cs.borderTopWidth,
      pad: cs.paddingTop + '/' + cs.paddingRight + '/' + cs.paddingBottom + '/' + cs.paddingLeft,
      w: Math.round(r.width*10)/10, h: Math.round(r.height*10)/10,
      x: Math.round(r.left*10)/10, y: Math.round(r.top*10)/10,
      text: (el.textContent||'').trim().slice(0,60) };
  };
  out.skin = document.getElementById('app') ? document.getElementById('app').getAttribute('skin') : null;
  out.bodyBg = getComputedStyle(document.body).backgroundColor;
  out.formTitle = pick(document.getElementById('FormTitle'));
  var tables = document.querySelectorAll('.FormTable');
  out.formTables = Array.prototype.map.call(tables, function(t){
    var r = t.getBoundingClientRect(); return {w: Math.round(r.width), h: Math.round(r.height)};
  });
  out.ckTable = pick(document.querySelector('.ck_table'));
  out.thead = Array.prototype.map.call(document.querySelectorAll('.ck_table thead th'), function(th){
    var r = th.getBoundingClientRect(); return {t: th.textContent.trim(), w: Math.round(r.width)};
  });
  var rows = document.querySelectorAll('#ck_task_body tr');
  out.rows = [];
  for (var i=0;i<rows.length;i++){
    var tr = rows[i];
    if (tr.className.indexOf('ck_hist_row')>=0) continue;
    var tds = tr.querySelectorAll('td');
    var o = { tds: [] };
    for (var j=0;j<tds.length;j++){
      var td = tds[j];
      var rr = td.getBoundingClientRect();
      o.tds.push({ j:j, w: Math.round(rr.width), x: Math.round(rr.left),
        text: (td.textContent||'').trim().replace(/\\s+/g,' ').slice(0,80) });
    }
    var sw = tr.querySelector('input.switch');
    o.switch = sw ? sw.checked : null;
    var swBox = tr.querySelector('.switch_container');
    if (swBox) { var b = pick(swBox); o.switchBox = b; }
    var badge = tr.querySelector('.ck_badge');
    if (badge) {
      var cs = getComputedStyle(badge);
      o.badge = { cls: badge.className, color: cs.color, bg: cs.backgroundColor,
        fontSize: cs.fontSize, text: badge.textContent.trim() };
    }
    var link = tr.querySelector('.ck_link');
    if (link) { var lc = getComputedStyle(link); o.link = { color: lc.color, fontSize: lc.fontSize }; }
    var plan = tr.querySelector('.ck_plan_on,.ck_plan_off,.ck_plan_retry,.ck_plan_done');
    if (plan) { var pc = getComputedStyle(plan); o.plan = { cls: plan.className, color: pc.color, bg: pc.backgroundColor, fontSize: pc.fontSize, text: plan.textContent.trim() }; }
    out.rows.push(o);
  }
  out.docW = document.documentElement.scrollWidth;
  out.clientW = document.documentElement.clientWidth;
  out.docH = document.documentElement.scrollHeight;
  return out;
})()`;

async function main() {
  const ctx = await launch(PORT);
  const page = await openPage(ctx.browser, 'http://' + ROUTER + '/Main_Login.asp',
    { width: 1440, height: 1000, waitFor: '!!document.form' });
  const landed = await login(page);
  console.log('登录后 URL:', landed);

  await page.send('Page.navigate', { url: 'http://' + ROUTER + '/Module_checkin.asp' });
  await sleep(5000);
  await page.eval('window.scrollTo(0,0); 1');
  await sleep(600);

  const url = await page.eval('location.href');
  console.log('页面 URL:', url);
  if (String(url).indexOf('Login') >= 0) throw new Error('未登录，跳回登录页');

  // 1440 整页
  await page.send('Emulation.setDeviceMetricsOverride',
    { width: 1440, height: 2200, deviceScaleFactor: 1, mobile: false });
  await sleep(800);
  await page.shot(path.join(OUT, '01-full-1440.png'));

  const m1440 = await page.eval(MEASURE);
  console.log('skin =', m1440.skin, ' docW/clientW =', m1440.docW, m1440.clientW);

  // 任务列表区特写
  const box = await page.eval(`(function(){
    var t = document.querySelectorAll('.FormTable')[1];
    if (!t) return null;
    var r = t.getBoundingClientRect();
    return {x:r.left,y:r.top,w:r.width,h:r.height};
  })()`);
  if (box) {
    await page.send('Emulation.setDeviceMetricsOverride',
      { width: 1440, height: 1000, deviceScaleFactor: 2, mobile: false });
    await sleep(500);
    await page.eval('window.scrollTo(0,' + Math.max(0, box.y - 120) + '); 1');
    await sleep(400);
    await page.shot(path.join(OUT, '02-list.png'));
  }

  // 历史展开
  const histOk = await page.eval(`(function(){
    var rows = document.querySelectorAll('#ck_task_body tr');
    for (var i=0;i<rows.length;i++){
      var l = rows[i].querySelector('.ck_link');
      if (l && l.textContent.indexOf('历史')>=0) { l.click(); return l.textContent.trim(); }
    }
    return null;
  })()`);
  console.log('历史展开:', histOk);
  await sleep(900);
  await page.send('Emulation.setDeviceMetricsOverride',
    { width: 1440, height: 1400, deviceScaleFactor: 2, mobile: false });
  await sleep(500);
  await page.shot(path.join(OUT, '03-history-open.png'));
  const mHist = await page.eval(`(function(){
    var row = document.querySelector('#ck_task_body tr.ck_hist_row');
    if (!row) return null;
    var cs = getComputedStyle(row.querySelector('td'));
    var items = row.querySelectorAll('.ck_hist_item');
    var first = items[0] ? getComputedStyle(items[0]) : null;
    var st = row.querySelector('.ck_hist_st');
    var msg = row.querySelector('.ck_hist_msg');
    var tm = row.querySelector('.ck_hist_time');
    var rr = row.getBoundingClientRect();
    return { td_bg: cs.backgroundColor, rowH: Math.round(rr.height),
      count: items.length,
      item: first ? {color:first.color, fontSize:first.fontSize, lineHeight:first.lineHeight} : null,
      st: st ? {cls: st.className, color: getComputedStyle(st).color, text: st.textContent.trim()} : null,
      time: tm ? {color: getComputedStyle(tm).color, fontSize: getComputedStyle(tm).fontSize} : null,
      msg: msg ? {color: getComputedStyle(msg).color, fontSize: getComputedStyle(msg).fontSize} : null };
  })()`);

  // 收起历史，打开编辑器
  await page.eval(`(function(){
    var rows = document.querySelectorAll('#ck_task_body tr');
    for (var i=0;i<rows.length;i++){
      var l = rows[i].querySelector('.ck_link');
      if (l && l.textContent.indexOf('历史')>=0 && l.textContent.indexOf('收起')>=0) { l.click(); return 1; }
    }
    return 0;
  })()`);
  await sleep(300);
  const editOk = await page.eval(`(function(){
    var rows = document.querySelectorAll('#ck_task_body tr');
    for (var i=0;i<rows.length;i++){
      var l = rows[i].querySelector('.ck_link');
      if (l && l.textContent.trim()==='编辑') { l.click(); return 1; }
    }
    return 0;
  })()`);
  console.log('打开编辑器:', editOk);
  await sleep(700);
  await page.send('Emulation.setDeviceMetricsOverride',
    { width: 1440, height: 2400, deviceScaleFactor: 1, mobile: false });
  await sleep(600);
  const edBox = await page.eval(`(function(){
    var e = document.getElementById('ck_editor');
    var r = e.getBoundingClientRect();
    return {y: r.top, h: r.height, display: getComputedStyle(e).display};
  })()`);
  console.log('编辑器:', JSON.stringify(edBox));
  await page.eval('window.scrollTo(0,' + Math.max(0, edBox.y - 80) + '); 1');
  await sleep(400);
  await page.shot(path.join(OUT, '04-editor.png'));

  const mEdit = await page.eval(`(function(){
    var e = document.getElementById('ck_editor');
    var cs = getComputedStyle(e);
    var fields = e.querySelectorAll('.ck_field');
    var out = { bg: cs.backgroundColor, border: cs.borderTopWidth+' '+cs.borderTopColor,
      radius: cs.borderRadius, pad: cs.padding, fieldCount: fields.length, groups: [] };
    for (var i=0;i<fields.length;i++){
      var f = fields[i];
      if (f.offsetParent === null) continue;
      var lab = f.querySelector('label');
      var inp = f.querySelector('input,select,textarea');
      var r = f.getBoundingClientRect();
      out.groups.push({ label: lab?lab.textContent.trim().slice(0,30):'', y: Math.round(r.top), h: Math.round(r.height),
        inpW: inp?Math.round(inp.getBoundingClientRect().width):0,
        labColor: lab?getComputedStyle(lab).color:'', labSize: lab?getComputedStyle(lab).fontSize:'',
        inputBg: inp?getComputedStyle(inp).backgroundColor:'', inputColor: inp?getComputedStyle(inp).color:'' });
    }
    // 组间距：相邻组的垂直间隙
    out.gaps = [];
    for (var k=1;k<out.groups.length;k++){
      var prev = out.groups[k-1], cur = out.groups[k];
      if (cur.y > prev.y) out.gaps.push({from:prev.label, to:cur.label, gap: cur.y - (prev.y + prev.h)});
    }
    var rt = document.getElementById('ck_router_time');
    if (rt) out.routerTime = { text: rt.textContent.trim(), color: getComputedStyle(rt).color, fontSize: getComputedStyle(rt).fontSize };
    var hint = e.querySelector('.ck_hint');
    if (hint) out.hint = { color: getComputedStyle(hint).color, fontSize: getComputedStyle(hint).fontSize };
    return out;
  })()`);

  // 1024 整页（收编辑器前先量一次）
  await page.send('Emulation.setDeviceMetricsOverride',
    { width: 1024, height: 1600, deviceScaleFactor: 1, mobile: false });
  await sleep(800);
  await page.eval('window.scrollTo(0,0); 1');
  await sleep(400);
  await page.shot(path.join(OUT, '05-full-1024.png'));
  const m1024 = await page.eval(MEASURE);
  console.log('1024: docW/clientW =', m1024.docW, m1024.clientW);

  // 日志弹层
  await page.send('Emulation.setDeviceMetricsOverride',
    { width: 1440, height: 1000, deviceScaleFactor: 1, mobile: false });
  await sleep(500);
  const logOk = await page.eval(`(function(){
    var a = document.querySelector('a[onclick*="get_log"]');
    if (a) { a.click(); return 1; }
    return 0;
  })()`);
  await sleep(2500);
  await page.shot(path.join(OUT, '06-log-layer.png'));
  const mLog = await page.eval(`(function(){
    var bar = document.getElementById('loadingBarBlock');
    var bg = document.querySelector('.popup_bar_bg_ks');
    var ta = document.getElementById('log_content');
    if (!bar) return null;
    var r = bar.getBoundingClientRect();
    var cs = getComputedStyle(bar);
    var vis = bg ? getComputedStyle(bg).visibility : null;
    return { visible: vis, w: Math.round(r.width), h: Math.round(r.height),
      x: Math.round(r.left), y: Math.round(r.top),
      bg: cs.backgroundColor, title: (document.getElementById('loading_block_title')||{}).textContent,
      titleColor: document.getElementById('loading_block_title')?getComputedStyle(document.getElementById('loading_block_title')).color:null,
      taColor: ta?getComputedStyle(ta).color:null, taBg: ta?getComputedStyle(ta).backgroundColor:null,
      taFont: ta?getComputedStyle(ta).fontSize:null,
      overlayBg: bg?getComputedStyle(bg).backgroundColor:null };
  })()`);

  // 关掉弹层
  await page.eval(`(function(){ var b=document.getElementById('ok_button'); if(b) b.click(); return 1; })()`);
  await sleep(600);

  // 四套 skin 实际渲染对比（通过改 #app[skin]，等价于固件 set_skin 的行为）
  const skins = {};
  for (const sk of ['ASUSWRT', 'ROG', 'TUF', 'TS']) {
    await page.eval('document.getElementById("app").setAttribute("skin",' + JSON.stringify(sk) + ');1');
    await sleep(400);
    await page.send('Emulation.setDeviceMetricsOverride',
      { width: 1440, height: 1100, deviceScaleFactor: 1, mobile: false });
    await sleep(500);
    await page.eval('window.scrollTo(0,0); 1');
    await sleep(300);
    await page.shot(path.join(OUT, '07-skin-' + sk + '.png'));
    skins[sk] = await page.eval(MEASURE);
  }

  fs.writeFileSync(path.join(OUT, 'measure.json'), JSON.stringify(
    { at: new Date().toISOString(), url, m1440, m1024, mHist, mEdit, mLog, skins }, null, 2));

  console.log('编辑器组数:', mEdit.groups.length, ' 历史:', mHist ? mHist.count : null);
  console.log('console errors:', JSON.stringify(page.errors.slice(0, 8)));
  await page.close();
  await ctx.close();
}

main().catch((e) => { console.error('FAIL:', e.message); process.exit(1); });
