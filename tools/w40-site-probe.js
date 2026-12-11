/* W40 · smzdm 站点只读检查（真实浏览器）
   ==========================================================================
   目的：不执行签到，判定「该账号今天在 smzdm 是否已签到」。

   原理（docs/10-现状与问题.md §2.6 + probe/FINDINGS.md 实测）：
     GET https://zhiyou.smzdm.com/user/checkin/jsonp_checkin
       - 账号今天已签到 → 走「查询」分支：error_code:0 + data(checkin_num/add_point…)
       - 今天未签到    → 走「签到」分支：error_code:110202（要求验证码，动作不生效）
       - error_code:1  → 缺 Referer 或 Cookie/头异常
     两种不同响应即可区分状态，且未签到分支只会失败、不会替我们签到，
     所以单次探测是无副作用的只读检查。只探一次，不循环重试（避免触发风控）。

   Referer 必须恰为 https://www.smzdm.com/（docs/10 §2.4 对照实验）；
   zhiyou 页同源 fetch 默认会把 zhiyou 地址当 Referer，故用 CDP Fetch
   拦截该请求并覆盖 Referer。UA 统一覆盖为桌面 Chrome，页面与请求一致。

   注意：Network/Page/Runtime/Fetch 等领域必须在 page session 上发送
   （浏览器级连接只有 Target/Browser 域，直接 send 会报 'wasn't found'）。

   凭据：Cookie 文件由 env COOKIE_FILE 指定（默认
   <家目录>/smzdm_cookie_header.txt）。
   严禁把 Cookie 值打到终端、日志或结果文件。

   用法：  CHROME_BIN=... node tools/w40-site-probe.js
   退出码：0 = 有结论（already_signed_today / not_signed_today）
           1 = Cookie 失效（站点未登录）
           2 = 无法判定 / 环境问题
   结果：  /tmp/w40-site-probe-result.json
   ========================================================================== */
const fs = require('fs');
const { launch, sleep } = require('../shared/cdp');

const COOKIE_FILE = process.env.COOKIE_FILE || '<家目录>/smzdm_cookie_header.txt';
const OUT = '/tmp/w40-site-probe-result.json';
const DESKTOP_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
const REFERER = 'https://www.smzdm.com/';
const PORT = Number(process.env.CDP_PORT || 9483);

function finish(out, code) {
  try { fs.writeFileSync(OUT, JSON.stringify(out, null, 2)); } catch (e) {}
  console.log(JSON.stringify(out, null, 2));
  process.exit(code);
}

function parseCookieFile(file) {
  let t;
  try { t = fs.readFileSync(file, 'utf8'); } catch (e) { return null; }
  t = t.replace(/\r/g, '').replace(/^Cookie:\s*/i, '').trim();
  if (!t) return null;
  const pairs = t.split(';').map((p) => p.trim()).filter(Boolean);
  const out = [];
  for (const p of pairs) {
    const i = p.indexOf('=');
    if (i <= 0) continue;
    out.push({ name: p.slice(0, i).trim(), value: p.slice(i + 1).trim() });
  }
  return out.length ? out : null;
}

(async () => {
  const cookies = parseCookieFile(COOKIE_FILE);
  if (!cookies) finish({ ok: false, error: '无法解析 Cookie 文件: ' + COOKIE_FILE, at: new Date().toISOString() }, 2);
  const userField = (cookies.find((c) => c.name === 'user') || {}).value || '';

  let ctx = null;
  try {
    ctx = await launch(PORT);

    /* 1) 建页面会话（Network/Page/Runtime/Fetch 域在 page session 上发送） */
    const { targetId } = await ctx.browser.send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await ctx.browser.send('Target.attachToTarget', { targetId, flatten: true });
    const send = (m, p) => ctx.browser.send(m, p, sessionId);
    await send('Network.enable');
    await send('Page.enable');
    await send('Runtime.enable');
    await send('Emulation.setUserAgentOverride', { userAgent: DESKTOP_UA });

    /* 2) 会话级注入 Cookie（.smzdm.com 覆盖所有子域） */
    for (const c of cookies) {
      await send('Network.setCookie', {
        name: c.name, value: c.value,
        domain: '.smzdm.com', path: '/', secure: true, httpOnly: true,
      });
    }

    /* 3) www.smzdm.com 登录态旁证（同一会话，先导航过去，只读） */
    async function gotoAndReady(url, maxMs = 12000) {
      await send('Page.navigate', { url });
      const deadline = Date.now() + maxMs;
      let lastUrl = '';
      while (Date.now() < deadline) {
        await sleep(100);
        try {
          const r = await send('Runtime.evaluate', {
            expression: 'document.readyState + "|" + location.href', returnByValue: true,
          });
          const v = r.result && r.result.value;
          if (typeof v === 'string' && v.indexOf('complete') === 0) { lastUrl = v.split('|').slice(1).join('|'); break; }
        } catch (e) { /* 还在加载 */ }
      }
      return lastUrl;
    }

    await gotoAndReady('https://www.smzdm.com/');
    let wwwSignals = null;
    try {
      const expr = '(function(){'
        + 'var t=document.body?document.body.innerText:"";'
        + 'return {'
        + 'len:t.length,'
        + 'hasUser:' + (userField ? 't.indexOf(' + JSON.stringify(userField) + ')>=0' : 'false') + ','
        + 'hasNick:t.indexOf("核桃虫")>=0,'
        + 'hasLoginWord:/登录/.test(t),'
        + 'head:t.slice(0,80)'
        + '};})()';
      const r = await send('Runtime.evaluate', { expression: expr, returnByValue: true });
      wwwSignals = r.result && r.result.value;
    } catch (e) { wwwSignals = { error: String(e.message).slice(0, 120) }; }
    const loggedIn = !!(wwwSignals && (wwwSignals.hasUser || wwwSignals.hasNick));

    /* 4) 用 Network.setExtraHTTPHeaders 给该页所有请求统一带 Referer（比 Fetch 拦截可靠） */
    let fetchEnabled = false;
    let refererOverridden = false;
    try {
      await send('Network.setExtraHTTPHeaders', { headers: { Referer: REFERER } });
      fetchEnabled = true;
      refererOverridden = true;
    } catch (e) { /* 退化为默认 Referer，结果里标注 */ }

    /* 5) 导航到 zhiyou 同源上下文，单次 fetch 探测（超时最多重试 1 次，两态下均无副作用） */
    const pageUrl = await gotoAndReady('https://zhiyou.smzdm.com/user/checkin/');

    let raw = '';
    for (let attempt = 1; attempt <= 2; attempt++) {
      let attemptRaw = '';
      try {
        const r = await send('Runtime.evaluate', {
          expression: '(async function(){try{'
            + 'var req=fetch("/user/checkin/jsonp_checkin?_="+Date.now(),{credentials:"include",cache:"no-store"});'
            + 'var t=new Promise(function(res){setTimeout(function(){res(null)},18000)});'
            + 'var w=await Promise.race([req,t]);'
            + 'if(!w)return JSON.stringify({timeout:true});'
            + 'var txt=await w.text();'
            + 'return JSON.stringify({status:w.status,text:txt.slice(0,2000)});'
            + '}catch(e){return JSON.stringify({error:String(e)})}})()',
          awaitPromise: true, returnByValue: true,
        });
        if (r.exceptionDetails) {
          const d = r.exceptionDetails;
          attemptRaw = JSON.stringify({ pageException: (d.exception && d.exception.description) || d.text });
        } else {
          attemptRaw = String((r.result && r.result.value) || '');
        }
      } catch (e) { attemptRaw = JSON.stringify({ evalError: String(e.message).slice(0, 200) }); }

      raw = attemptRaw;
      const timedOut = (() => { try { return JSON.parse(attemptRaw).timeout === true; } catch (e) { return false; } })();
      if (!timedOut) break;
      if (attempt === 1) await sleep(800);
    }

    /* 6) 判定 */
    const probe = { verdict: 'inconclusive' };
    try {
      const p = JSON.parse(raw);
      if (p.timeout) { probe.verdict = 'inconclusive'; probe.note = 'jsonp 请求 15s 超时'; }
      else if (p.error) { probe.verdict = 'inconclusive'; probe.note = 'fetch 异常: ' + p.error; }
      else if (p.pageException !== undefined) { probe.verdict = 'inconclusive'; probe.note = '页面执行异常'; }
      else {
        probe.httpStatus = p.status;
        probe.rawHead = String(p.text).slice(0, 300);
        try {
          const j = JSON.parse(p.text);
          probe.errorCode = j.error_code;
          probe.errorMsg = typeof j.error_msg === 'string' ? j.error_msg : JSON.stringify(j.error_msg).slice(0, 160);
          if (j.data && typeof j.data === 'object' && !Array.isArray(j.data)) {
            probe.data = {
              checkin_num: j.data.checkin_num,
              add_point: j.data.add_point,
              continue_checkin_days: j.data.continue_checkin_days,
              point: j.data.point,
            };
          } else {
            probe.data = j.data == null ? null : '(array/空)';
          }
          const code = String(j.error_code);
          if (code === '0') probe.verdict = 'already_signed_today';
          else if (code === '110202' || /验证码/.test(probe.errorMsg || '')) probe.verdict = 'not_signed_today';
          else if (code === '11111' || /请先登录/.test(probe.errorMsg || '')) probe.verdict = 'cookie_invalid';
          else if (code === '1') { probe.verdict = 'inconclusive_headers'; probe.note = '缺 Referer 或头异常（error_code:1 数据错误）'; }
          else probe.note = '未识别的 error_code';
        } catch (e2) {
          probe.verdict = 'inconclusive';
          probe.note = '响应非 JSON: ' + e2.message.slice(0, 100);
        }
      }
    } catch (e) {
      probe.verdict = 'inconclusive';
      probe.note = '解析失败: ' + e.message.slice(0, 120);
      probe.rawHead = String(raw).slice(0, 300);
    }

    try { await ctx.browser.send('Target.closeTarget', { targetId }); } catch (e) {}

    const out = {
      ok: probe.verdict === 'already_signed_today' || probe.verdict === 'not_signed_today',
      at: new Date().toISOString(),
      endpoint: 'GET https://zhiyou.smzdm.com/user/checkin/jsonp_checkin（单次只读探测）',
      fetchEnabled,
      refererForced: fetchEnabled ? REFERER : null,
      refererOverridden,
      pageUrl,
      www: { loggedIn, signals: wwwSignals },
      probe,
    };
    await ctx.close();
    finish(out, out.ok ? 0 : (probe.verdict === 'cookie_invalid' ? 1 : 2));
  } catch (e) {
    if (ctx) { try { await ctx.close(); } catch (e2) {} }
    finish({ ok: false, error: '探测异常: ' + e.message.slice(0, 200), at: new Date().toISOString() }, 2);
  }
})();
