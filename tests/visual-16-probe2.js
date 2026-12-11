#!/usr/bin/env node
/* 美术总监 · 1.6 视觉验收 · 第二轮（补拍 + 精确取色 + 有效底色合成）
 * 依赖团队共享 shared/cdp.js；不另写驱动层。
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

const PORT = Number(process.env.CDP_PORT || 9532);
if (!PASS) { console.error('缺少 RPASS'); process.exit(2); }
fs.mkdirSync(OUT, { recursive: true });

/* 有效底色：自下而上合成 rgba，直到遇到不透明层 */
const PROBE = `(function(sel){
  function parse(c){
    var m=String(c).match(/rgba?\\(([^)]+)\\)/);
    if(!m) return null;
    var p=m[1].split(',').map(function(x){return parseFloat(x)});
    return {r:p[0],g:p[1],b:p[2],a:p.length>3?p[3]:1};
  }
  function eff(el){
    var stack=[];
    var n=el;
    while(n && n.nodeType===1){
      var c=parse(getComputedStyle(n).backgroundColor);
      if(c && c.a>0){ stack.push(c); if(c.a>=0.999) break; }
      n=n.parentElement;
    }
    var base={r:33,g:51,b:62,a:1}; // body 底色兜底
    var out=base;
    for(var i=stack.length-1;i>=0;i--){
      var c=stack[i];
      out={ r: c.r*c.a + out.r*(1-c.a), g: c.g*c.a + out.g*(1-c.a), b: c.b*c.a + out.b*(1-c.a), a:1 };
    }
    return 'rgb('+Math.round(out.r)+','+Math.round(out.g)+','+Math.round(out.b)+')';
  }
  var nodes=document.querySelectorAll(sel);
  var res=[];
  for(var i=0;i<nodes.length;i++){
    var el=nodes[i];
    if(el.offsetParent===null && el.tagName!=='BODY') continue;
    var cs=getComputedStyle(el);
    var r=el.getBoundingClientRect();
    res.push({ sel: sel, i:i, cls: el.className||'', tag: el.tagName.toLowerCase(),
      text:(el.textContent||'').trim().replace(/\\s+/g,' ').slice(0,50),
      color: cs.color, ownBg: cs.backgroundColor, effBg: eff(el),
      fontSize: cs.fontSize, fontWeight: cs.fontWeight, lineHeight: cs.lineHeight,
      textAlign: cs.textAlign, pad: cs.padding, border: cs.borderTopWidth+' '+cs.borderTopColor,
      w: Math.round(r.width*10)/10, h: Math.round(r.height*10)/10 });
  }
  return res;
})`;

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
  if (String(url).indexOf('Main_Login') >= 0) throw new Error('登录失败');
  return url;
}

async function main() {
  const ctx = await launch(PORT);
  const page = await openPage(ctx.browser, 'http://' + ROUTER + '/Main_Login.asp',
    { width: 1440, height: 1000, waitFor: '!!document.form' });
  await login(page);
  await page.send('Page.navigate', { url: 'http://' + ROUTER + '/Module_checkin.asp' });
  await sleep(5500);

  /* ---------- 1. 历史展开：点徽章（真实入口） ---------- */
  await page.send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1600, deviceScaleFactor: 2, mobile: false });
  await sleep(400);
  const clicked = await page.eval(`(function(){
    var b=document.querySelector('#ck_task_body .ck_badge');
    if(!b) return 0; b.click(); return 1;
  })()`);
  await sleep(800);
  const hist = await page.eval(`(function(){
    var row=document.querySelector('#ck_task_body tr.ck_hist_row');
    if(!row) return {open:false};
    var td=row.querySelector('td'), cs=getComputedStyle(td);
    var items=row.querySelectorAll('.ck_hist_item');
    var st=row.querySelector('.ck_hist_st'), tm=row.querySelector('.ck_hist_time'), msg=row.querySelector('.ck_hist_msg');
    var head=row.querySelector('.ck_hist_head');
    function g(el){ if(!el) return null; var c=getComputedStyle(el); return {color:c.color, fontSize:c.fontSize, lineHeight:c.lineHeight, bg:c.backgroundColor, text:el.textContent.trim().slice(0,40)}; }
    return {open:true, count:items.length, td:g(td), head:g(head), st:g(st), tm:g(tm), msg:g(msg),
      rowH: Math.round(row.getBoundingClientRect().height)};
  })()`);
  console.log('历史:', JSON.stringify(hist));
  await page.eval(`(function(){ var r=document.querySelector('#ck_task_body tr.ck_hist_row'); if(r){ var t=document.querySelector('.FormTable'); window.scrollTo(0, t.getBoundingClientRect().top + window.pageYOffset - 60);} return 1; })()`);
  await sleep(500);
  await page.shot(path.join(OUT, '03-history-open.png'));

  /* ---------- 2. 收起历史 → 精确取色（含有效底色） ---------- */
  await page.eval(`(function(){ var b=document.querySelector('#ck_task_body .ck_badge'); if(b) b.click(); return 1; })()`);
  await sleep(500);

  const SELS = ['.ck_table thead th', '.ck_table td', '.ck_table td span.ck_badge', '.ck_link',
    '.ck_url', '.ck_plan_on', '.ck_plan_off', '.ck_plan_retry', '.ck_plan_done',
    '.ck_empty', '.ck_hint', '.ck_field label', '.ck_field input', '.ck_field select', '.ck_field textarea',
    '.ck_btn', '.ck_btn_primary', '.FormTable th', '.FormTable thead td', '.formfonttitle',
    '#checkin_status', '.SimpleNote li', '#ck_editor h3', '.ck_week_box label'];
  const probes = {};
  for (const s of SELS) {
    try { probes[s] = await page.eval(PROBE + '(' + JSON.stringify(s) + ')'); } catch (e) { probes[s] = 'ERR ' + e.message; }
  }

  /* ---------- 3. 列表区 1440 / 1024 ---------- */
  await page.send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1000, deviceScaleFactor: 2, mobile: false });
  await sleep(500);
  await page.eval(`(function(){ var t=document.querySelectorAll('.FormTable')[1]; window.scrollTo(0, t.getBoundingClientRect().top + window.pageYOffset - 90); return 1; })()`);
  await sleep(400);
  await page.shot(path.join(OUT, '02-list.png'));

  /* ---------- 4. 空态（真实代码路径：清空数据层后重渲染） ---------- */
  const empty = await page.eval(`(function(){
    window.__backup = window.tasks;
    window.tasks = [];
    window.results = {};
    render_tasks();
    var t=document.querySelector('.ck_table');
    window.scrollTo(0, t.getBoundingClientRect().top + window.pageYOffset - 120);
    return { text: document.querySelector('#ck_task_body').textContent.trim(), h: Math.round(t.getBoundingClientRect().height) };
  })()`);
  await sleep(500);
  await page.shot(path.join(OUT, '08-empty-state.png'));
  await page.eval('window.tasks = window.__backup; render_tasks(); 1');
  await sleep(400);
  console.log('空态:', JSON.stringify(empty));

  /* ---------- 5. 1024 列表 ---------- */
  await page.send('Emulation.setDeviceMetricsOverride', { width: 1024, height: 1200, deviceScaleFactor: 2, mobile: false });
  await sleep(600);
  await page.eval(`(function(){ var t=document.querySelectorAll('.FormTable')[1]; window.scrollTo(0, t.getBoundingClientRect().top + window.pageYOffset - 90); return 1; })()`);
  await sleep(400);
  await page.shot(path.join(OUT, '05b-list-1024.png'));
  const w1024 = await page.eval(`(function(){
    var t=document.querySelector('.ck_table');
    var r=t.getBoundingClientRect();
    return { tableW: Math.round(r.width), docW: document.documentElement.scrollWidth,
      clientW: document.documentElement.clientWidth,
      titleW: document.getElementById('FormTitle').getBoundingClientRect().width,
      hasHScroll: document.documentElement.scrollWidth > document.documentElement.clientWidth,
      tds: Array.prototype.map.call(document.querySelectorAll('#ck_task_body tr:not(.ck_hist_row) td'), function(td){return Math.round(td.getBoundingClientRect().width);}) };
  })()`);
  console.log('1024:', JSON.stringify(w1024));

  /* ---------- 6. 四套 skin 整页 ---------- */
  await page.send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1500, deviceScaleFactor: 1, mobile: false });
  await sleep(400);
  const skinProbe = {};
  for (const sk of ['ASUSWRT', 'ROG', 'TUF', 'TS']) {
    await page.eval('document.getElementById("app").setAttribute("skin",' + JSON.stringify(sk) + ');1');
    await sleep(500);
    await page.eval('window.scrollTo(0,0); 1');
    await sleep(300);
    await page.shot(path.join(OUT, '07-skin-' + sk + '.png'));
    skinProbe[sk] = await page.eval(`(function(){
      function g(sel){ var el=document.querySelector(sel); if(!el) return null; var c=getComputedStyle(el); return {color:c.color, bg:c.backgroundColor}; }
      return { link: g('#ck_task_body .ck_link'), linkDanger: g('.ck_link_danger'),
        badge: g('.ck_badge'), status: g('#checkin_status'), btnPrimary: g('.ck_btn_primary') };
    })()`);
  }
  console.log('skins:', JSON.stringify(skinProbe, null, 1));

  /* ---------- 7. 焦点可见性（真实 Tab 键） ---------- */
  await page.eval('document.getElementById("app").setAttribute("skin","ASUSWRT");1');
  await page.send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1000, deviceScaleFactor: 2, mobile: false });
  await sleep(400);
  await page.eval(`(function(){ var b=document.querySelector('#ck_task_body .ck_link'); if(b){ b.focus(); } return 1; })()`);
  await sleep(300);
  const focus = await page.eval(`(function(){
    var el=document.activeElement; if(!el) return null;
    var c=getComputedStyle(el);
    return { tag: el.tagName, text: (el.textContent||'').trim(), outline: c.outline, outlineColor: c.outlineColor,
      outlineWidth: c.outlineWidth, outlineOffset: c.outlineOffset, boxShadow: c.boxShadow };
  })()`);
  console.log('焦点:', JSON.stringify(focus));

  fs.writeFileSync(path.join(OUT, 'probe2.json'), JSON.stringify(
    { at: new Date().toISOString(), hist, probes, w1024, skinProbe, focus, empty }, null, 2));
  console.log('errors:', page.errors.filter(e => e.kind !== 'log.violation').slice(0, 5).map(e => e.text.slice(0, 90)));
  await page.close();
  await ctx.close();
}
main().catch(e => { console.error('FAIL:', e.message); process.exit(1); });
