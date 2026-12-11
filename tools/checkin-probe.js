/* 真机环境探针 · checkin-probe.js
   ==========================================================================
   目的：把「签到到底能不能成功」所依赖的真机环境事实，一次性采成可断言的数据。
        重点回答四个问题：
          1. /etc/ssl/certs/ 在不在、非不非空（HTTPS 能不能走）
          2. date 的时区与预期是否一致（签名时间容差只有 2 分钟）
          3. flock / usleep 可用不可用（脚本层静默失败的根源，B2）
          4. Go 二进制能不能执行（GOARM 对不对）

   用法：
     export CHROME_BIN=".../Google Chrome for Testing"
     export RPASS='路由器密码'
     node checkin-probe.js [--ssh] [--json]

   两条采集通道：
     A. --ssh   走 SSH 直跑（最干净，只读，不装任何东西）
     B. 默认    走「临时探针包 → /_upload → ks_tar_install.sh → 结果写 /tmp/upload → /_temp 读回」
                装完自动清理 softcenter 注册键，不留残渣

   结果写 /tmp/checkin-probe-result.json，退出码 0=全部断言通过 1=有断言失败 2=环境/凭据问题
   ========================================================================== */
const fs = require('fs');
const path = require('path');
const os = require('os');
const { execFileSync, spawnSync } = require('child_process');

const CDP = process.env.CDP_PATH ||
  '<项目根目录>/shared/cdp';
const { launch, openPage, sleep } = require(CDP);

require('./lib/env')();   // 本地凭据：读 .secrets/router.env（不进仓库）

const ROUTER = process.env.ROUTER_IP;
const USER = process.env.RUSER;
const PASS = process.env.RPASS;

/* 路由器地址与登录名一律从环境变量读：仓库里不写任何内网信息 */
if (!ROUTER) { console.error('缺少 ROUTER_IP（路由器地址）'); process.exit(2); }
if (!USER) { console.error('缺少 RUSER（路由器登录名）'); process.exit(2); }

const SSH_USER = process.env.RSSH_USER || 'admin';
const CHROME_BIN = process.env.CHROME_BIN ||
  '/tmp/pw-cache/chromium-1248/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';

const PROBE_NAME = 'checkinprobe';
const PROBE_SH = path.join(__dirname, 'lib', 'probe.sh');
const RESULT_FILE = '/tmp/checkin-probe-result.json';
const END_MARK = 'XU6J03M6';
const PORT = Number(process.env.CDP_PORT || 9481);

const useSsh = process.argv.includes('--ssh');
const jsonOnly = process.argv.includes('--json');

/* ---------------------------------------------------------------- 断言表
   每条断言：id / 期望 / 判定函数 / 不通过时的后果说明。
   「后果」一栏是给人看的：为什么这条不通过就签不了到。 */
const CHECKS = [
  {
    id: 'ssl_certs_dir',
    label: '/etc/ssl/certs/ 存在',
    why: '不存在 → Go 的 crypto/x509 找不到根证书，HTTPS 直接 x509 报错',
    test: (f) => f.ssl_certs_dir === 'yes',
  },
  {
    id: 'ssl_certs_count',
    label: '/etc/ssl/certs/ 非空（条目数 > 0）',
    why: '目录在但空 → 与不存在等价，仍然 x509 失败',
    test: (f) => Number(f.ssl_certs_count || 0) > 0,
  },
  {
    id: 'https_live',
    label: 'HTTPS 实连 user-api.smzdm.com 成功',
    why: '这是 App 端签到的主机，连不上就签不了',
    test: (f) => f.https_curl_rc === '0' && /^[23]/.test(String(f.https_code || '')),
    optional: true,
  },
  {
    id: 'tz_offset',
    label: '时区偏移为 +0800',
    why: '签名里的 time 用本地时间算，偏差超 2 分钟服务端拒签',
    test: (f) => f.tz_offset === '+0800',
  },
  {
    id: 'tz_consistency',
    label: 'date 与 date -u 相差 8 小时',
    why: '两者不自洽说明 TZ 配置坏了，定时任务会在错误时刻触发',
    test: (f) => {
      const l = Date.parse((f.date_local || '').replace(' ', 'T') + '+08:00');
      const u = Date.parse((f.date_utc || '').replace(' ', 'T') + 'Z');
      if (isNaN(l) || isNaN(u)) return null;
      return Math.abs(l - u) <= 2000;
    },
  },
  {
    id: 'flock_cmd',
    label: 'flock 命令存在',
    why: 'checkin_config.sh 用 flock 串行化，缺失会导致并发重复签到',
    test: (f) => f.cmd_flock === 'yes',
  },
  {
    id: 'flock_works',
    label: 'flock 实际能加锁',
    why: '命令在但加锁失败（B2 静默失败）→ 锁形同虚设，且无任何报错',
    test: (f) => f.flock_works === 'yes',
  },
  {
    id: 'usleep_cmd',
    label: 'usleep 命令存在',
    why: '启停流程用它轮询进程，缺失会一路刷错',
    test: (f) => f.cmd_usleep === 'yes',
    optional: true,
  },
  {
    id: 'go_binary',
    label: 'Go 主程序可执行且能报版本',
    why: '不可执行 → 整个签到引擎跑不起来（GOARM 不对会报 not found）',
    test: (f) => f.checkin_version_rc === '0' && !!f.checkin_version,
  },
  {
    id: 'go_version_match',
    label: '二进制版本与插件版本一致',
    why: 'A3 缺陷：两者不一致说明装了旧二进制',
    test: (f, ctx) => {
      const want = ctx.pkgVersion;
      const got = String(f.checkin_version || '').trim();
      if (!want || !got) return null;
      return got === want;
    },
    optional: true,
  },
  {
    id: 'curl_cmd',
    label: 'curl 存在',
    why: 'http_response 兜底实现依赖 curl 回传；固件自带实现不需要，但缺了要警惕',
    test: (f) => f.cmd_curl === 'yes',
    optional: true,
  },
];

/* ---------------------------------------------------------------- 工具 */
function die(msg, code = 2) {
  console.error('\n[致命] ' + msg);
  process.exit(code);
}

function parseFacts(text) {
  const facts = {};
  for (const line of String(text).split(/\r?\n/)) {
    const m = line.match(/^@@FACT\s+([A-Za-z0-9_]+)=(.*)$/);
    if (m) facts[m[1]] = m[2].trim();
  }
  return facts;
}

/* ---------------------------------------------------------------- 通道 A：SSH */
function runViaSsh() {
  const script = fs.readFileSync(PROBE_SH, 'utf8');
  // dropbear 通常不支持 scp 上传，直接把脚本喂给 sh -s
  const args = [
    '-o', 'StrictHostKeyChecking=no',
    '-o', 'UserKnownHostsFile=/dev/null',
    '-o', 'ConnectTimeout=8',
    '-o', 'NumberOfPasswordPrompts=1',
    '-o', 'PreferredAuthentications=password',
    '-o', 'PubkeyAuthentication=no',
    `${SSH_USER}@${ROUTER}`,
    'sh -s',
  ];
  const askpass = path.join(os.tmpdir(), 'dsh-askpass-' + process.pid + '.sh');
  fs.writeFileSync(askpass, '#!/bin/sh\nprintf \'%s\\n\' "$RPASS_ENV"\n', { mode: 0o700 });
  try {
    const r = spawnSync('ssh', args, {
      input: script,
      encoding: 'utf8',
      timeout: 120000,
      env: { ...process.env, SSH_ASKPASS: askpass, SSH_ASKPASS_REQUIRE: 'force', DISPLAY: ':0', RPASS_ENV: PASS || '' },
    });
    return { stdout: r.stdout || '', stderr: r.stderr || '', status: r.status };
  } finally {
    try { fs.unlinkSync(askpass); } catch (e) {}
  }
}

/* ---------------------------------------------------------------- 通道 B：临时探针包 */
function buildProbeTar() {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'checkinprobe-'));
  const dir = path.join(tmp, PROBE_NAME);
  fs.mkdirSync(path.join(dir, 'webs'), { recursive: true });
  fs.mkdirSync(path.join(dir, 'scripts'), { recursive: true });
  fs.mkdirSync(path.join(dir, 'res'), { recursive: true });

  fs.copyFileSync(PROBE_SH, path.join(dir, 'install.sh'));
  fs.chmodSync(path.join(dir, 'install.sh'), 0o755);
  fs.writeFileSync(path.join(dir, '.valid'), 'hnd\n');
  fs.writeFileSync(path.join(dir, 'version'), '0.0.1\n');

  // 安装器硬性要求：包内必须有 webs/Module_*.asp，否则报
  // 「没有找到插件的 web 页面」直接退出
  fs.writeFileSync(path.join(dir, 'webs', 'Module_' + PROBE_NAME + '.asp'), '<!-- probe, 无实际页面 -->\n');
  fs.writeFileSync(path.join(dir, 'scripts', 'noop.sh'), '#!/bin/sh\nexit 0\n');

  fs.writeFileSync(path.join(dir, 'config.json.js'), JSON.stringify({
    author: 'test',
    build_date: new Date().toISOString().slice(0, 19).replace('T', '_'),
    changelog: '真机环境探针（临时）',
    description: '采集 HTTPS/CA、时区、flock、Go 二进制等环境事实',
    home_url: 'Module_' + PROBE_NAME + '.asp',
    link: '',
    md5: '00000000000000000000000000000000',
    module: PROBE_NAME,
    tags: '工具',
    title: '环境探针',
    version: '0.0.1',
  }, null, 4) + '\n');

  const out = path.join(tmp, PROBE_NAME + '.tar.gz');
  // 用系统 tar：结构简单，比手搓 tar header 可靠
  execFileSync('tar', ['czf', out, '-C', tmp, PROBE_NAME], { stdio: 'pipe' });
  const buf = fs.readFileSync(out);
  fs.rmSync(tmp, { recursive: true, force: true });
  return buf;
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

async function postApi(page, method, params, fields) {
  const body = JSON.stringify({ id: 80000 + Math.floor(Math.random() * 900), method, params, fields: fields || '' });
  const expr = '(async function(){'
    + 'const p = fetch("/_api/",{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},body:'
    + JSON.stringify(body) + ',credentials:"include"}).then(function(r){return r.text()});'
    + 'const t = new Promise(function(res){setTimeout(function(){res("__TIMEOUT__")},15000)});'
    + 'return await Promise.race([p,t]);'
    + '})()';
  try { return await page.eval(expr); } catch (e) { return 'ERR:' + e.message.slice(0, 120); }
}

async function fetchText(page, url) {
  const expr = 'fetch(' + JSON.stringify(url) + ',{credentials:"include",cache:"no-store"})'
    + '.then(function(r){return r.ok ? r.text() : "HTTP"+r.status}).catch(function(e){return "ERR:"+e.message})';
  try { return await page.eval(expr); } catch (e) { return 'ERR:' + e.message.slice(0, 120); }
}

async function uploadProbe(page, tarBuf) {
  const b64 = tarBuf.toString('base64');
  const fname = PROBE_NAME + '.tar.gz';
  return page.eval(`(async function(){
    const bin = atob("${b64}");
    const arr = new Uint8Array(bin.length);
    for (let i=0;i<bin.length;i++) arr[i]=bin.charCodeAt(i);
    const f = new File([arr], ${JSON.stringify(fname)}, {type:"application/gzip"});
    const fd = new FormData(); fd.append(${JSON.stringify(fname)}, f);
    const r = await fetch("/_upload", {method:"POST", body:fd});
    return { status:r.status, text:(await r.text()).slice(0,200) };
  })()`);
}

async function runViaUpload(page) {
  // 安装前快照：判据的基础。soft_log.txt 里留着上一次的完整日志（含结束符），
  // 只查结束符会在第一轮就命中旧内容，误判成功。
  const before = String(await fetchText(page, '/_temp/soft_log.txt?_=' + Date.now()));

  const tar = buildProbeTar();
  const up = await uploadProbe(page, tar);
  if (up.status !== 200) throw new Error('探针包上传失败: ' + JSON.stringify(up));

  const inst = await postApi(page, 'ks_tar_install.sh', [], { soft_name: PROBE_NAME + '.tar.gz' });
  if (String(inst).indexOf('__TIMEOUT__') >= 0) throw new Error('ks_tar_install.sh 超时');

  // 严格判据：内容与安装前不同 且 出现结束符
  let log = '', changed = false;
  for (let i = 0; i < 30; i++) {
    await sleep(1500);
    log = String(await fetchText(page, '/_temp/soft_log.txt?_=' + Date.now()));
    if (log !== before) changed = true;
    if (changed && log.indexOf(END_MARK) >= 0) break;
  }
  if (!changed) {
    throw new Error('安装日志与安装前完全相同，安装未真正执行。'
      + '注意日志路径必须是 /_temp/soft_log.txt，不是 soft_install_log.txt');
  }
  const installed = log.indexOf('离线安装插件成功') >= 0;
  if (!installed) {
    const reason = log.split(/\r?\n/).filter((l) => /没有找到|修改操作|不是|退出本次/.test(l));
    throw new Error('离线安装被拒：' + (reason.join(' / ') || log.slice(-300)));
  }

  const out = await fetchText(page, '/_temp/' + PROBE_NAME + '_result.txt?_=' + Date.now());
  return { installLog: log, result: out, installReply: inst };
}

/* ---------------------------------------------------------------- 离线自检
   没有真机时，至少证明「断言引擎」本身是对的：
   喂两份构造出来的事实集（健康 / 有病），看判定是否落到预期那一侧。
   这不是替代真机验证，是防止拿一个坏尺子去量真机。 */
function selftest() {
  const healthy = {
    ssl_certs_dir: 'yes', ssl_certs_count: '142', ssl_bundle: '/etc/ssl/certs/ca-certificates.crt',
    https_code: '200', https_curl_rc: '0', https_err: '',
    tz_offset: '+0800', tz_zone: 'CST',
    date_local: '2026-12-08 00:30:00', date_utc: '2026-12-07 16:30:00',
    cmd_flock: 'yes', flock_works: 'yes', cmd_usleep: 'yes', cmd_curl: 'yes',
    checkin_version: '0.2.4', checkin_version_rc: '0',
  };
  const broken = {
    ssl_certs_dir: 'no', ssl_certs_count: '0', ssl_bundle: '',
    https_code: '000', https_curl_rc: '60', https_err: 'SSL certificate problem: unable to get local issuer certificate',
    tz_offset: '+0000', tz_zone: 'UTC',
    date_local: '2026-12-07 16:30:00', date_utc: '2026-12-07 16:30:00',
    cmd_flock: 'no', flock_works: 'no', cmd_usleep: 'no', cmd_curl: 'no',
    checkin_version: '', checkin_version_rc: '127',
  };

  const cases = [
    { name: '健康环境', facts: healthy, pkgVersion: '0.2.4', expectHardFail: 0 },
    { name: '证书缺失+时区错+无flock+二进制跑不起来', facts: broken, pkgVersion: '0.2.4', expectHardFail: 'many' },
    { name: '时区偏移错但其它正常', facts: { ...healthy, tz_offset: '+0000' }, pkgVersion: '0.2.4', expectHardFail: 1 },
    { name: 'flock 命令在但加锁失败（B2）', facts: { ...healthy, flock_works: 'no' }, pkgVersion: '0.2.4', expectHardFail: 1 },
    { name: '二进制版本与插件不一致（A3）', facts: { ...healthy, checkin_version: '0.1.1' }, pkgVersion: '0.2.4', expectHardFail: 0, expectSoftFail: 1 },
  ];

  let pass = 0, fail = 0;
  console.log('\n============ checkin-probe 离线自检 ============');
  for (const c of cases) {
    const hardFails = [], softFails = [];
    for (const chk of CHECKS) {
      let r = null;
      try { r = chk.test(c.facts, { pkgVersion: c.pkgVersion }); } catch (e) { r = null; }
      if (r === false) (chk.optional ? softFails : hardFails).push(chk.id);
    }
    let ok;
    if (c.expectHardFail === 'many') ok = hardFails.length >= 5;
    else ok = hardFails.length === c.expectHardFail;
    if (c.expectSoftFail !== undefined) ok = ok && softFails.length === c.expectSoftFail;

    console.log((ok ? '  [PASS] ' : '  [FAIL] ') + c.name);
    console.log('         硬失败 ' + hardFails.length + (hardFails.length ? '：' + hardFails.join(',') : '')
      + '   软失败 ' + softFails.length + (softFails.length ? '：' + softFails.join(',') : ''));
    if (!ok) console.log('         期望硬失败 ' + c.expectHardFail + (c.expectSoftFail !== undefined ? '、软失败 ' + c.expectSoftFail : ''));
    ok ? pass++ : fail++;
  }

  // parseFacts 也要验：混入噪声行、CRLF、空值
  const noisy = 'junk line\r\n@@FACT a=1\r\n  @@FACT b = 2\r\n@@FACT c=\r\n@@FACT d=x=y\r\nXU6J03M6\r\n';
  const f = parseFacts(noisy);
  const pOk = f.a === '1' && f.b === undefined && f.c === '' && f.d === 'x=y';
  console.log((pOk ? '  [PASS] ' : '  [FAIL] ') + 'parseFacts 只认行首 @@FACT、保留空值、值里允许等号');
  if (!pOk) console.log('         实际解析：' + JSON.stringify(f));
  pOk ? pass++ : fail++;

  console.log('\n自检：' + pass + ' 通过 / ' + fail + ' 失败');
  process.exit(fail === 0 ? 0 : 1);
}

/* ---------------------------------------------------------------- 主流程 */
(async () => {
  if (process.argv.includes('--selftest')) return selftest();

  const started = Date.now();
  const result = {
    ok: false,
    at: new Date().toISOString(),
    channel: useSsh ? 'ssh' : 'upload',
    router: ROUTER,
    facts: {},
    checks: [],
    raw: '',
    error: null,
  };

  if (!fs.existsSync(CHROME_BIN) && !useSsh) die('Chromium 不存在: ' + CHROME_BIN);
  if (!fs.existsSync(PROBE_SH)) die('探针脚本不存在: ' + PROBE_SH);

  let ctx = null, page = null;
  try {
    if (useSsh) {
      if (!PASS) die('SSH 通道需要 RPASS（或改用默认的 upload 通道）');
      const r = runViaSsh();
      if (r.status === 255) throw new Error('SSH 连接/认证失败：' + r.stderr.trim().split('\n').slice(-1)[0]);
      if (!r.stdout) throw new Error('SSH 无输出；stderr=' + r.stderr.slice(0, 300));
      result.raw = r.stdout;
      result.facts = parseFacts(r.stdout);
    } else {
      if (!PASS) die('缺少 RPASS 环境变量（登录路由器需要）');
      ctx = await launch(PORT);
      page = await openPage(ctx.browser, 'http://' + ROUTER + '/Main_Login.asp', { width: 1400, height: 1000 });
      await login(page);
      const r = await runViaUpload(page);
      result.raw = r.result;
      result.installLog = String(r.installLog).slice(-1500);
      result.facts = parseFacts(r.result);
      if (!Object.keys(result.facts).length) {
        throw new Error('结果文件里没有 @@FACT 行；/_temp 返回：' + String(r.result).slice(0, 200));
      }
    }

    // 插件版本，用于「二进制版本一致性」断言
    let pkgVersion = null;
    if (page) {
      const v = await fetchText(page, '/_api/checkin_');
      try { pkgVersion = (JSON.parse(v).result || {}).checkin_version || null; } catch (e) {}
    }
    result.pkgVersion = pkgVersion;

    // 逐条断言
    for (const c of CHECKS) {
      let pass = null, err = null;
      try { pass = c.test(result.facts, { pkgVersion }); } catch (e) { err = e.message; }
      result.checks.push({
        id: c.id, label: c.label, why: c.why,
        pass, optional: !!c.optional, error: err,
        actual: result.facts[c.id.replace(/^cmd_/, 'cmd_')] !== undefined
          ? result.facts[c.id] : undefined,
      });
    }

    const hard = result.checks.filter((c) => !c.optional);
    const failed = hard.filter((c) => c.pass === false);
    const unknown = hard.filter((c) => c.pass === null);
    result.ok = failed.length === 0 && unknown.length === 0;
    result.summary = { total: result.checks.length, hard: hard.length, failed: failed.length, unknown: unknown.length };
  } catch (e) {
    result.error = e.message;
    console.error('\n[采集失败] ' + e.message);
  } finally {
    if (page) await page.close().catch(() => {});
    if (ctx) await ctx.close().catch(() => {});
    result.elapsedMs = Date.now() - started;
    fs.writeFileSync(RESULT_FILE, JSON.stringify(result, null, 2));
  }

  /* ---------------------------------------------------------------- 输出 */
  if (!jsonOnly) {
    console.log('\n================ 真机环境探针 ================');
    console.log('通道：' + result.channel + '   耗时：' + (result.elapsedMs / 1000).toFixed(1) + 's');
    if (result.error) {
      console.log('\n采集失败：' + result.error);
    } else {
      const f = result.facts;
      console.log('\n-- 设备 --');
      console.log('  机型     ' + (f.model || '?'));
      console.log('  固件     ' + (f.firmware || '?'));
      console.log('  内核     ' + (f.kernel || '?') + '  (' + (f.arch || '?') + ')');
      console.log('\n-- 时区 --');
      console.log('  本地时间 ' + (f.date_local || '?'));
      console.log('  UTC      ' + (f.date_utc || '?'));
      console.log('  偏移     ' + (f.tz_offset || '?') + '   时区 ' + (f.tz_zone || '?'));
      console.log('\n-- HTTPS / CA --');
      console.log('  /etc/ssl/certs  ' + (f.ssl_certs_dir === 'yes' ? '存在' : '不存在')
        + '，条目 ' + (f.ssl_certs_count || 0));
      console.log('  HTTPS 实连     http_code=' + (f.https_code || '?') + ' rc=' + (f.https_curl_rc || '?'));
      if (f.https_err) console.log('  curl 报错      ' + f.https_err);
      console.log('\n-- 命令 --');
      console.log('  flock  ' + (f.cmd_flock || '?') + '（实测加锁 ' + (f.flock_works || '?') + '）');
      console.log('  usleep ' + (f.cmd_usleep || '?'));
      console.log('  curl   ' + (f.cmd_curl || '?'));
      console.log('\n-- Go 主程序 --');
      console.log('  version = ' + (f.checkin_version || '(空)') + '  rc=' + (f.checkin_version_rc || '?'));

      console.log('\n-- 断言 --');
      for (const c of result.checks) {
        const mark = c.pass === true ? 'PASS' : c.pass === false ? 'FAIL' : 'SKIP';
        console.log('  [' + mark + '] ' + c.label + (c.optional ? '（软）' : ''));
        if (c.pass === false) console.log('         → ' + c.why);
      }
      const s = result.summary;
      console.log('\n结论：' + (result.ok ? '全部硬断言通过' : s.failed + ' 条硬断言失败、' + s.unknown + ' 条无法判定'));
    }
    console.log('\n结果已写入 ' + RESULT_FILE);
  }

  process.exit(result.error ? 2 : (result.ok ? 0 : 1));
})();
