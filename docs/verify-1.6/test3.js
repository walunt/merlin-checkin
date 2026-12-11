const { launch, openPage, sleep } = require('../../shared/cdp.js');
const URL = 'file:///tmp/ck16/build/index.html';
const R = [];
const check = (n, ok, d) => R.push({ n, ok: !!ok, d: d === undefined ? '' : String(d) });
const HARNESS_NOISE = /Unexpected token|Unexpected identifier|httpApi is not defined|ERR_FILE_NOT_FOUND/;

(async () => {
  const ctx = await launch(9413);
  const page = await openPage(ctx.browser, URL, { width: 1280, height: 1100,
    waitFor: 'window.tasks && window.tasks.length === 3' });
  await sleep(350);

  /* ---------- A. 列表结构 ---------- */
  const a = await page.eval(`(function(){
    var rows = document.querySelectorAll('#ck_task_body tr:not(.ck_hist_row)');
    var ths = document.querySelectorAll('.ck_table thead th');
    var map = {};
    for (var i = 0; i < rows.length; i++) {
      var tds = rows[i].querySelectorAll('td');
      var sw = tds[2].querySelector('input.switch');
      map[window.tasks[i].id] = { task: tds[0].textContent, next: tds[3].textContent,
        badge: tds[4].textContent, cols: tds.length, sw: sw ? (sw.checked ? 'on' : 'off') : 'none' };
    }
    return { rowCount: rows.length, thCount: ths.length,
      ths: Array.prototype.map.call(ths, function(t){return t.textContent;}),
      histRows: document.querySelectorAll('#ck_task_body tr.ck_hist_row').length, map: map };
  })()`);
  check('表头 6 列', a.thCount === 6, JSON.stringify(a.ths));
  check('任务行 3 行 + 3 个隐藏历史行', a.rowCount === 3 && a.histRows === 3, a.rowCount + '/' + a.histRows);
  check('每行 6 个单元格', a.map.smzdm.cols === 6, a.map.smzdm.cols);
  check('smzdm 08:00（独立）', a.map.smzdm.task.indexOf('08:00（独立）') >= 0, a.map.smzdm.task);
  check('smzdm 每周一、四', a.map.smzdm.task.indexOf('每周一、四') >= 0, a.map.smzdm.task);
  check('workbuddy 09:15（全局）', a.map.workbuddy.task.indexOf('09:15（全局）') >= 0, a.map.workbuddy.task);
  check('workbuddy 每天', a.map.workbuddy.task.indexOf('每天') >= 0, a.map.workbuddy.task);
  check('smzdm 下次执行 12-10 08:00', a.map.smzdm.next.indexOf('12-10 08:00') >= 0, a.map.smzdm.next);
  check('smzdm 今日已完成标记', a.map.smzdm.next.indexOf('今日已完成') >= 0, a.map.smzdm.next);
  check('workbuddy 显示待重试时刻', a.map.workbuddy.next.indexOf('重试 12-09 20:31') >= 0, a.map.workbuddy.next);
  check('github 已停用', a.map.github.next.indexOf('已停用') >= 0, a.map.github.next);
  check('状态列开关与 enable 一致', a.map.smzdm.sw === 'on' && a.map.github.sw === 'off', a.map.smzdm.sw + '/' + a.map.github.sw);

  const b = await page.eval(`(function(){
    return { rt: E('ck_router_time').textContent,
      th: document.querySelector('.FormTable th[title*="未单独设置执行时刻"]').textContent,
      scriptOpt: document.querySelectorAll('#ck_type option[value="script"]').length,
      scriptBlock: document.querySelectorAll('#ck_script_fields').length,
      paramsInp: window.params_inp.join(','), paramsChk: window.params_chk.join(','),
      domChk: ['checkin_enable','checkin_run_on_boot'].every(function(id){return !!E(id);}),
      domInp: ['checkin_time','checkin_token'].every(function(id){return !!E(id);}) };
  })()`);
  check('路由器当前时间已显示', b.rt.indexOf('2026-12-09 20:21:07') >= 0, b.rt);
  check('全局时刻文案=默认执行时刻', b.th.indexOf('默认执行时刻') >= 0, b.th);
  check('script 选项已移除', b.scriptOpt === 0, b.scriptOpt);
  check('ck_script_fields 已移除', b.scriptBlock === 0, b.scriptBlock);
  check('params_inp = checkin_time,checkin_token', b.paramsInp === 'checkin_time,checkin_token', b.paramsInp);
  check('params_inp / params_chk 全部对应真实 DOM', b.domInp === true && b.domChk === true, 'inp/ chk');
  await page.shot('/tmp/ck16/10-list.png');

  /* ---------- B. 历史展开 ---------- */
  const h = await page.eval(`(function(){
    toggle_hist(0);
    var row = E('ck_hist_0');
    var items = row.querySelectorAll('.ck_hist_item');
    var first = items.length ? items[0].textContent : '';
    var out = { visible: row.style.display !== 'none', items: items.length, first: first };
    toggle_hist(0); out.hidden = E('ck_hist_0').style.display === 'none';
    return out;
  })()`);
  check('历史可展开', h.visible === true, h.visible);
  check('12 条记录只显示最近 10 条', h.items === 10, h.items);
  check('最早一条为 11-03', h.first.indexOf('2026-11-03') >= 0, h.first);
  check('历史可收起', h.hidden === true, h.hidden);
  await page.eval('toggle_hist(0)');
  await page.shot('/tmp/ck16/11-history.png');
  await page.eval('toggle_hist(0)');

  /* ---------- C. 编辑器回填 ---------- */
  const c = await page.eval(`(function(){
    show_editor('smzdm');
    var r = { time: E('ck_time').value, freq: E('ck_freq').value,
      weekShown: E('ck_week_fields').style.display, intervalShown: E('ck_interval_fields').style.display,
      wd: [1,2,3,4,5,6,7].map(function(i){return E('ck_wd_'+i).checked;}),
      rt: E('ck_retry_times').value, ri: E('ck_retry_interval').value,
      ch: E('ck_catchup_hours').value, iv: E('ck_interval_days').value };
    show_editor('workbuddy');
    r.wb = { freq: E('ck_freq').value, weekShown: E('ck_week_fields').style.display,
      rt: E('ck_retry_times').value, ri: E('ck_retry_interval').value,
      ch: E('ck_catchup_hours').value, time: E('ck_time').value };
    window.tasks.push({ id: 'legacy', name: '老脚本任务', enable: true, type: 'script',
      script: '/tmp/x.sh', cookie: '', timeout: 20 });
    show_editor('legacy');
    r.legacy = { type: E('ck_type').value, note: E('ck_note').textContent };
    cancel_editor();
    window.tasks.pop();
    return r;
  })()`);
  check('回填 time=08:00', c.time === '08:00', c.time);
  check('回填 freq=weekly 且周框可见', c.freq === 'weekly' && c.weekShown === 'block' && c.intervalShown === 'none', c.freq);
  check('周勾选回填 1/4', JSON.stringify(c.wd) === JSON.stringify([true, false, false, true, false, false, false]), JSON.stringify(c.wd));
  check('回填重试 3/10/24', c.rt === '3' && c.ri === '10' && c.ch === '24', [c.rt, c.ri, c.ch].join('/'));
  check('老任务缺字段 → 输入框留空、freq=daily', c.wb.freq === 'daily' && c.wb.rt === '' && c.wb.ri === '' && c.wb.ch === '' && c.wb.time === '' && c.wb.weekShown === 'none', JSON.stringify(c.wb));
  check('script 老任务回落 http 并提示', c.legacy.type === 'http' && c.legacy.note.indexOf('已切到 http') >= 0, JSON.stringify(c.legacy));
  await page.eval("show_editor('smzdm')");
  await page.shot('/tmp/ck16/12-editor.png');

  /* ---------- D. 校验 ---------- */
  const v = await page.eval(`(function(){
    var out = {};
    var before = JSON.stringify(window.tasks[0]);
    function t(setup) {
      show_editor('smzdm'); setup(); apply_editor();
      return { note: E('ck_note').textContent, same: JSON.stringify(window.tasks[0]) === before,
               closed: E('ck_editor').style.display };
    }
    out.t1 = t(function(){ E('ck_time').value = '25:00'; });
    out.t2 = t(function(){ E('ck_time').value = '8:0'; });
    out.t3 = t(function(){ E('ck_freq').value = 'weekly'; for (var i=1;i<=7;i++) E('ck_wd_'+i).checked=false; });
    out.t4 = t(function(){ E('ck_freq').value = 'interval'; E('ck_interval_days').value='31'; });
    out.t5 = t(function(){ E('ck_retry_times').value='6'; });
    out.t6 = t(function(){ E('ck_catchup_hours').value='25'; });
    out.t7 = t(function(){ E('ck_retry_interval').value='0'; });
    return out;
  })()`);
  const cases = [
    ['t1', '25:00 被拒并提示格式', '时刻格式'],
    ['t2', '8:0 被拒（分钟两位）', '时刻格式'],
    ['t3', 'weekly 未选日被拒', '至少要选一天'],
    ['t4', '间隔 31 被拒', '1~30'],
    ['t5', '重试 6 被拒', '0~5'],
    ['t6', '补跑 25 被拒', '0~24'],
    ['t7', '重试间隔 0 被拒', '1~120']
  ];
  cases.forEach(function (c) {
    check(c[1], v[c[0]].note.indexOf(c[2]) >= 0 && v[c[0]].same === true && v[c[0]].closed === 'block',
      v[c[0]].note + ' / 任务未变=' + v[c[0]].same);
  });

  /* ---------- E. 合法保存 ---------- */
  const ok = await page.eval(`(function(){
    show_editor('smzdm');
    E('ck_time').value='8:00'; E('ck_freq').value='interval'; E('ck_interval_days').value='3';
    E('ck_retry_times').value='0'; E('ck_retry_interval').value=''; E('ck_catchup_hours').value='0';
    apply_editor();
    var t = window.tasks[0];
    return { time:t.time, freq:t.freq, iv:t.interval_days, rt:t.retry_times, ri:t.retry_interval,
      ch:t.catchup_hours, wd:t.weekdays, closed:E('ck_editor').style.display,
      second:(E('ck_rt'+'') ? 1 : 0), row2: document.querySelectorAll('#ck_task_body tr:not(.ck_hist_row)')[0].textContent };
  })()`);
  check('8:00 归一化为 08:00', ok.time === '08:00', ok.time);
  check('freq=interval / interval_days=3', ok.freq === 'interval' && ok.iv === 3, ok.freq + '/' + ok.iv);
  check('retry_times 显式 0 保留', ok.rt === 0, ok.rt);
  check('retry_interval 留空 → 字段不存在', ok.ri === undefined, String(ok.ri));
  check('catchup_hours 显式 0 保留', ok.ch === 0, ok.ch);
  check('切到 interval 后无 weekdays 残留', ok.wd === undefined, String(ok.wd));
  check('保存后关闭编辑器', ok.closed === 'none', ok.closed);
  check('列表第二行刷新为 每3天', ok.row2.indexOf('每3天') >= 0, ok.row2);

  /* ---------- F. save() 载荷 ---------- */
  const d = await page.eval(`(function(){
    window.__LAST_POST = null; window.save(function(){});
    var f = window.__LAST_POST ? window.__LAST_POST.fields : null;
    if (!f) return { err: 'no post' };
    var t = JSON.parse(f['checkin_task_smzdm']);
    return { hasTimeout: Object.prototype.hasOwnProperty.call(f,'checkin_timeout'),
      tm: f['checkin_time'], tok: f['checkin_token'], ids: f['checkin_task_ids'],
      task: t, hasScript: Object.prototype.hasOwnProperty.call(t,'script'),
      keys: Object.keys(f).sort() };
  })()`);
  check('保存请求已发出', !!d.task, JSON.stringify(d).slice(0, 100));
  check('载荷不含 checkin_timeout', d.hasTimeout === false, d.hasTimeout);
  check('载荷含 checkin_time=09:15 / token', d.tm === '09:15' && d.tok === 'tok-demo', d.tm + '/' + d.tok);
  check('任务载荷 time/freq/interval_days 正确', d.task.time === '08:00' && d.task.freq === 'interval' && d.task.interval_days === 3, JSON.stringify({t:d.task.time,f:d.task.freq,i:d.task.interval_days}));
  check('任务载荷显式 0 保留', d.task.retry_times === 0 && d.task.catchup_hours === 0, d.task.retry_times + '/' + d.task.catchup_hours);
  check('任务载荷无 script 字段', d.hasScript === false, d.hasScript);

  /* ---------- G. 新增任务默认值 ---------- */
  const na = await page.eval(`(function(){
    add_task();
    E('ck_name').value = '新站';
    E('ck_type').value = 'http'; sync_type_fields();
    E('ck_url').value = 'https://example.com/checkin';
    E('ck_time').value = ''; E('ck_freq').value = 'daily';
    E('ck_retry_times').value=''; E('ck_retry_interval').value=''; E('ck_catchup_hours').value='';
    apply_editor();
    var t = window.tasks[window.tasks.length-1];
    return { name:t.name, time:t.time, freq:t.freq, rt:t.retry_times, ch:t.catchup_hours,
      hasRt:Object.prototype.hasOwnProperty.call(t,'retry_times'), count:window.tasks.length };
  })()`);
  check('新任务默认只写 freq=daily', na.name === '新站' && na.freq === 'daily' && na.time === undefined, JSON.stringify({f:na.freq,t:na.time}));
  check('新任务不写未填的重试/补跑', na.hasRt === false && na.ch === undefined, String(na.rt));
  check('新任务进入列表', na.count === 4, na.count);

  /* ---------- H. 启停开关 ---------- */
  const sw = await page.eval(`(function(){
    var el = E('ck_en_0');
    var lab = el.parentNode;
    var before = window.tasks[0].enable;
    window.__LAST_POST = null;
    el.checked = false; el.dispatchEvent(new Event('change'));
    var f = window.__LAST_POST ? window.__LAST_POST.fields : {};
    var posted = f['checkin_task_smzdm'] ? JSON.parse(f['checkin_task_smzdm']) : null;
    return { isLabel: lab.tagName === 'LABEL' && lab.getAttribute('for') === 'ck_en_0',
      before:before, after:window.tasks[0].enable, note:E('ck_note').textContent,
      posted: posted ? posted.enable : null, checked:E('ck_en_0').checked, next:E('ck_next_0').textContent,
      icon: lab.querySelectorAll('.switch_container .switch_circle').length };
  })()`);
  check('状态列是 label>input 开关结构', sw.isLabel === true && sw.icon === 1, sw.isLabel + '/' + sw.icon);
  check('切换后任务停用', sw.before === true && sw.after === false, sw.before + '→' + sw.after);
  check('提示行写「已生效」', sw.note.indexOf('已生效') >= 0, sw.note);
  check('载荷 enable=false', sw.posted === false, sw.posted);
  check('重渲染后开关=关', sw.checked === false, sw.checked);
  check('停用后下次执行=已停用', sw.next.indexOf('已停用') >= 0, sw.next);
  const sw2 = await page.eval(`(function(){
    var el=E('ck_en_0'); el.checked=true; el.dispatchEvent(new Event('change'));
    return { enable: window.tasks[0].enable, next: E('ck_next_0').textContent };
  })()`);
  check('再次切换恢复启用', sw2.enable === true, sw2.enable);
  check('恢复后重新显示计划时刻', sw2.next.indexOf('12-10 08:00') >= 0, sw2.next);

  /* ---------- I. plan 轮询 ---------- */
  const p0 = await page.eval("window.__CALLS.filter(function(c){return c==='checkin_tasks.sh:plan';}).length");
  await sleep(5600);
  const p1 = await page.eval("window.__CALLS.filter(function(c){return c==='checkin_tasks.sh:plan';}).length");
  check('plan 轮询 ~5 秒一次', p1 - p0 >= 1 && p1 - p0 <= 2, p0 + '→' + p1);

  /* ---------- J. 控制台与布局 ---------- */
  const errs = page.errors.map(e => e.text.split('\n')[0]).filter(t => !HARNESS_NOISE.test(t));
  check('新版独有控制台错误=0', errs.length === 0, JSON.stringify(errs));
  const m = await page.eval(`(function(){
    var t=document.querySelector('.ck_table');
    return { tableW:t.offsetWidth, tableScroll:t.scrollWidth, boxW:t.parentNode.clientWidth };
  })()`);
  check('1280 宽表不溢出容器', m.tableScroll <= m.boxW + 1, JSON.stringify(m));
  await page.send('Emulation.setDeviceMetricsOverride', { width: 360, height: 900, deviceScaleFactor: 1, mobile: false });
  await sleep(250);
  const m2 = await page.eval(`(function(){
    var t=document.querySelector('.ck_table');
    return { tableScroll:t.scrollWidth, boxW:t.parentNode.clientWidth,
      doc:document.scrollingElement.scrollWidth, client:document.scrollingElement.clientWidth };
  })()`);
  check('360 宽下表自身不溢出容器', m2.tableScroll <= m2.boxW + 1, JSON.stringify(m2));
  console.log('360 视口页面级：scrollWidth=' + m2.doc + ' clientWidth=' + m2.client + '（固件 FormTitle 固定 820px，属既有）');

  const pass = R.filter(r => r.ok).length;
  console.log('\n==== 结果 ====');
  R.forEach(r => console.log((r.ok ? 'PASS ' : 'FAIL ') + r.n + (r.d ? '  | ' + r.d : '')));
  console.log('\n合计: ' + pass + '/' + R.length);
  await page.close(); await ctx.close();
  process.exit(pass === R.length ? 0 : 1);
})().catch(e => { console.error('TEST_CRASH', e); process.exit(2); });
