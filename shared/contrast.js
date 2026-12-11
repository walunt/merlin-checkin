/* 团队共享 · WCAG 对比度计算
   ==========================================================================
   为什么要有这一份：测试首轮漏掉对比度维度，美术与测试各自实现了一遍公式。
   统一用这个，别再各写一份。
   用法：
     const { contrast, ratio, passes } = require('../shared/contrast');
     contrast('#1F2421', '#F7F6F3')   // => 14.58
     passes(14.58, 'text')            // => true  (正文阈值 4.5)
     passes(14.58, 'nontext')         // => true  (非文本阈值 3)
   ========================================================================== */

function toRgb(input) {
  if (Array.isArray(input)) return input;
  let s = String(input).trim();
  const m = s.match(/^rgba?\(([^)]+)\)$/i);
  if (m) return m[1].split(',').slice(0, 3).map((v) => parseFloat(v));
  s = s.replace('#', '');
  if (s.length === 3) s = s.split('').map((c) => c + c).join('');
  return [0, 2, 4].map((i) => parseInt(s.slice(i, i + 2), 16));
}

/* WCAG 2.1 相对亮度 */
function luminance(input) {
  const c = toRgb(input).map((v) => v / 255).map((v) =>
    v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4));
  return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}

/* 对比度，返回保留两位小数的数值 */
function contrast(a, b) {
  const [x, y] = [luminance(a), luminance(b)].sort((m, n) => n - m);
  return Math.round(((x + 0.05) / (y + 0.05)) * 100) / 100;
}

const THRESHOLDS = {
  text: 4.5,      // WCAG AA 正文
  largeText: 3.0, // WCAG AA 大字（>=18.66px 粗体 或 >=24px）
  nontext: 3.0,   // WCAG AA 非文本（焦点环、图标、边框）
};

function passes(ratio, kind = 'text') {
  return ratio >= (THRESHOLDS[kind] ?? 4.5);
}

/* 批量检查：[{ label, fg, bg, kind }] */
function audit(items) {
  return items.map((it) => {
    const r = contrast(it.fg, it.bg);
    const kind = it.kind || 'text';
    return {
      label: it.label,
      fg: it.fg, bg: it.bg, kind,
      ratio: r,
      threshold: THRESHOLDS[kind] ?? 4.5,
      pass: passes(r, kind),
    };
  });
}

module.exports = { contrast, luminance, passes, audit, THRESHOLDS, toRgb };
