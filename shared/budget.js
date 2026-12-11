/* 团队共享 · 时间预算守卫
   ==========================================================================
   教训来源：测试工程师为了验证「25 分钟误差 <=2 秒」，写了脚本真的等满 25 分钟。
   从用户角度这与卡死无异。任何超过 60 秒的实时等待都必须显式申报理由。

   规则：
   1. 单条验证超过 60 秒 → 必须先换方法（伪造时钟 / 缩小样本 / 用已有证据）。
   2. 确实必须真实等待 → 用 budget() 包裹，它会打印进度，并且超过上限直接抛错。
   3. 多个验证累加不得超过 MAX_TOTAL_MS。

   用法：
     const { budget, fastClock, MAX_TOTAL_MS } = require('../shared/budget');
     await budget('真实 25 分钟归零', 2700000, async () => { ... });  // 会抛错并提示改用 fastClock
     // 正确做法：
     await page.eval(fastClock(1000));   // 虚拟时间加速 1000 倍
   ========================================================================== */

const MAX_SINGLE_MS = 60 * 1000;
const MAX_TOTAL_MS = 3 * 60 * 1000;

let totalUsed = 0;

class BudgetExceeded extends Error {
  constructor(label, requestedMs) {
    super(
      '时间预算超限：「' + label + '」请求 ' + Math.round(requestedMs / 1000) + ' 秒，' +
      '超过单次上限 ' + MAX_SINGLE_MS / 1000 + ' 秒。\n' +
      '请改用替代方法，不要真的等待：\n' +
      '  - 计时类验证：用 shared/budget 的 fastClock() 加速 performance.now\n' +
      '  - 超时类验证：缩小样本或用已有证据推算\n' +
      '  - 如果确实必须真实等待，先向用户申报理由，再临时调高上限'
    );
    this.name = 'BudgetExceeded';
    this.label = label;
    this.requestedMs = requestedMs;
  }
}

async function budget(label, estimatedMs, fn) {
  if (estimatedMs > MAX_SINGLE_MS) throw new BudgetExceeded(label, estimatedMs);
  if (totalUsed + estimatedMs > MAX_TOTAL_MS) {
    throw new BudgetExceeded(label + '（累计超限）', totalUsed + estimatedMs);
  }
  const t0 = Date.now();
  try {
    return await fn();
  } finally {
    const used = Date.now() - t0;
    totalUsed += used;
    if (used > 5000) {
      console.log('[budget] ' + label + ' 实耗 ' + (used / 1000).toFixed(1) + 's，累计 ' + (totalUsed / 1000).toFixed(1) + 's');
    }
  }
}

/* 返回一段注入页面的源码：把 performance.now 加速 scale 倍。
   scale=1000 时，25 分钟虚拟时长 = 1.5 秒真实时间。
   不改项目代码、不伪造状态，走的是真实状态机的 COMPLETE 路径。 */
function fastClock(scale = 1000) {
  return '(() => {\n' +
    '  const real = performance.now.bind(performance);\n' +
    '  const t0 = real();\n' +
    '  const SCALE = ' + scale + ';\n' +
    '  performance.now = () => t0 + (real() - t0) * SCALE;\n' +
    '  try { Date.now = () => Math.floor(t0 + (real() - t0) * SCALE); } catch (e) {}\n' +
    '})();';
}

module.exports = { budget, fastClock, BudgetExceeded, MAX_SINGLE_MS, MAX_TOTAL_MS };
