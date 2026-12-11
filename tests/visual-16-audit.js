#!/usr/bin/env node
/* 美术总监 · 1.6 视觉验收：全量前景/背景组合对比度审计
 * 只用 shared/contrast.js 的 audit()，不自写公式。
 * 所有取色来自真机实际渲染（docs/shots/1.6-visual/measure.json、probe2.json）
 * 半透明底色先按「与下层底色合成」算出实际像素色，再参与对比。 */
const path = require('path');
const fs = require('fs');
const { audit, contrast } = require('../shared/contrast.js');

const OUT = path.join(__dirname, '../docs/shots/1.6-visual/audit-16.json');

/* ---- 真机实测底色（rgb 数组）---- */
const TD = '#475A5F';        // .FormTable td 底色（任务行、编辑器、提示都在它上面）
const TH = '#2F3A3E';        // .FormTable th / .ck_table th 底色
const TITLE = '#4D595D';     // FormTitle 标题条 / SimpleNote 区实测底色
const BODY = '#21333E';      // body 底色
const BLACK = '#000000';

/* 0.18 / 0.15 / 0.08 白或黑叠在 TD 上的合成色 */
function over(fg, alpha, bg) {
  const p = (s) => [1, 3, 5].map((i) => parseInt(s.slice(i, i + 2), 16));
  const a = p(fg), b = p(bg);
  const m = a.map((v, i) => Math.round(v * alpha + b[i] * (1 - alpha)));
  return '#' + m.map((v) => v.toString(16).padStart(2, '0')).join('').toUpperCase();
}

const B_OK = over('#3CB46E', 0.18, TD);       // rgba(60,180,110,.18)
const B_ALREADY = over('#5AA0DC', 0.18, TD);  // rgba(90,160,220,.18)
const B_FAIL = over('#DC5A5A', 0.18, TD);     // rgba(220,90,90,.18)
const B_NEVER = over('#A0A0A0', 0.15, TD);    // rgba(160,160,160,.15)
const HOVER = over('#FFFFFF', 0.04, TD);      // tr:hover
const HIST = over('#000000', 0.18, TD);       // 历史展开行
const INPUT = over('#000000', 0.22, TD);      // 编辑器输入框
const BTN = over('#FFFFFF', 0.08, TD);        // .ck_btn
const BTN_HOVER = over('#FFFFFF', 0.15, TD);

const items = [
  /* ===== 表头（当前实现：被固件 .FormTable thead th 抢走颜色） ===== */
  { label: '表头文字·现状(黑字被固件规则抢走)', fg: '#000000', bg: TH, kind: 'text' },
  { label: '表头文字·应改为白字', fg: '#FFFFFF', bg: TH, kind: 'text' },

  /* ===== 任务行正文 ===== */
  { label: '任务名(主文)', fg: '#FFFFFF', bg: TD, kind: 'text' },
  { label: '任务副行 .ck_url(次文)', fg: '#a8b6bc', bg: TD, kind: 'text' },
  { label: '任务副行·悬停行底', fg: '#a8b6bc', bg: HOVER, kind: 'text' },
  { label: '下次执行 .ck_plan_on', fg: '#cfe4ea', bg: TD, kind: 'text' },
  { label: '下次执行·已停用 .ck_plan_off', fg: '#c3d0d4', bg: TD, kind: 'text' },
  { label: '下次执行·等待重试 .ck_plan_retry', fg: '#f5cf8a', bg: TD, kind: 'text' },
  { label: '今日已完成 .ck_plan_done 11px', fg: '#7fe6b4', bg: TD, kind: 'text' },

  /* ===== 徽章：设计值 vs 真实现状 ===== */
  { label: '徽章·成功 设计值', fg: '#4ecb8d', bg: B_OK, kind: 'text' },
  { label: '徽章·已签到 设计值', fg: '#6cb6f0', bg: B_ALREADY, kind: 'text' },
  { label: '徽章·失败 设计值', fg: '#ef7d7d', bg: B_FAIL, kind: 'text' },
  { label: '徽章·尚未执行 设计值', fg: '#9aa7ad', bg: B_NEVER, kind: 'text' },
  { label: '徽章·现状(全部被染成 #FFCC00 on #475a5f)', fg: '#FFCC00', bg: TD, kind: 'text' },

  /* ===== 链接：设计值 / 真实现状 / 四套皮肤 ===== */
  { label: '链接 .ck_link 设计值 ASUSWRT', fg: '#7fd0e8', bg: TD, kind: 'text' },
  { label: '链接 .ck_link 现状(白字，皮肤色全失效)', fg: '#FFFFFF', bg: TD, kind: 'text' },
  { label: '危险链接 删除 设计值', fg: '#ef7d7d', bg: TD, kind: 'text' },
  { label: '链接 ROG #f08a9c', fg: '#f08a9c', bg: TD, kind: 'text' },
  { label: '链接 TUF #e0b060', fg: '#e0b060', bg: TD, kind: 'text' },
  { label: '链接 TS #5ae6d4', fg: '#5ae6d4', bg: TD, kind: 'text' },

  /* ===== 提示与状态 ===== */
  { label: '提示 .ck_hint 设计值', fg: '#8a979d', bg: TD, kind: 'text' },
  { label: '提示 .ck_hint 现状(被染黄)', fg: '#FFCC00', bg: TD, kind: 'text' },
  { label: '状态行 #checkin_status(黄)', fg: '#FFCC00', bg: TD, kind: 'text' },
  { label: '状态行 若改中性色 #cfe4ea', fg: '#cfe4ea', bg: TD, kind: 'text' },
  { label: '空态 .ck_empty', fg: '#93a3aa', bg: TD, kind: 'text' },
  { label: '空态 建议 #b9c6cc', fg: '#b9c6cc', bg: TD, kind: 'text' },

  /* ===== 历史展开 ===== */
  { label: '历史行正文(白)', fg: '#FFFFFF', bg: HIST, kind: 'text' },
  { label: '历史头 .ck_hist_head', fg: '#cfdade', bg: HIST, kind: 'text' },
  { label: '历史时间 .ck_hist_time', fg: '#c3d0d4', bg: HIST, kind: 'text' },
  { label: '历史状态 .ck_hist_st', fg: '#dfe8eb', bg: HIST, kind: 'text' },
  { label: '历史消息 .ck_hist_msg', fg: '#dfe8eb', bg: HIST, kind: 'text' },

  /* ===== 编辑器 ===== */
  { label: '编辑器分组标题 h3 #FFFFFF', fg: '#FFFFFF', bg: TD, kind: 'text' },
  { label: '字段标签 .ck_field label', fg: '#b9c6cc', bg: TD, kind: 'text' },
  { label: '输入值 #e6eef1 on 输入框底', fg: '#e6eef1', bg: INPUT, kind: 'text' },
  { label: '占位符 placeholder(默认灰)', fg: '#8a979d', bg: INPUT, kind: 'text' },
  { label: '周几多选 .ck_week_box label', fg: '#cfdade', bg: TD, kind: 'text' },

  /* ===== 按钮 ===== */
  { label: '.ck_btn 文字', fg: '#e6eef1', bg: BTN, kind: 'text' },
  { label: '.ck_btn 文字·悬停', fg: '#e6eef1', bg: BTN_HOVER, kind: 'text' },
  { label: '.ck_btn_primary 文字', fg: '#bfeaf7', bg: BTN, kind: 'text' },

  /* ===== 标题区 ===== */
  { label: 'FormTitle 标题 16px 白字', fg: '#FFFFFF', bg: TITLE, kind: 'text' },
  { label: 'SimpleNote 说明文字', fg: '#FFFFFF', bg: TITLE, kind: 'text' },
  { label: '表单分组标题条 白字(渐变浅端 #92A0A5)', fg: '#FFFFFF', bg: '#92A0A5', kind: 'text' },
  { label: '表单分组标题条 白字(渐变深端 #66757C)', fg: '#FFFFFF', bg: '#66757C', kind: 'text' },

  /* ===== 非文本：焦点指示 / 开关 / 边框 ===== */
  { label: '焦点环·链接(现状 outline:none，视为 1.00)', fg: TD, bg: TD, kind: 'nontext' },
  { label: '输入框聚焦边框 #7fd0e8 vs 外侧底色', fg: '#7fd0e8', bg: TD, kind: 'nontext' },
  { label: '输入框默认边框 rgba(255,255,255,.2) 合成 vs 底色', fg: over('#FFFFFF', 0.2, TD), bg: TD, kind: 'nontext' },
  { label: '开关·开 蓝条 vs 行底色', fg: '#279FD9', bg: TD, kind: 'nontext' },
  { label: '开关·关 灰条 vs 行底色', fg: '#717171', bg: TD, kind: 'nontext' },
  { label: '开关滑块 白 vs 蓝条', fg: '#FFFFFF', bg: '#279FD9', kind: 'nontext' },
  { label: '开关滑块 白 vs 灰条', fg: '#FFFFFF', bg: '#717171', kind: 'nontext' },
  { label: '编辑器外框 rgba(255,255,255,.12) vs 底色', fg: over('#FFFFFF', 0.12, TD), bg: TD, kind: 'nontext' },
  { label: '任务行分隔线 rgba(255,255,255,.07) vs 底色', fg: over('#FFFFFF', 0.07, TD), bg: TD, kind: 'nontext' },

  /* ===== 日志弹层 ===== */
  { label: '日志弹层 标题白字 on 黑', fg: '#FFFFFF', bg: BLACK, kind: 'text' },
  { label: '日志正文 11px 白字 on 黑', fg: '#FFFFFF', bg: BLACK, kind: 'text' },
  { label: '日志弹层遮罩上的页面文字(rgba(68,79,83,.85) 合成)', fg: '#FFFFFF', bg: over('#444F53', 0.85, BODY), kind: 'text' },
];

const results = audit(items);
const fails = results.filter((r) => !r.pass);

const report = {
  at: new Date().toISOString(),
  source: '真机 <ROUTER_IP> 实测取色 + shared/contrast.js audit()',
  colors: { TD, TH, TITLE, BODY, B_OK, B_ALREADY, B_FAIL, B_NEVER, HIST, INPUT, BTN },
  total: results.length,
  pass: results.length - fails.length,
  fail: fails.length,
  results,
};

fs.writeFileSync(OUT, JSON.stringify(report, null, 2));
console.log('审计 ' + results.length + ' 组：通过 ' + report.pass + '，不通过 ' + fails.length);
for (const r of fails) {
  console.log(`  ✗ ${r.ratio}:1 (需 ${r.threshold}) [${r.kind}] ${r.label}  ${r.fg} on ${r.bg}`);
}
console.log('\n全部结果 → ' + OUT);
