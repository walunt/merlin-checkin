#!/usr/bin/env node
/* 美术总监 · 第三轮：表头/徽章的真实渲染取色 + CSS 命中规则 + 对比度批量审计 */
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

const PORT = Number(process.env.CDP_PORT || 9533);
if (!PASS) { console.error('缺少 RPASS'); process.exit(2); }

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
}

async function main() {
  const ctx = await launch(PORT);
  const page = await openPage(ctx.browser, 'http://' + ROUTER + '/Main_Login.asp',
    { width: 1440, height: 1000, waitFor: '!!document.form' });
  await login(page);
  await page.send('Page.navigate', { url: 'http://' + ROUTER + '/Module_checkin.asp' });
  await sleep(5500);

  await page.send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1000, deviceScaleFactor: 1, mobile: false });
  await sleep(400);
  await page.eval(`(function(){ var t=document.querySelectorAll('.FormTable')[1]; window.scrollTo(0, t.getBoundingClientRect().top + window.pageYOffset - 80); return 1; })()`);
  await sleep(500);

  /* 表头 / 徽章 / 链接 的 CSS 命中链 */
  const dom = await page.send('DOM.getDocument', { depth: -1 });
  const q = async (sel) => (await page.send('DOM.querySelector', { nodeId: dom.root.nodeId, selector: sel })).nodeId;
  const matched = {};
  for (const sel of ['.ck_table thead th', '.ck_table td span.ck_badge', '.ck_link', '.ck_hint', '#checkin_status']) {
    const nodeId = await q(sel);
    if (!nodeId) { matched[sel] = 'no node'; continue; }
    try {
      const m = await page.send('CSS.getMatchedStylesForNode', { nodeId });
      matched[sel] = (m.matchedCSSRules || []).map(r => ({
        sel: r.rule.selectorList.text.slice(0, 120),
        origin: r.rule.origin,
        props: (r.rule.style.cssProperties || []).filter(p => ['color', 'background-color', 'font-size', 'text-align'].indexOf(p.name) >= 0).map(p => p.name + ':' + p.value).join('; ').slice(0, 120),
      })).filter(x => x.props);
    } catch (e) { matched[sel] = 'ERR ' + e.message; }
  }

  /* 精确裁图表头与任务行，看真实像素 */
  const headBox = await page.eval(`(function(){
    var t=document.querySelector('.ck_table thead tr'); var r=t.getBoundingClientRect();
    return {x:r.left,y:r.top,w:r.width,h:r.height};
  })()`);
  const rowBox = await page.eval(`(function(){
    var t=document.querySelector('#ck_task_body tr'); var r=t.getBoundingClientRect();
    return {x:r.left,y:r.top,w:r.width,h:r.height};
  })()`);
  const shot = async (name, box, scale) => {
    const r = await page.send('Page.captureScreenshot', {
      format: 'png', clip: { x: box.x, y: box.y, width: box.w, height: box.h, scale: scale || 2 },
    });
    fs.writeFileSync(path.join(OUT, name), Buffer.from(r.data, 'base64'));
  };
  await shot('09-table-head-zoom.png', headBox, 2);
  await shot('10-task-row-zoom.png', rowBox, 2);

  /* 用 canvas 采样像素：取表头文字区域里最亮的像素（文字色） */
  const pixel = await page.eval(`(function(){
    var th=document.querySelector('.ck_table thead th');
    var r=th.getBoundingClientRect();
    return { thColor: getComputedStyle(th).color, fill: getComputedStyle(th).webkitTextFillColor,
      thFont: getComputedStyle(th).fontSize, thAlign: getComputedStyle(th).textAlign,
      badgeColor: getComputedStyle(document.querySelector('.ck_badge')).color,
      badgeWebkitFill: getComputedStyle(document.querySelector('.ck_badge')).webkitTextFillColor,
      linkColor: getComputedStyle(document.querySelector('.ck_link')).color,
      linkDangerColor: getComputedStyle(document.querySelector('.ck_link_danger')).color };
  })()`);

  /* 编辑器：组结构 + 6 组调度控件的间距 */
  await page.eval(`(function(){
    var l=document.querySelector('#ck_task_body .ck_link'); l.click(); return 1;
  })()`);
  await sleep(800);
  const ed = await page.eval(`(function(){
    var e=document.getElementById('ck_editor');
    var r=e.getBoundingClientRect();
    var rows=e.querySelectorAll('.ck_row2'), fields=e.querySelectorAll('.ck_field');
    function box(el){var b=el.getBoundingClientRect();return {y:Math.round(b.top),h:Math.round(b.height),x:Math.round(b.left),w:Math.round(b.width)};}
    var out={ editor: box(e), rows: [], fields: [], titles: [] };
    for(var i=0;i<rows.length;i++){ out.rows.push(box(rows[i])); }
    for(var j=0;j<fields.length;j++){
      if(fields[j].offsetParent===null) continue;
      var lab=fields[j].querySelector('label');
      out.fields.push({label: lab?lab.textContent.trim().slice(0,24):'', ...box(fields[j])});
    }
    var h3=e.querySelector('h3');
    out.title = { text: h3.textContent.trim(), color: getComputedStyle(h3).color, size: getComputedStyle(h3).fontSize };
    out.bgEff = getComputedStyle(e).backgroundColor;
    return out;
  })()`);

  fs.writeFileSync(path.join(OUT, 'probe3.json'), JSON.stringify({ matched, pixel, ed }, null, 2));
  console.log(JSON.stringify({ pixel, matched }, null, 1));
  await page.close();
  await ctx.close();
}
main().catch(e => { console.error('FAIL:', e.message); process.exit(1); });
