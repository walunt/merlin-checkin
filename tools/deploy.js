/* 路由器插件自动部署与验证工具
   ==========================================================================
   用途：把插件包自动上传到 RT-AX86U 并完成安装验证，供团队所有 Bot 使用。
   依赖：shared/cdp.js、Chromium（CHROME_BIN 环境变量或默认路径）
   用法：node deploy.js <tar.gz路径> [--verify]
   ========================================================================== */
const path = require('path');
const fs = require('fs');
const { launch, openPage, sleep } = require('../shared/cdp');
const { judgeApiResult } = require('./lib/api-judge');

require('./lib/env')();   // 本地凭据：读 .secrets/router.env（不进仓库）

const ROUTER = process.env.ROUTER_IP;
const USER = process.env.RUSER;
const PASS = process.env.RPASS || process.env.DSH_SECRET_ROUTER_RPASS;

/* 路由器地址与登录名一律从环境变量读：仓库里不写任何内网信息 */
if (!ROUTER) { console.error('缺少 ROUTER_IP（路由器地址）'); process.exit(2); }
if (!USER) { console.error('缺少 RUSER（路由器登录名）'); process.exit(2); }

const CHROME_BIN = process.env.CHROME_BIN ||
  '/tmp/pw-cache/chromium-1248/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';

if (!PASS) { console.error('缺少凭据：设置 RPASS 或 DSH_SECRET_ROUTER_RPASS'); process.exit(2); }
if (!fs.existsSync(CHROME_BIN)) { console.error('Chromium 不存在: ' + CHROME_BIN); process.exit(2); }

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
  if (url.indexOf('Main_Login') >= 0) throw new Error('登录失败，仍在登录页');
  return url;
}

async function uploadAndInstall(page, tarPath) {
  const b64 = fs.readFileSync(tarPath).toString('base64');
  const fname = path.basename(tarPath);
  const up = await page.eval(`(async function(){
    const bin = atob("${b64}");
    const arr = new Uint8Array(bin.length);
    for (let i=0;i<bin.length;i++) arr[i]=bin.charCodeAt(i);
    const f = new File([arr], ${JSON.stringify(fname)}, {type:"application/gzip"});
    const fd = new FormData(); fd.append(${JSON.stringify(fname)}, f);
    const r = await fetch("/_upload", {method:"POST", body:fd});
    return { status:r.status, text:(await r.text()).slice(0,200) };
  })()`);
  if (up.status !== 200) throw new Error('上传失败: ' + JSON.stringify(up));

  const inst = await page.eval(`fetch("/_api/",{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},
    body: JSON.stringify({id: 90001, method:"ks_tar_install.sh", params:[], fields:{soft_name:${JSON.stringify(fname)}}}),
    credentials:"include"}).then(function(r){return r.text()})`);
  return { upload: up, install: inst };
}

async function callApi(page, method, params, timeoutMs = 12000) {
  const body = JSON.stringify({ id: 80000 + Math.floor(Math.random() * 1000), method, params, fields: '' });
  const expr = '(async function(){'
    + 'const p = fetch("/_api/",{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},body:'
    + JSON.stringify(body) + ',credentials:"include"}).then(function(r){return r.text()});'
    + 'const t = new Promise(function(res){setTimeout(function(){res("__TIMEOUT__")},' + timeoutMs + ')});'
    + 'return await Promise.race([p, t]);'
    + '})()';
  try { return await page.eval(expr); } catch (e) { return 'ERR:' + e.message.slice(0, 100); }
}

async function getVersion(page, module) {
  const r = await page.eval('fetch("/_api/' + module + '_",{credentials:"include"}).then(function(x){return x.text()})');
  try {
    const j = JSON.parse(r);
    const arr = j.result;
    if (Array.isArray(arr) && arr[0]) return arr[0][module + '_version'] || null;
  } catch (e) {}
  return null;
}

(async () => {
  const tarPath = process.argv[2];
  if (!tarPath || !fs.existsSync(tarPath)) { console.error('用法: node deploy.js <tar.gz>'); process.exit(2); }
  const doVerify = process.argv.includes('--verify');
  const module = path.basename(tarPath).replace(/\.tar\.gz$/, '');

  const result = { ok: false, module, tar: tarPath, steps: [] };
  const log = (k, v) => { result.steps.push({ k, v }); console.log('[' + k + '] ' + (typeof v === 'string' ? v.slice(0, 200) : JSON.stringify(v))); };

  const ctx = await launch(9470);
  try {
    const page = await openPage(ctx.browser, 'http://' + ROUTER + '/Main_Login.asp', { width: 1400, height: 1000 });
    log('login', await login(page));

    const before = await getVersion(page, module);
    log('version_before', before);

    const r = await uploadAndInstall(page, tarPath);
    log('upload', r.upload);
    log('install_call', r.install);

    // 等待安装完成。
    //
    // 两个坑（tools/README.md 第 3、4 条已写明，这里之前没遵守）：
    //   1. 插件离线安装日志是 /_temp/soft_log.txt，不是 soft_install_log.txt。
    //      后者是软件中心自身的日志，停在软件中心上次升级的时间，拿它判断必然误判。
    //   2. 不能只看有没有 XU6J03M6——soft_log.txt 里本来就留着上一次的完整日志
    //      （含结束符），第一轮轮询就会命中旧内容。必须「内容变了 + 有结束符」。
    const LOG_URL = '/_temp/soft_log.txt';
    const getLog = () => page.eval('fetch("' + LOG_URL + '?_="+Date.now(),{credentials:"include"}).then(function(r){return r.text()})');
    const logBefore = String((await getLog()) || '');

    let installLog = '';
    let installed = false;
    for (let i = 0; i < 15; i++) {
      await sleep(4000);
      installLog = String((await getLog()) || '');
      const changed = installLog !== logBefore;
      const finished = installLog.indexOf('XU6J03M6') >= 0;
      // 变了 + 结束符 = 这一轮装完；再确认是成功而不是失败
      if (changed && finished) {
        installed = installLog.indexOf('离线安装插件成功') >= 0;
        break;
      }
    }
    const after = await getVersion(page, module);
    log('version_after', after);
    log('install_log_tail', String(installLog).slice(-600));
    result.installed = installed || !!(after && after !== before);
    result.version_before = before;
    result.version_after = after;

    if (doVerify && result.installed) {
      result.api = {};
      for (const c of [['presets', ['presets']], ['results', ['results']], ['status', ['status']]]) {
        result.api[c[0]] = await callApi(page, module + '_tasks.sh', c[1]);
        log('api_' + c[0], result.api[c[0]]);
      }
      result.api.status_script = await callApi(page, module + '_status.sh', ['status']);
      log('api_status_script', result.api.status_script);

      // 判定统一走 lib/api-judge，与 verify-only.js 同一份逻辑，避免漂移。
      // 旧写法用子串匹配 '-8'，会被 "<meta charset=utf-8>" 的尾部误触发。
      const bad = Object.entries(result.api)
        .map(([k, v]) => [k, judgeApiResult(v)])
        .filter(([, r]) => !r.ok);
      result.api_ok = bad.length === 0;
      if (bad.length) log('api_failures', bad.map(([k, r]) => k + ':' + (r.reason || r.code)).join(' | '));
    }

    result.ok = result.installed && (doVerify ? result.api_ok : true);
    await page.close();
  } catch (e) {
    result.error = e.message;
    console.error('部署失败:', e.message);
  } finally {
    await ctx.close();
    fs.writeFileSync('/tmp/deploy-result.json', JSON.stringify(result, null, 2));
    console.log('\n结果已写入 /tmp/deploy-result.json');
    console.log('部署' + (result.ok ? '成功' : '失败'));
    process.exit(result.ok ? 0 : 1);
  }
})();
