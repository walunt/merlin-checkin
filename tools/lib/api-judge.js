/* 路由器 httpdb 接口返回的判定逻辑（共用）
   ==========================================================================
   为什么单独抽一个文件：verify-only.js 和 deploy.js 都要判「接口是否正常」，
   两处各写一份必然漂移。历史上就是因为两处都是子串匹配，误报了一起误报。

   核心问题：httpdb 有三种「异常」返回，形态完全不同，不能用同一种匹配方式。

   ┌──────────────┬────────────────────────┬──────────────────────────┐
   │ 异常类型     │ 真实返回形态（实测）    │ 正确判法                  │
   ├──────────────┼────────────────────────┼──────────────────────────┤
   │ 脚本不存在   │ { "result": -2 }       │ 解析 JSON，result === -2  │
   │ 脚本无回传   │ { "result": -8 }       │ 解析 JSON，result === -8  │
   │ 脚本卡死     │ "__TIMEOUT__"（客户端造）│ 整串相等（这是我们自己的  │
   │              │                        │ 标记，不会出现在业务数据里）│
   │ 执行异常     │ "ERR:..."（客户端造）   │ 前缀匹配（同样是自己的标记）│
   └──────────────┴────────────────────────┴──────────────────────────┘

   ⚠️ 踩过的坑（两个方向都错过）：

   1. 子串匹配会误报
      旧代码用 String(v).indexOf('-8') >= 0。
      但失败任务的 message 里常引用对方网页 HTML，而 HTML 里有
      `<meta charset=utf-8>` —— "-8" 就是 "utf-8" 的尾部两个字符。
      实测：results 返回 4122 字节的合法 JSON，-8 出现在第 307 和 3655
      字节，上下文都是 charset=utf-8。接口完全正常却被判成「无回传」。

   2. 只做整串相等会漏判
      直觉修法是 `v.trim() === '-8'`，但**真实错误是包在 JSON 外壳里的**：
      `{ "result": -8 }`，整串并不等于 "-8"。这么改会让真故障全部漏过。
      实测：不存在的脚本返回 `{ "result": -2 }`，trim 后 !== "-2"。

   所以正确做法是：**先尝试 JSON 解析取 result，解析不了再退回整串/前缀匹配**。
   ========================================================================== */

/**
 * 判定一次接口返回是否正常。
 * @param {*} raw  接口原始返回（通常是字符串）
 * @returns {{ok: boolean, code?: string, reason?: string}}
 */
function judgeApiResult(raw) {
  // 我们自己造的两个标记，整串/前缀匹配是安全的：
  // 它们不可能出现在业务数据里（业务数据是 JSON 或纯文本）
  if (typeof raw === 'string' && raw.indexOf('__TIMEOUT__') >= 0) {
    return { ok: false, code: 'timeout', reason: '超时（脚本卡死，前端会永久等待）' };
  }
  if (typeof raw === 'string' && raw.indexOf('ERR:') === 0) {
    return { ok: false, code: 'error', reason: '执行错误：' + raw.slice(0, 120) };
  }

  // httpdb 的错误码：优先解析 JSON 外壳
  if (typeof raw === 'string') {
    const t = raw.trim();
    try {
      const j = JSON.parse(t);
      // 形态 A：{ "result": -8 }  ← 实测的真实形态
      if (j && typeof j === 'object' && 'result' in j) {
        const r = j.result;
        if (r === -8) return { ok: false, code: '-8', reason: '-8 脚本执行了但没有 http_response 回传' };
        if (r === -2) return { ok: false, code: '-2', reason: '-2 脚本不存在' };
        if (r === -403) return { ok: false, code: '-403', reason: '-403 未登录或会话失效' };
        // result 是正常业务数据（字符串/对象/数组），视为正常
        return { ok: true };
      }
      // 顶层就是 -8/-2（某些固件版本可能直接返回数字）
      if (j === -8) return { ok: false, code: '-8', reason: '-8 脚本执行了但没有 http_response 回传' };
      if (j === -2) return { ok: false, code: '-2', reason: '-2 脚本不存在' };
      if (j === -403) return { ok: false, code: '-403', reason: '-403 未登录或会话失效' };
      return { ok: true };
    } catch (e) {
      // 不是 JSON：只有整串恰好等于错误码才算异常。
      // 绝不能退回子串匹配——那就是本次误报的根源。
      if (t === '-8') return { ok: false, code: '-8', reason: '-8 脚本执行了但没有 http_response 回传' };
      if (t === '-2') return { ok: false, code: '-2', reason: '-2 脚本不存在' };
      if (t === '-403') return { ok: false, code: '-403', reason: '-403 未登录或会话失效' };
      // 非 JSON 且不是错误码：可能是空响应或纯文本业务数据，不判失败
      return { ok: true };
    }
  }

  // 非字符串（理论上不该出现）：不判失败，交由调用方
  return { ok: true };
}

module.exports = { judgeApiResult };
