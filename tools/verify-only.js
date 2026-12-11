/* 只做验证，不安装：对已安装的插件调用所有网页接口 */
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

const MODULE = process.env.MODULE || 'checkin';

async function callApi(page, method, params, timeoutMs = 12000) {
  const body = JSON.stringify({ id: 80000 + Math.floor(Math.random() * 1000), method, params, fields: '' });
  const expr = '(async function(){'
    + 'const p = fetch("/_api/",{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},body:'
    + JSON.stringify(body) + ',credentials:"include"}).then(function(r){return r.text()});'
    + 'const t = new Promise(function(res){setTimeout(function(){res("__TIMEOUT__")},' + timeoutMs + ')});'
    + 'return await Promise.race([p, t]);'
    + '})()';
  try { return await page.eval(expr); } catch (e) { return 'ERR:' + e.message.slice(0, 120); }
}

(async () => {
  const out = { ok: false, module: MODULE, api: {} };
  const ctx = await launch(9471);
  try {
    const page = await openPage(ctx.browser, 'http://' + ROUTER + '/Main_Login.asp', { width: 1400, height: 1000 });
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

    const ver = await page.eval('fetch("/_api/' + MODULE + '_",{credentials:"include"}).then(function(x){return x.text()})');
    out.version = ver;

    out.api.presets = await callApi(page, MODULE + '_tasks.sh', ['presets']);
    out.api.results = await callApi(page, MODULE + '_tasks.sh', ['results']);
    out.api.dump = await callApi(page, MODULE + '_tasks.sh', ['dump']);
    out.api.status_script = await callApi(page, MODULE + '_status.sh', ['status']);

    // 判定统一走 lib/api-judge：先解析 JSON 取 result，解析不了才退回整串匹配。
    // 绝不能用子串匹配——失败任务的 message 里引用了对方网页 HTML，
    // "<meta charset=utf-8>" 的尾部 "-8" 会让正常接口被误判成「无回传」。
    const bad = [];
    for (const [k, v] of Object.entries(out.api)) {
      const r = judgeApiResult(v);
      if (!r.ok) bad.push(k + ':' + (r.reason || r.code));
    }
    out.failures = bad;
    out.ok = bad.length === 0;
    await page.close();
  } catch (e) {
    out.error = e.message;
  } finally {
    await ctx.close();
    fs.writeFileSync('/tmp/verify-result.json', JSON.stringify(out, null, 2));
    console.log(JSON.stringify(out, null, 2));
    process.exit(out.ok ? 0 : 1);
  }
})();
