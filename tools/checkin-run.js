/* 真机端到端签到验证 · checkin-run.js
   ==========================================================================
   目的：把「签到到底成功没有」变成一条可复现、有明确退出码的命令。
        走的是网页「立即签到」按钮的同一条链路：
          POST /_api/  {method:"checkin_config.sh", params:["run"]}
          → 脚本 do_run：清空日志 → web_reply 先回 → 跑 Go 二进制 → 补结束符
          → 日志落 /tmp/upload/checkin_log.txt，网页经 /_temp/checkin_log.txt 读

   用法：
     export CHROME_BIN=".../Google Chrome for Testing"
     export RPASS='路由器密码'
     node checkin-run.js [--timeout 90] [--json]

   断言（硬）：
     1. 日志里出现任务名（什么值得买 / smzdm）
     2. 日志里出现结果标记：✅（成功）或 ☑️（已签到）
     3. 日志不含 x509 / dial tcp / timeout / ❌ 这些失败特征
     4. results 接口的 history 末条 task_id 是 smzdm

   额外识别（软，单独报告，不混进通过/失败）：
     A0 · 已签到误报成功 —— 同一天第二次运行仍报「签到成功」即命中。
          这是 v0.2.4 二进制的已知缺陷（判定靠 add_point 推断），
          必须单列，否则「日志永远显示签到成功」会被当成通过。

   退出码：0=通过  1=断言失败  2=环境/凭据问题
   结果写 /tmp/checkin-run-result.json
   ========================================================================== */
const fs = require('fs');
const path = require('path');

const CDP = process.env.CDP_PATH ||
  '<项目根目录>/shared/cdp';
const { launch, openPage, sleep } = require(CDP);

// httpdb 错误码判定统一走 lib/api-judge，与 verify-only.js / deploy.js 同一份逻辑。
// 旧写法用 /^-8\b/ 匹配整串，但真实错误码包在 JSON 外壳里（{ "result": -8 }），
// 整串永远不等于 "-8"，真故障会被静默放过。
const { judgeApiResult } = require('./lib/api-judge');

require('./lib/env')();   // 本地凭据：读 .secrets/router.env（不进仓库）

const ROUTER = process.env.ROUTER_IP;

/* 路由器地址与登录名一律从环境变量读：仓库里不写任何内网信息 */
if (!ROUTER) { console.error('缺少 ROUTER_IP（路由器地址）'); process.exit(2); }
if (!USER) { console.error('缺少 RUSER（路由器登录名）'); process.exit(2); }

const USER = process.env.RUSER;
const PASS = process.env.RPASS;
const CHROME_BIN = process.env.CHROME_BIN ||
  '/tmp/pw-cache/chromium-1248/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';

const RESULT_FILE = '/tmp/checkin-run-result.json';
const END_MARK = 'XU6J03M6';
const PORT = Number(process.env.CDP_PORT || 9482);
const TASK_ID = 'smzdm';
const TASK_NAME_HINTS = ['什么值得买', 'smzdm', 'SMZDM'];

// 日志里出现任一即判失败（Chief 指定 + 补充的常见传输层错误）
const FAIL_MARKERS = [
  { re: /x509/i, label: 'x509（证书链错误）' },
  { re: /dial tcp/i, label: 'dial tcp（网络不可达）' },
  { re: /timeout|超时/i, label: 'timeout（超时）' },
  { re: /❌/, label: '❌（任务失败标记）' },
  { re: /no such host/i, label: 'no such host（DNS 失败）' },
  { re: /certificate/i, label: 'certificate（证书问题）' },
];

const argv = process.argv.slice(2);
const jsonOnly = argv.includes('--json');
const timeoutSec = (() => {
  const i = argv.indexOf('--timeout');
  const v = i >= 0 ? Number(argv[i + 1]) : NaN;
  return Number.isFinite(v) && v > 0 ? Math.min(v, 180) : 90;
})();

function die(msg, code = 2) {
  console.error('\n[致命] ' + msg);
  process.exit(code);
}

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
  if (url.indexOf('Main_Login') >= 0) throw new Error('登录失败，仍在登录页（密码错？）');
  return url;
}

async function postApi(page, method, params, fields, waitMs = 15000) {
  const body = JSON.stringify({ id: 81000 + Math.floor(Math.random() * 900), method, params, fields: fields || '' });
  const expr = '(async function(){'
    + 'const p = fetch("/_api/",{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},body:'
    + JSON.stringify(body) + ',credentials:"include"}).then(function(r){return r.text()});'
    + 'const t = new Promise(function(res){setTimeout(function(){res("__TIMEOUT__")},' + waitMs + ')});'
    + 'return await Promise.race([p,t]);'
    + '})()';
  try { return await page.eval(expr); } catch (e) { return 'ERR:' + e.message.slice(0, 150); }
}

async function fetchText(page, url) {
  const expr = 'fetch(' + JSON.stringify(url) + ',{credentials:"include",cache:"no-store"})'
    + '.then(function(r){return r.ok ? r.text() : "HTTP"+r.status}).catch(function(e){return "ERR:"+e.message})';
  try { return await page.eval(expr); } catch (e) { return 'ERR:' + e.message.slice(0, 150); }
}

/* results 接口返回的是转义过的 JSON 字符串，解析要兜住两种情况 */
function parseResults(raw) {
  let t = String(raw == null ? '' : raw).trim();
  if (!t) return null;
  // 外层可能是 {"result":"..."} 或直接是脚本 stdout
  try {
    const outer = JSON.parse(t);
    if (outer && typeof outer.result === 'string') t = outer.result;
    else if (outer && outer.history) return outer;
  } catch (e) { /* 不是外层 JSON，继续当正文解析 */ }
  t = t.trim();
  if (t.startsWith('"') && t.endsWith('"')) {
    try { t = JSON.parse(t); } catch (e) {}
  }
  try { return JSON.parse(t); } catch (e) { return null; }
}

/* ---------------------------------------------------------------- 离线自检
   把断言逻辑从真机流程里抽出来单独喂样本日志，确认「成功 / 已签到 / x509 / DNS / 卡死」
   五类情况都落到正确的判定上。没有密码时也能证明尺子是准的。 */
function judgeLog(log, opts) {
  const o = opts || {};
  const body = String(log == null ? '' : log).replace(END_MARK, '');
  const failHits = FAIL_MARKERS.filter((m) => m.re.test(body)).map((m) => m.label);
  const hasOk = body.indexOf('✅') >= 0;
  const hasAlready = body.indexOf('☑') >= 0;
  const hasTaskName = TASK_NAME_HINTS.some((h) => body.indexOf(h) >= 0);
  return {
    finished: o.finished !== false,
    hasOk, hasAlready, hasTaskName, failHits,
    pass: {
      finished: o.finished !== false,
      task_name: hasTaskName,
      result_mark: hasOk || hasAlready,
      no_fail_marker: failHits.length === 0,
      history_last: o.lastIsSmzdm === true,
    },
  };
}

function selftest() {
  const good = '【2026-12-08 00:31:01】手动执行签到（2026-12-08 00:31:01）\n'
    + '开始执行任务：什么值得买（http）\n  ✅ 签到成功\n' + END_MARK;
  const already = '【2026-12-08 00:31:01】开始执行任务：什么值得买（http）\n  ☑️ 今日已签到\n' + END_MARK;
  const x509 = '【2026-12-08 00:31:01】开始执行任务：什么值得买（http）\n'
    + '  ❌ 请求失败：Get "https://zhiyou.smzdm.com/...": x509: certificate signed by unknown authority\n' + END_MARK;
  const dns = '【2026-12-08 00:31:01】开始执行任务：什么值得买（http）\n'
    + '  ❌ 请求失败：dial tcp: lookup zhiyou.smzdm.com: no such host\n' + END_MARK;
  const stuck = '【2026-12-08 00:31:01】开始执行任务：什么值得买（http）\n'; // 无结束符
  const noTask = '【2026-12-08 00:31:01】手动执行签到\n  ✅ 签到成功\n' + END_MARK;

  const cases = [
    { name: '正常成功', log: good, last: true, expectFail: [] },
    { name: '今日已签到（☑️）', log: already, last: true, expectFail: [] },
    // 失败日志里只有 ❌，没有 ✅/☑️，所以 result_mark 也应该失败——这是正确行为，不是误判
    { name: 'x509 证书错误', log: x509, last: true, expectFail: ['result_mark', 'no_fail_marker'] },
    { name: 'DNS 解析失败', log: dns, last: true, expectFail: ['result_mark', 'no_fail_marker'] },
    { name: '卡死无结束符', log: stuck, last: true, finished: false, expectFail: ['finished', 'result_mark'] },
    { name: '日志无任务名', log: noTask, last: true, expectFail: ['task_name'] },
    { name: 'history 末条不是 smzdm', log: good, last: false, expectFail: ['history_last'] },
  ];

  let pass = 0, fail = 0;
  console.log('\n============ checkin-run 离线自检 ============');
  for (const c of cases) {
    const r = judgeLog(c.log, { finished: c.finished, lastIsSmzdm: c.last });
    const got = Object.keys(r.pass).filter((k) => r.pass[k] === false);
    const ok = got.length === c.expectFail.length && got.every((k) => c.expectFail.includes(k));
    console.log((ok ? '  [PASS] ' : '  [FAIL] ') + c.name);
    console.log('         未通过项：' + (got.length ? got.join(',') : '（无）'));
    if (!ok) console.log('         期望：' + (c.expectFail.length ? c.expectFail.join(',') : '（无）'));
    ok ? pass++ : fail++;
  }

  // 结束符识别：含结束符才算跑完
  const endOk = good.indexOf(END_MARK) >= 0 && stuck.indexOf(END_MARK) < 0;
  console.log((endOk ? '  [PASS] ' : '  [FAIL] ') + '结束符 XU6J03M6 识别正确');
  endOk ? pass++ : fail++;

  // parseResults：三种真实返回形态都要能解析出 history
  const shapes = [
    { in: '{"result":"{\\"last_run_date\\":\\"2026-12-08\\",\\"history\\":[{\\"task_id\\":\\"smzdm\\"}]}"}', want: 1 },
    { in: '{"last_run_date":"2026-12-08","history":[{"task_id":"smzdm"}]}', want: 1 },
    { in: '{"last_run_date":"","history":[]}', want: 0 },
  ];
  for (const s of shapes) {
    const p = parseResults(s.in);
    const n = (p && p.history) ? p.history.length : -1;
    const ok = n === s.want;
    console.log((ok ? '  [PASS] ' : '  [FAIL] ') + 'parseResults 解析 history 条数=' + s.want + '（实际 ' + n + '）');
    ok ? pass++ : fail++;
  }

  console.log('\n自检：' + pass + ' 通过 / ' + fail + ' 失败');
  process.exit(fail === 0 ? 0 : 1);
}

(async () => {
  if (argv.includes('--selftest')) return selftest();

  const started = Date.now();
  const result = {
    ok: false,
    at: new Date().toISOString(),
    router: ROUTER,
    taskId: TASK_ID,
    steps: [],
    log: '',
    logExcerpt: '',
    history: [],
    lastResult: null,
    a0: { checked: false, hit: null, detail: '' },
    checks: [],
    error: null,
  };
  const step = (k, v) => { result.steps.push({ k, v: typeof v === 'string' ? v.slice(0, 300) : v }); };

  if (!fs.existsSync(CHROME_BIN)) die('Chromium 不存在: ' + CHROME_BIN);
  if (!PASS) die('缺少 RPASS 环境变量（登录路由器需要）');

  let ctx = null, page = null;
  try {
    ctx = await launch(PORT);
    page = await openPage(ctx.browser, 'http://' + ROUTER + '/Main_Login.asp', { width: 1400, height: 1000 });
    step('login', await login(page));

    /* ---- 0. 运行前快照：今天是否已经有记录（A0 判定要用） ---- */
    const beforeRaw = await postApi(page, 'checkin_tasks.sh', ['results']);
    const beforeState = parseResults(beforeRaw);
    const today = new Date(Date.now() + 8 * 3600e3).toISOString().slice(0, 10); // 路由器是 UTC+8
    const beforeToday = ((beforeState && beforeState.history) || [])
      .filter((h) => String(h.time || '').slice(0, 10) === today);
    step('state_before', { today, count: beforeToday.length, statuses: beforeToday.map((h) => h.status) });
    result.beforeToday = beforeToday.map((h) => ({ task_id: h.task_id, status: h.status, time: h.time }));

    /* ---- 1. 触发签到（与网页「立即签到」同一入口） ---- */
    // 先记下触发前的日志内容。do_run 会 true >LOG_FILE 截断再跑，
    // 但截断与我们的第一次轮询之间存在竞态：可能读到上一轮残留的结束符，
    // 从而误判「已跑完」。所以要求「内容与触发前不同」才算数。
    const preLog = String(await fetchText(page, '/_temp/checkin_log.txt?_=' + Date.now()));
    step('log_before', preLog ? preLog.slice(0, 120) : '(空)');

    const runReply = await postApi(page, 'checkin_config.sh', ['run']);
    step('run_reply', runReply);
    // 显式先认超时：这是「前端会永久等待」的 B6 场景，错误信息要单独说清楚，
    // 不能混在通用异常里（judgeApiResult 已覆盖，这里保持显式更易读）。
    if (String(runReply).indexOf('__TIMEOUT__') >= 0) {
      throw new Error('checkin_config.sh run 无响应（前端会永久等待，B6）');
    }
    // 立即签到的即时回包：正常时是 id 回显或业务文本，异常时是 httpdb 错误码。
    // 用统一判定，避免 /^-8\b/ 这种整串匹配漏掉 { "result": -8 }。
    const runJudge = judgeApiResult(runReply);
    if (!runJudge.ok) {
      throw new Error('run 接口异常：' + runJudge.reason);
    }

    /* ---- 2. 轮询日志直到结束符或超时 ---- */
    const deadline = Date.now() + timeoutSec * 1000;
    let log = '';
    let polled = 0;
    let finished = false;
    let sawChange = false;
    let staleGuard = 0;
    while (Date.now() < deadline) {
      await sleep(700);
      polled++;
      log = String(await fetchText(page, '/_temp/checkin_log.txt?_=' + Date.now()));
      if (log !== preLog) sawChange = true;
      // 只有「内容变了」且「出现结束符」才认；没变就继续等（最多容忍整轮超时）
      if (sawChange && log.indexOf(END_MARK) >= 0) { finished = true; break; }
      if (!sawChange && log.indexOf(END_MARK) >= 0) staleGuard++;
    }
    result.log = log;
    result.pollCount = polled;
    result.finished = finished;
    result.sawChange = sawChange;
    result.staleGuard = staleGuard;
    result.logExcerpt = log.replace(END_MARK, '').trim().slice(0, 3000);
    step('log_finished', finished ? 'yes after ' + polled + ' polls' : 'TIMEOUT after ' + polled + ' polls');
    if (staleGuard > 0 && !finished) {
      step('stale_warning', '日志与触发前完全相同（' + staleGuard + ' 次），可能 do_run 未执行或日志未刷新');
    }

    /* ---- 3. 拉历史 ---- */
    const afterRaw = await postApi(page, 'checkin_tasks.sh', ['results']);
    const afterState = parseResults(afterRaw);
    result.history = (afterState && afterState.history) || [];
    result.lastResult = result.history.length ? result.history[result.history.length - 1] : null;
    step('state_after', { count: result.history.length, last: result.lastResult });

    /* ---- 4. 断言 ---- */
    const body = log.replace(END_MARK, '');
    const hasTaskName = TASK_NAME_HINTS.some((h) => body.indexOf(h) >= 0);
    const hasOk = body.indexOf('✅') >= 0;
    const hasAlready = body.indexOf('☑') >= 0;
    const failHits = FAIL_MARKERS.filter((m) => m.re.test(body)).map((m) => m.label);
    const lastIsSmzdm = !!(result.lastResult && String(result.lastResult.task_id) === TASK_ID);

    const add = (id, label, pass, detail) => result.checks.push({ id, label, pass, detail });

    add('finished', '日志出现结束符 XU6J03M6（未卡死）', finished,
      finished ? '轮询 ' + polled + ' 次' : '超过 ' + timeoutSec + ' 秒仍无结束符');
    add('task_name', '日志含任务名（什么值得买 / smzdm）', hasTaskName,
      hasTaskName ? '命中' : '未命中；日志片段：' + body.trim().slice(0, 200));
    add('result_mark', '日志含结果标记 ✅ 或 ☑️', hasOk || hasAlready,
      '✅=' + hasOk + ' ☑️=' + hasAlready);
    add('no_fail_marker', '日志不含失败特征（x509/dial tcp/timeout/❌）', failHits.length === 0,
      failHits.length ? '命中：' + failHits.join('、') : '无');
    add('history_last', 'history 末条 task_id 是 ' + TASK_ID, lastIsSmzdm,
      result.lastResult ? JSON.stringify(result.lastResult).slice(0, 240) : 'history 为空');

    /* ---- 5. A0 识别：同一天第二次仍报「签到成功」 ---- */
    const lastStatus = result.lastResult ? String(result.lastResult.status) : '';
    const priorOk = beforeToday.some((h) => h.task_id === TASK_ID && (h.status === 'ok' || h.status === 'already'));
    if (priorOk) {
      result.a0.checked = true;
      result.a0.hit = lastStatus === 'ok';
      result.a0.detail = result.a0.hit
        ? '今天此前已有 ' + TASK_ID + ' 记录（' + beforeToday.map((h) => h.status).join('/') + '），本次仍判 ok。'
          + '若站点实际返回「已签到」，这就是 A0 误报——日志会永远显示签到成功。'
        : '本次判 ' + lastStatus + '，未复现 A0。';
    } else {
      result.a0.checked = false;
      result.a0.detail = '今天此前无 ' + TASK_ID + ' 记录，无法判定 A0（需同一天第二次运行）。';
    }

    const hard = result.checks.filter((c) => c.pass === false);
    result.ok = hard.length === 0;
    result.failed = hard.map((c) => c.id);
  } catch (e) {
    result.error = e.message;
    console.error('\n[执行失败] ' + e.message);
  } finally {
    if (page) await page.close().catch(() => {});
    if (ctx) await ctx.close().catch(() => {});
    result.elapsedMs = Date.now() - started;
    fs.writeFileSync(RESULT_FILE, JSON.stringify(result, null, 2));
  }

  if (!jsonOnly) {
    console.log('\n================ 真机签到端到端验证 ================');
    console.log('耗时：' + (result.elapsedMs / 1000).toFixed(1) + 's');
    if (result.error) {
      console.log('\n执行失败：' + result.error);
      console.log('\n失败在哪一步：');
      result.steps.forEach((s) => console.log('  - ' + s.k + ' = ' + (typeof s.v === 'string' ? s.v : JSON.stringify(s.v))));
    } else {
      console.log('\n-- 断言 --');
      for (const c of result.checks) {
        console.log('  [' + (c.pass ? 'PASS' : 'FAIL') + '] ' + c.label);
        if (!c.pass) console.log('         → ' + c.detail);
      }
      if (result.lastResult) {
        console.log('\n-- 结果记录 --');
        console.log('  task_id = ' + result.lastResult.task_id);
        console.log('  status  = ' + result.lastResult.status);
        console.log('  message = ' + result.lastResult.message);
        console.log('  time    = ' + result.lastResult.time);
      }
      console.log('\n-- A0 误报识别 --');
      console.log('  ' + (result.a0.hit === true ? '[命中] ' : result.a0.checked ? '[未命中] ' : '[跳过] ') + result.a0.detail);

      console.log('\n-- 日志 --');
      console.log(result.logExcerpt ? result.logExcerpt.split('\n').map((l) => '  ' + l).join('\n') : '  （空）');
      console.log('\n结论：' + (result.ok ? '通过' : '失败（' + result.failed.join('、') + '）'));
    }
    console.log('\n结果已写入 ' + RESULT_FILE);
  }

  process.exit(result.error ? 2 : (result.ok ? 0 : 1));
})();
