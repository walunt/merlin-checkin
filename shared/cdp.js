/* 团队共享 · CDP 驱动层（零依赖）
   ==========================================================================
   用途：所有 Bot 的浏览器自动化测试统一用这一份，不要各自再写。
   依赖：Node >= 22（自带全局 WebSocket），不需要 npm install。
   用法：
     const { launch, openPage, sleep, waitFor } = require('../shared/cdp');
     const ctx = await launch(9300);
     const page = await openPage(ctx.browser, 'file:///path/to/index.html');
     await page.eval('document.title');
     await page.shot('/tmp/a.png');
     await ctx.close();
   ========================================================================== */
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');

const CHROME = process.env.CHROME_BIN ||
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

class CDP {
  constructor(ws) {
    this.ws = ws;
    this.id = 0;
    this.pending = new Map();
    this.handlers = [];
    ws.addEventListener('message', (ev) => {
      const m = JSON.parse(ev.data);
      if (m.id && this.pending.has(m.id)) {
        const { resolve, reject } = this.pending.get(m.id);
        this.pending.delete(m.id);
        m.error ? reject(new Error(JSON.stringify(m.error))) : resolve(m.result);
      } else if (m.method) {
        this.handlers.forEach((h) => h(m));
      }
    });
  }
  send(method, params = {}, sessionId) {
    const id = ++this.id;
    const p = { id, method, params };
    if (sessionId) p.sessionId = sessionId;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.ws.send(JSON.stringify(p));
    });
  }
  on(fn) { this.handlers.push(fn); }
}

async function connect(url) {
  const ws = new WebSocket(url);
  await new Promise((res, rej) => {
    ws.addEventListener('open', res, { once: true });
    ws.addEventListener('error', () => rej(new Error('WebSocket 连接失败: ' + url)), { once: true });
  });
  return new CDP(ws);
}

/* 启动 headless Chrome。port 由调用方指定，避免多个 Bot 抢同一个端口 */
async function launch(port = 9300, userDataDir) {
  const dir = userDataDir || path.join(require('os').tmpdir(), 'dsh-cdp-' + port);
  if (fs.existsSync(dir)) fs.rmSync(dir, { recursive: true, force: true });
  const child = spawn(CHROME, [
    '--headless=new', '--disable-gpu', '--no-first-run',
    '--no-default-browser-check', '--disable-extensions', '--no-sandbox',
    '--disable-dev-shm-usage', '--disable-crash-reporter',
    '--remote-allow-origins=*', '--autoplay-policy=no-user-gesture-required',
    '--allow-file-access-from-files',
    '--window-size=1280,900',
    '--remote-debugging-port=' + port,
    '--user-data-dir=' + dir,
    'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe'] });

  let stderr = '';
  child.stderr.on('data', (d) => { stderr += d.toString(); });

  for (let i = 0; i < 120; i++) {
    await sleep(100);
    try {
      const r = await fetch('http://127.0.0.1:' + port + '/json/version');
      if (r.ok) {
        const v = await r.json();
        const browser = await connect(v.webSocketDebuggerUrl);
        return {
          child, browser, port,
          stderr: () => stderr,
          async close() {
            try { browser.ws.close(); } catch (e) {}
            try { child.kill('SIGKILL'); } catch (e) {}
            try { fs.rmSync(dir, { recursive: true, force: true }); } catch (e) {}
          },
        };
      }
    } catch (e) { /* 还没起来 */ }
  }
  throw new Error('Chrome 启动超时（端口 ' + port + '）\n' + stderr);
}

/* 打开页面。opts: { width, height, inject(在页面脚本前注入的源码), waitFor(就绪表达式) } */
async function openPage(browser, url, opts = {}) {
  const width = opts.width || 1280;
  const height = opts.height || 900;
  const { targetId } = await browser.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await browser.send('Target.attachToTarget', { targetId, flatten: true });
  const send = (m, p) => browser.send(m, p, sessionId);

  await send('Page.enable');
  await send('Runtime.enable');
  await send('Log.enable');
  await send('Network.enable');
  await send('Emulation.setDeviceMetricsOverride', {
    width, height, deviceScaleFactor: 1, mobile: width < 768,
  });

  const errors = [];
  const consoleMsgs = [];
  const requests = [];

  browser.on((m) => {
    if (m.sessionId !== sessionId) return;
    if (m.method === 'Runtime.consoleAPICalled') {
      const type = m.params.type;
      const text = (m.params.args || [])
        .map((a) => (a.value !== undefined ? String(a.value) : (a.description || a.type)))
        .join(' ');
      consoleMsgs.push({ type, text });
      if (type === 'error') errors.push({ kind: 'console.error', text });
    } else if (m.method === 'Runtime.exceptionThrown') {
      const d = m.params.exceptionDetails;
      errors.push({ kind: 'exception', text: (d.exception && d.exception.description) || d.text });
    } else if (m.method === 'Log.entryAdded') {
      const e = m.params.entry;
      if (e.level === 'error') errors.push({ kind: 'log.' + e.source, text: e.text + ' ' + (e.url || '') });
      if (e.level === 'warning') consoleMsgs.push({ type: 'warning', text: e.text });
    } else if (m.method === 'Network.requestWillBeSent') {
      requests.push(m.params.request.url);
    }
  });

  if (opts.inject) {
    await send('Page.addScriptToEvaluateOnNewDocument', { source: opts.inject });
  }

  await send('Page.navigate', { url });

  const readyExpr = opts.waitFor || 'document.readyState === "complete"';
  for (let i = 0; i < 200; i++) {
    await sleep(50);
    try {
      if (await evalJs({ send }, readyExpr)) break;
    } catch (e) { /* 还在加载 */ }
  }

  const page = {
    send, errors, consoleMsgs, requests, targetId,
    eval: (expr) => evalJs(page, expr),
    async shot(file) {
      const r = await send('Page.captureScreenshot', { format: 'png' });
      fs.mkdirSync(path.dirname(file), { recursive: true });
      fs.writeFileSync(file, Buffer.from(r.data, 'base64'));
      return file;
    },
    async key(key, code, keyCode) {
      await send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key, code, windowsVirtualKeyCode: keyCode });
      await send('Input.dispatchKeyEvent', { type: 'keyUp', key, code, windowsVirtualKeyCode: keyCode });
    },
    async click(x, y) {
      await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
      await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
    },
    async close() {
      try { await browser.send('Target.closeTarget', { targetId }); } catch (e) {}
    },
  };
  return page;
}

async function evalJs(page, expr) {
  const r = await page.send('Runtime.evaluate', {
    expression: expr, returnByValue: true, awaitPromise: true, userGesture: true,
  });
  if (r.exceptionDetails) {
    const d = r.exceptionDetails;
    throw new Error('页面执行异常: ' + ((d.exception && d.exception.description) || d.text));
  }
  return r.result.value;
}

async function waitFor(page, expr, timeoutMs = 5000, label = expr) {
  const t0 = Date.now();
  while (Date.now() - t0 < timeoutMs) {
    if (await evalJs(page, expr)) return Date.now() - t0;
    await sleep(50);
  }
  throw new Error('等待超时: ' + label);
}

module.exports = { launch, openPage, evalJs, waitFor, sleep, CHROME };
