/* 共享工具自检：三个模块都要能跑通 */
const { launch, openPage } = require('./cdp');
const { contrast, passes } = require('./contrast');
const { budget, fastClock, BudgetExceeded } = require('./budget');

(async () => {
  const results = [];
  const check = (name, fn) => {
    try {
      const r = fn();
      results.push({ name, ok: r === true, detail: String(r) });
    } catch (e) {
      results.push({ name, ok: false, detail: e.message.split('\n')[0] });
    }
  };
  const checkAsync = async (name, fn) => {
    try {
      const r = await fn();
      results.push({ name, ok: r === true, detail: String(r) });
    } catch (e) {
      results.push({ name, ok: false, detail: e.message.split('\n')[0] });
    }
  };

  // 1. contrast
  check('contrast 白 vs 纸底 = 1.08', () => contrast('#FFFFFF', '#F7F6F3') === 1.08);
  check('contrast 墨 vs 纸底 = 14.58', () => contrast('#1F2421', '#F7F6F3') === 14.58);
  check('passes 14.58 text', () => passes(14.58, 'text') === true);
  check('passes 1.08 nontext 应失败', () => passes(1.08, 'nontext') === false);
  check('rgb() 输入可用', () => contrast('rgb(31, 36, 33)', '#F7F6F3') === 14.58);

  // 2. budget —— 注意 budget() 是 async，必须 await 才能捕获 rejection
  await checkAsync('budget 超限会抛 BudgetExceeded', async () => {
    try {
      await budget('25分钟', 25 * 60 * 1000, async () => {});
      return false;
    } catch (e) {
      return e instanceof BudgetExceeded;
    }
  });
  await checkAsync('budget 短任务正常放行', async () => {
    const r = await budget('快速任务', 1000, async () => 'ok');
    return r === 'ok';
  });
  check('fastClock 返回可注入源码', () => fastClock(1000).includes('performance.now') === true);

  // 3. cdp 真实启动
  let ctx = null;
  try {
    ctx = await launch(9377);
    const page = await openPage(ctx.browser, 'data:text/html,<title>smoke</title><div id=x>hi</div>');
    const title = await page.eval('document.title');
    check('cdp 打开页面读到 title', () => title === 'smoke');
    const txt = await page.eval('document.getElementById("x").textContent');
    check('cdp 能执行 DOM 查询', () => txt === 'hi');
    await page.close();
    results.push({ name: 'cdp 启动与关闭', ok: true, detail: 'port 9377' });
  } catch (e) {
    results.push({ name: 'cdp 启动', ok: false, detail: e.message.slice(0, 200) });
  } finally {
    if (ctx) await ctx.close();
  }

  const failed = results.filter((r) => !r.ok);
  for (const r of results) console.log((r.ok ? 'PASS' : 'FAIL') + '  ' + r.name + (r.ok ? '' : '  | ' + r.detail));
  console.log('\n' + (results.length - failed.length) + '/' + results.length + ' passed');
  process.exit(failed.length ? 1 : 0);
})();
