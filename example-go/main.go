// demoapp 主程序示例（Go 版）
//
// 编译：
//   sh tools/build_bin.sh example-go
//
// 这个文件演示了插件主程序的几条约定：
//   * 从环境变量读配置（config.sh 里 export 进去的）
//   * 把自己的 pid 写进 pidfile，供状态查询和停止使用
//   * 收到 SIGTERM 时清理后退出
//   * 日志写文件，自己做截断
package main

import (
	"context"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"syscall"
	"time"
)

func main() {
	ksroot := os.Getenv("KSROOT")
	if ksroot == "" {
		ksroot = "/koolshare"
	}

	confDir := filepath.Join(ksroot, "configs", "demoapp")
	if err := os.MkdirAll(confDir, 0o755); err != nil {
		fmt.Fprintf(os.Stderr, "mkdir %s: %v\n", confDir, err)
		os.Exit(1)
	}

	pidFile := filepath.Join(confDir, "demoapp.pid")
	logFile := filepath.Join(confDir, "heartbeat.log")

	// 单实例保护
	if data, err := os.ReadFile(pidFile); err == nil {
		if pid, err := strconv.Atoi(string(trimNL(data))); err == nil {
			if proc, err := os.FindProcess(pid); err == nil && proc.Signal(syscall.Signal(0)) == nil {
				fmt.Fprintf(os.Stderr, "already running (pid %d)\n", pid)
				os.Exit(1)
			}
		}
	}

	if err := os.WriteFile(pidFile, []byte(strconv.Itoa(os.Getpid())), 0o644); err != nil {
		fmt.Fprintf(os.Stderr, "write pidfile: %v\n", err)
		os.Exit(1)
	}

	interval := 10 * time.Second
	if v := os.Getenv("DEMOAPP_INTERVAL"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			interval = time.Duration(n) * time.Second
		}
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	defer stop()

	appendLog(logFile, fmt.Sprintf("demoapp started, pid=%d, interval=%s", os.Getpid(), interval))

	ticker := time.NewTicker(interval)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			os.Remove(pidFile)
			appendLog(logFile, fmt.Sprintf("demoapp stopped, pid=%d", os.Getpid()))
			return
		case <-ticker.C:
			appendLog(logFile, "heartbeat")
		}
	}
}

func appendLog(path, msg string) {
	f, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	fmt.Fprintf(f, "%s %s\n", time.Now().Format("2006-01-02 15:04:05"), msg)
}

func trimNL(b []byte) []byte {
	for len(b) > 0 && (b[len(b)-1] == '\n' || b[len(b)-1] == '\r' || b[len(b)-1] == ' ') {
		b = b[:len(b)-1]
	}
	return b
}
