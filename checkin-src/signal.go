package main

import "syscall"

// syscallSignalZero 用于探测进程是否存活（信号 0 不产生实际效果）。
const syscallSignalZero = syscall.Signal(0)
