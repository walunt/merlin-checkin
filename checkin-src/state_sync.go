package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"strings"
)

// ---------- DEF-16 / DEF-17：state 与磁盘的一致性 ----------

// stateFingerprint 返回 state 的规范化指纹，用来判断「内存里的 state 是否已经
// 与磁盘不一致」。JSON 序列化对 map 键是排序的，因此同一份内容永远得到同一个值。
//
// 为什么用指纹而不是 dirty 标志：state 会被迁移、prune、跨天归零、超窗作废、
// 执行结果、签名补水等多处修改，逐处打标志必然会漏（DEF-16 就是这么漏的）。
// 用「改动前后是否一样」判定，任何写入路径都自动被覆盖。
func stateFingerprint(state *State) string {
	if state == nil {
		return "nil"
	}
	data, err := json.Marshal(state)
	if err != nil {
		// 序列化失败极少见；退化成「永远不等」，宁可多写一次也不漏写。
		return fmt.Sprintf("err-%p", state)
	}
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// taskSignature 计算任务的「身份指纹」，用来识别「同一个 id 上挂的其实是另一个任务」。
//
// 为什么需要它：页面 new_id() 按 tasks.length 取号，删一个再新建就会复用旧 id，
// 于是新任务读到被删任务的 done_day，当天被静默跳过（DEF-16）。落盘修好后
// 这种残留基本不会出现，但「删除之后、下一次落盘之前」仍有窗口，所以判定层
// 再加一道防线。
//
// 取哪些字段：能代表「这是哪一个签到目标」的字段——类型、适配器、名称、
// 方法、URL、各步 URL。**不取** Cookie / Body / Headers / 调度字段：
// 换 Cookie、改时刻、改周期都是同一个任务的正常编辑，不该因此把
// 「今天已执行」清掉重跑一遍。反过来说，改名会被视为另一个任务（首席
// 明确要求把 name 列入），代价是改名当天可能多跑一次（站点多返回「已签到」），
// 这个代价比「静默跳过」小得多。
// sigFieldSep / sigStepSep 是字段之间与步骤之间的分隔符。
//
// 必须用「正常内容里不可能出现的字符」：否则「a|b」与「a」+「|b」会算出同一个
// 签名（拼接歧义），那正是这道防线的失效方式。这里取的是 ASCII 单元/记录分隔符，
// JSON 与网页表单都塞不进来。写成转义字面量而不是原始控制字符，编辑器里也看得见。
const (
	sigFieldSep = "\x1f"
	sigStepSep  = "\x1e"
)

func taskSignature(t Task) string {
	var b strings.Builder
	b.WriteString(strings.TrimSpace(t.Type))
	b.WriteString(sigFieldSep)
	b.WriteString(strings.TrimSpace(t.Adapter))
	b.WriteString(sigFieldSep)
	b.WriteString(strings.TrimSpace(t.Name))
	b.WriteString(sigFieldSep)
	b.WriteString(strings.ToUpper(strings.TrimSpace(t.Method)))
	b.WriteString(sigFieldSep)
	b.WriteString(strings.TrimSpace(t.URL))
	for _, s := range t.Steps {
		b.WriteString(sigStepSep)
		b.WriteString(strings.ToUpper(strings.TrimSpace(s.Method)))
		b.WriteString(sigFieldSep)
		b.WriteString(strings.TrimSpace(s.URL))
	}
	sum := sha256.Sum256([]byte(b.String()))
	return hex.EncodeToString(sum[:8])
}

// taskStateFor 取任务状态；若同一 id 上的记录属于另一个任务，重置为未执行。
//
// 返回 reset=true 表示发生了重置（调用方负责打日志，避免静默）。
// 首次见到某任务时只补写签名，不动任何执行记录——升级到 1.7 的第一轮
// 会因此把各任务签名补齐一次，之后稳定。
func taskStateFor(state *State, t Task) (*TaskState, bool) {
	ts := state.TaskStateOf(t.ID)
	sig := taskSignature(t)
	if ts.Sig != "" && ts.Sig != sig {
		*ts = TaskState{Sig: sig}
		return ts, true
	}
	if ts.Sig == "" {
		ts.Sig = sig
	}
	return ts, false
}
