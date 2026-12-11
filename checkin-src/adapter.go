package main

import (
	"net/http"
)

// Adapter 是「内置站点适配器」的统一契约。
//
// 为什么需要它：smzdm App 端要求 MD5 签名 + 服务端时间 + Cookie 改写，
// 这三件事都无法用配置表达。硬塞进 http/chain 类型会污染通用引擎，
// 所以单开一类任务：引擎只负责「发请求 + 记日志」，协议细节交给适配器。
//
// 契约（冻结，见 docs/02-架构.md §2.3）：
//   - Prepare 自己构造完整请求（含签名、动态时间、改写后的 Cookie）
//   - Judge 自己判定响应，返回 Status 与给人看的 message
//   - 两者都不做重试、不做日志落盘，那些是引擎的职责
type Adapter interface {
	// Name 返回注册名，必须与 tasks.json 里的 adapter 字段一致。
	Name() string

	// Validate 检查任务配置是否够用（比如 Cookie 是否为空）。
	// 只做静态检查，不发网络请求。
	Validate(t Task) error

	// Prepare 构造一个待发送的请求。允许访问网络（例如取服务端时间）。
	Prepare(t Task, vars map[string]string) (*http.Request, error)

	// Judge 根据响应体与状态码给出判定。
	Judge(t Task, body string, code int) (Status, string)
}

// adapters 是注册表。适配器在自己的 init() 里注册，
// 这样新增站点只需加一个文件，不用改引擎。
var adapters = map[string]Adapter{}

// lookupAdapter 取具名适配器。
func lookupAdapter(name string) (Adapter, bool) {
	a, ok := adapters[name]
	return a, ok
}

// AdapterNames 返回已注册的适配器名，用于错误提示与自检。
func AdapterNames() []string {
	names := make([]string, 0, len(adapters))
	for k := range adapters {
		names = append(names, k)
	}
	return names
}
