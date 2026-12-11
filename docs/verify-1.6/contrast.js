const { launch, openPage, sleep } = require('../../shared/cdp.js');
const { contrast } = require('../../shared/contrast.js');

(async () => {
  const ctx = await launch(9414);
  const page = await openPage(ctx.browser, 'file:///tmp/ck16/build/index.html',
    { width: 1280, height: 1100, waitFor: 'window.tasks && window.tasks.length === 3' });
  await sleep(300);
  const data = await page.eval(`(function(){
    function effBg(el){
      var cur = el;
      while (cur) {
        var c = getComputedStyle(cur).backgroundColor;
        if (c && c !== 'rgba(0, 0, 0, 0)' && c !== 'transparent') return c;
        cur = cur.parentElement;
      }
      return 'rgb(77,89,93)';
    }
    function grab(sel, label){
      var el = document.querySelector(sel);
      if (!el) return null;
      var cs = getComputedStyle(el);
      return { label: label, color: cs.color, bg: effBg(el), size: cs.fontSize, text: el.textContent.slice(0,20) };
    }
    return [
      grab('.ck_plan_on', '下次执行-正常'),
      grab('.ck_plan_retry', '下次执行-重试'),
      grab('.ck_plan_done', '今日已完成'),
      grab('.ck_plan_off', '已停用'),
      grab('.ck_url', '第二行灰字(既有)'),
      grab('.ck_hint', '提示灰字(既有)')
    ].filter(Boolean);
  })()`);
  data.forEach(d => {
    const r = contrast(d.color, d.bg);
    console.log(d.label.padEnd(14), 'color=' + d.color.padEnd(22), 'bg=' + d.bg.padEnd(22),
      'size=' + d.size, 'ratio=' + r);
  });
  // 历史行底色（rgba(0,0,0,0.18) 叠在表底上）
  const hist = await page.eval(`(function(){
    toggle_hist(0);
    var it = document.querySelector('#ck_hist_0 .ck_hist_msg');
    var time = document.querySelector('#ck_hist_0 .ck_hist_time');
    var row = document.querySelector('#ck_hist_0 td');
    var cs = getComputedStyle(it), cr = getComputedStyle(row);
    var td = document.querySelector('#ck_task_body tr:not(.ck_hist_row) td');
    return { msg: cs.color, time: getComputedStyle(time).color,
      rowBg: cr.backgroundColor, tableBg: getComputedStyle(td).backgroundColor };
  })()`);
  console.log(JSON.stringify(hist));
  await page.shot('/tmp/ck16/13-history-open.png');
  await page.close(); await ctx.close();
})();
