/* W40 · 路由器签到任务临时添加 / 清理（真实浏览器，与网页「应用」同一链路）
   ==========================================================================
   背景：当前基线是「开关关闭、0 个任务」（checkin_enable=0, checkin_task_ids=none），
   这是必须保留的原状态。W40 要补一次真实 smzdm 签到，因此：
     prepare：临时添加一个 smzdm 任务（只发任务相关字段，不碰开关/时刻/超时），
              等 sync_tasks_json 完成并校验；
     cleanup：checkin_task_ids=none（网页「删光任务」的哨兵值行为），
              等任务键清理完成并校验 dump 归零。
   入口与网页完全一致：
     POST /_api/ {method:"checkin_config.sh", params:["web_submit"], fields:{...}}
   httpdb 把 fields 逐项 dbus set 再调脚本；只发要改的字段，其余 dbus 键保持原值。
   日志经 /_temp/checkin_log.txt 轮询，以 XU6J03M6 为结束符。

   凭据：.secrets/router.env（ROUTER_IP/RUSER/RPASS），env 可覆盖；
         路由器密码只进环境变量，不打印。
   任务 Cookie：env COOKIE_FILE（默认 <家目录>/smzdm_cookie_header.txt），
         只进任务 JSON（写入路由器 dbus，插件自己的配置通道），不打印。

   用法：  CHROME_BIN=... node tools/w40-task.js prepare
           CHROME_BIN=... node tools/w40-task.js cleanup
   退出码：0=成功  1=断言失败  2=环境/凭据问题
   结果：  /tmp/w40-task-prepare-result.json / /tmp/w40-task-cleanup-result.json
   ========================================================================== */
const fs = require('fs');
const path = require('path');
const { launch, openPage, sleep } = require('../shared/cdp');
const { judgeApiResult } = require('./lib/api-judge');

const CMD = process.argv[2];
if (CMD !== 'prepare' && CMD !== 'cleanup') {
  console.error('用法: node tools/w40-task.js prepare|cleanup');
  process.exit(2);
}

const ROOT = '<项目根目录>';
function readRouterEnv() {
  const file = process.env.ROUTER_ENV || path.join(ROOT, '.secrets', 'router.env');
  const env = {};
  try {
    const t = fs.readFileSync(file, 'utf8');
    for (const line of t.split('\n')) {
      const m = line.match(/^\s*([A-Z][A-Z0-9_]*)\s*=\s*(.*)\s*$/);
      if (m) env[m[1]] = m[2].replace(/^["']|["']$/g, '');
    }
  } catch (e) { /* 文件不存在时退回 env/默认 */ }
  return env;
}
const re = readRouterEnv();
const ROUTER = process.env.ROUTER_IP || re.ROUTER_IP || '<ROUTER_IP>';
const USER = process.env.RUSER || re.RUSER;
const PASS = process.env.RPASS || re.RPASS || process.env.DSH_SECRET_ROUTER_RPASS;
const COOKIE_FILE = process.env.COOKIE_FILE || '<家目录>/smzdm_cookie_header.txt';
const PORT = Number(process.env.CDP_PORT || 9484);
const END_MARK = 'XU6J03M6';
const OUT = '/tmp/w40-task-' + CMD + '-result.json';
const TASK_ID = 'smzdm';

function readCookieString() {
  let t;
  try { t = fs.readFileSync(COOKIE_FILE, 'utf8'); } catch (e) { return null; }
  t = t.replace(/\r/g, '').replace(/^Cookie:\s*/i, '').trim();
  return t || null;
}

function die(msg, code) {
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
  if (String(url).indexOf('Main_Login') >= 0) throw new Error('登录失败，仍在登录页（密码错？）');
  return url;
}

async function postApi(page, method, params, fields, waitMs = 20000) {
  const body = JSON.stringify({ id: 82000 + Math.floor(Math.random() * 900), method, params, fields: fields || '' });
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

function parseDump(raw) {
  const s = String(raw == null ? '' : raw).trim();
  try {
    const outer = JSON.parse(s);
    const t = (outer && typeof outer.result === 'string') ? outer.result : s;
    return JSON.parse(t);
  } catch (e) { return null; }
}

(async () => {
  const result = {
    ok: false, cmd: CMD, at: new Date().toISOString(), router: ROUTER,
    steps: [], error: null,
  };
  const step = (k, v) => result.steps.push({ k, v: typeof v === 'string' ? v.slice(0, 200) : v });

  if (!PASS) die('缺少路由器密码（.secrets/router.env 或 env RPASS）', 2);

  const cookie = CMD === 'prepare' ? readCookieString() : null;
  if (CMD === 'prepare' && !cookie) die('读取 Cookie 文件失败: ' + COOKIE_FILE, 2);

  let ctx = null, page = null;
  try {
    ctx = await launch(PORT);
    page = await openPage(ctx.browser, 'http://' + ROUTER + '/Main_Login.asp', { width: 1400, height: 1000 });
    step('login', await login(page));

    /* 0) 运行前快照：dump（只回键名，不回键值——安全） */
    const dumpBeforeRaw = await postApi(page, 'checkin_tasks.sh', ['dump']);
    const dumpBefore = parseDump(dumpBeforeRaw);
    step('dump_before', dumpBefore);
    if (!dumpBefore) throw new Error('dump 接口解析失败：' + String(dumpBeforeRaw).slice(0, 120));

    /* 1) 触发 web_submit（与网页「应用」同一入口） */
    let fields;
    let expectSync;
    if (CMD === 'prepare') {
      const task = {
        id: TASK_ID,
        name: '什么值得买',
        enable: true,
        type: 'adapter',
        timeout: 20,
        cookie: cookie,
        adapter: 'smzdm_app',
      };
      fields = {
        checkin_task_smzdm: JSON.stringify(task),
        checkin_task_ids: TASK_ID,
      };
      expectSync = '已同步 1 个签到任务';
    } else {
      fields = { checkin_task_ids: 'none' };
      expectSync = '已同步 0 个签到任务';
    }
    step('fields_keys', Object.keys(fields));

    const preLog = String(await fetchText(page, '/_temp/checkin_log.txt?_=' + Date.now()));
    const reply = await postApi(page, 'checkin_config.sh', ['web_submit'], fields);
    const judge = judgeApiResult(reply);
    step('submit_reply', String(reply).slice(0, 120));
    if (!judge.ok) throw new Error('web_submit 接口异常：' + (judge.reason || judge.code));

    /* 2) 轮询日志直到「已同步 N 个签到任务」+ 结束符，且内容相对触发前变化 */
    const deadline = Date.now() + 45000;
    let log = '';
    let polled = 0;
    let done = false;
    let sawChange = false;
    while (Date.now() < deadline) {
      await sleep(700);
      polled++;
      log = String(await fetchText(page, '/_temp/checkin_log.txt?_=' + Date.now()));
      if (log !== preLog) sawChange = true;
      if (sawChange && log.indexOf(expectSync) >= 0 && log.indexOf(END_MARK) >= 0) { done = true; break; }
    }
    result.logExcerpt = log.replace(END_MARK, '').trim().slice(0, 800);
    step('sync_done', done ? 'yes after ' + polled + ' polls' : 'TIMEOUT after ' + polled + ' polls');
    if (!done) throw new Error('未看到「' + expectSync + '」或结束符（web_submit 未完成）');

    /* 3) 事后校验：dump */
    const dumpAfterRaw = await postApi(page, 'checkin_tasks.sh', ['dump']);
    const dumpAfter = parseDump(dumpAfterRaw);
    step('dump_after', dumpAfter);
    if (!dumpAfter) throw new Error('事后 dump 解析失败：' + String(dumpAfterRaw).slice(0, 120));

    let dumpOk;
    if (CMD === 'prepare') {
      dumpOk = dumpAfter.count === 1 && (dumpAfter.keys || []).indexOf('checkin_task_' + TASK_ID) >= 0;
    } else {
      dumpOk = dumpAfter.count === 0 && (dumpAfter.keys || []).length === 0;
    }
    step('dump_assert', dumpOk ? 'PASS' : 'FAIL');

    result.dumpBefore = dumpBefore;
    result.dumpAfter = dumpAfter;
    result.pollCount = polled;
    result.ok = dumpOk;
  } catch (e) {
    result.error = e.message;
  } finally {
    if (page) await page.close().catch(() => {});
    if (ctx) await ctx.close().catch(() => {});
    fs.writeFileSync(OUT, JSON.stringify(result, null, 2));
  }

  console.log('\n================ W40 任务' + (CMD === 'prepare' ? '添加' : '清理') + ' ================');
  if (result.error) console.log('执行失败：' + result.error);
  else {
    console.log('同步行确认：' + (result.ok ? '是' : '否') + '（轮询 ' + result.pollCount + ' 次）');
    console.log('dump 断言：' + (result.ok ? 'PASS' : 'FAIL'));
    console.log('日志片段：');
    (result.logExcerpt || '').split('\n').forEach((l) => console.log('  ' + l));
  }
  console.log('结果已写入 ' + OUT);
  process.exit(result.error ? 2 : (result.ok ? 0 : 1));
})();
