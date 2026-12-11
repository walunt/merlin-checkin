package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// LogFile 是网页读取的日志路径。软件中心约定：
// 写 /tmp/upload/<module>_log.txt，前端轮询到 XU6J03M6 才认为结束。
func LogFile() string {
	if p := os.Getenv("CHECKIN_LOG_FILE"); p != "" {
		return p
	}
	return "/tmp/upload/checkin_log.txt"
}

const logEndMarker = "XU6J03M6"
const logMaxBytes = 64 * 1024

// Logger 同时写网页日志与历史文件。
type Logger struct {
	path string
	// wrote 表示「自上一次写结束符以来，往日志里写过内容」。
	// 用来决定一轮结束时要不要补结束符：没有内容就不写，避免日志噪音（DEF-18）。
	wrote bool
}

func NewLogger() *Logger {
	return &Logger{path: LogFile()}
}

// Write 写一行带时间戳的日志，必要时截断文件。
func (l *Logger) Write(format string, args ...interface{}) {
	msg := fmt.Sprintf(format, args...)
	line := fmt.Sprintf("【%s】%s\n", time.Now().Format("2006-01-02 15:04:05"), msg)
	_ = os.MkdirAll(filepath.Dir(l.path), 0o755)
	l.truncateIfNeeded()
	f, err := os.OpenFile(l.path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	_, _ = f.WriteString(line)
	l.wrote = true
}

// truncateIfNeeded 超过 64KB 时只保留末 200 行，防止 /tmp 被占满。
func (l *Logger) truncateIfNeeded() {
	st, err := os.Stat(l.path)
	if err != nil || st.Size() < logMaxBytes {
		return
	}
	data, err := os.ReadFile(l.path)
	if err != nil {
		return
	}
	lines := strings.Split(string(data), "\n")
	if len(lines) > 200 {
		lines = lines[len(lines)-200:]
	}
	_ = os.WriteFile(l.path, []byte(strings.Join(lines, "\n")), 0o644)
}

// Reset 清空日志，每次网页提交前调用。
func (l *Logger) Reset() {
	_ = os.MkdirAll(filepath.Dir(l.path), 0o755)
	_ = os.WriteFile(l.path, nil, 0o644)
}

// Finish 写结束符，前端据此停止轮询。
//
// 结束符之后还可以继续追加日志：同一文件里出现多个结束符是正常的，
// 前端按**最后一个**切分（DEF-18）。这也是 daemon 每轮都补一个标记的前提。
func (l *Logger) Finish() {
	f, err := os.OpenFile(l.path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	_, _ = f.WriteString(logEndMarker + "\n")
	l.wrote = false
}

// MarkRoundStart 标记一轮开始：此前写过的内容（例如 daemon 的启动日志）
// 不算进本轮，避免「本轮什么都没跑却补了一个结束符」。
func (l *Logger) MarkRoundStart() {
	l.wrote = false
}

// FinishRound 在本轮确实写过内容时补一个结束符，返回是否写了。
//
// 为什么需要它（DEF-18）：checkin_config.sh 提交时把结束符永久留在文件末尾，
// daemon 之后追加的日志全落在结束符**之后**；前端只认第一个结束符，
// 于是 tick 里自动执行的记录永远显示不出来。每轮补一个标记，
// 前端按最后一个切分就能看到最新一轮。
func (l *Logger) FinishRound() bool {
	if !l.wrote {
		return false
	}
	l.Finish()
	return true
}
