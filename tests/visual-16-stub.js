#!/usr/bin/env node
/* 美术总监 · 本地桩渲染（真固件 CSS + 真 ASP，仅数据为桩）：多任务/长 URL/停用态/空态 */
const fs = require('fs');
const path = require('path');
const { launch, openPage, sleep } = require('../shared/cdp.js');

const OUT = '<项目根目录>/docs/shots/1.6-visual';
const URL = 'file:///tmp/ck16/build/index.html';
const PORT = Number(process.env.CDP_PORT || 9534);

(async () => {
  const ctx = await launch(PORT);
  const page = await openPage(ctx.browser, URL, {
    width: 1440, height: 1200,
    waitFor: 'window.tasks && window.tasks.length === 3',
  });
  await sleep(600);

  // 长 URL 与停用任务铺开：改数据再渲染（只改数据，不改样式）
  await page.eval(`(function(){
    tasks[0].url = 'https://www.smzdm.com/checkin/api/v1/daily?from=router&sign=8f2c1a9b7e&ts=1765300000';
    tasks[1].url = 'https://copilot.tencent.com/api/user/signin/daily?channel=router&ver=1.6.0';
    render_tasks();
    var t=document.querySelectorAll('.FormTable')[1];
    window.scrollTo(0, t.getBoundingClientRect().top + window.pageYOffset - 70);
    return 1;
  })()`);
  await sleep(400);
  await page.send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1000, deviceScaleFactor: 2, mobile: false });
  await sleep(400);
  await page.shot(path.join(OUT, '11-list-3tasks-1440.png'));

  const metrics = await page.eval(`(function(){
    var rows = document.querySelectorAll('#ck_task_body tr:not(.ck_hist_row)');
    var out = [];
    for (var i=0;i<rows.length;i++){
      var tds = rows[i].querySelectorAll('td');
      var o = { h: Math.round(rows[i].getBoundingClientRect().height), cells: [] };
      for (var j=0;j<tds.length;j++){
        var r = tds[j].getBoundingClientRect();
        o.cells.push({ w: Math.round(r.width), h: Math.round(r.height), txt: (tds[j].textContent||'').trim().replace(/\\s+/g,' ').slice(0,70) });
      }
      out.push(o);
    }
    var t = document.querySelector('.ck_table');
    return { tableW: Math.round(t.getBoundingClientRect().width), rows: out };
  })()`);

  // 空态
  await page.eval(`(function(){ window.__b = tasks; tasks = []; results = {}; render_tasks();
    var t=document.querySelector('.ck_table'); window.scrollTo(0, t.getBoundingClientRect().top + window.pageYOffset - 100); return 1; })()`);
  await sleep(400);
  await page.shot(path.join(OUT, '12-empty-1440.png'));
  await page.eval('tasks = window.__b; render_tasks(); 1');
  await sleep(300);

  // 1024
  await page.send('Emulation.setDeviceMetricsOverride', { width: 1024, height: 1000, deviceScaleFactor: 2, mobile: false });
  await sleep(500);
  await page.eval(`(function(){ var t=document.querySelectorAll('.FormTable')[1]; window.scrollTo(0, t.getBoundingClientRect().top + window.pageYOffset - 70); return 1; })()`);
  await sleep(300);
  await page.shot(path.join(OUT, '13-list-3tasks-1024.png'));
  const m1024 = await page.eval(`(function(){ return { docW: document.documentElement.scrollWidth, clientW: document.documentElement.clientWidth,
    tableW: Math.round(document.querySelector('.ck_table').getBoundingClientRect().width) }; })()`);

  // 编辑器完整态（含周多选，切到 weekly）
  await page.eval(`(function(){
    var rows=document.querySelectorAll('#ck_task_body tr');
    var l=rows[0].querySelector('.ck_link'); l.click(); return 1;
  })()`);
  await sleep(600);
  await page.eval(`(function(){ document.getElementById('ck_freq').value='weekly'; sync_freq_fields(); return 1; })()`);
  await sleep(400);
  await page.eval(`(function(){ var e=document.getElementById('ck_editor'); window.scrollTo(0, e.getBoundingClientRect().top + window.pageYOffset - 80); return 1; })()`);
  await sleep(300);
  await page.send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1400, deviceScaleFactor: 2, mobile: false });
  await sleep(400);
  await page.shot(path.join(OUT, '14-editor-weekly.png'));

  const edGeo = await page.eval(`(function(){
    var e=document.getElementById('ck_editor');
    var kids=[]; 
    for (var i=0;i<e.children.length;i++){
      var c=e.children[i];
      if (c.offsetParent===null) continue;
      var r=c.getBoundingClientRect();
      kids.push({ cls: c.className, y: Math.round(r.top), h: Math.round(r.height), x: Math.round(r.left), w: Math.round(r.width) });
    }
    return kids;
  })()`);

  console.log(JSON.stringify({ metrics, m1024, edGeo }, null, 1));
  await page.close();
  await ctx.close();
})().catch(e => { console.error('FAIL:', e.message); process.exit(1); });
