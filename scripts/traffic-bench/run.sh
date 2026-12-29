#!/bin/sh
# 模拟流量压测:把扩展会发来的消息灌进 app 的真实处理链(解码 → 状态 → 日记 → 落盘)。约 40 秒;--quick 只查行为。
# 不装扩展、不碰系统网络,日志写在临时目录。测不到的:系统把 flow 交给扩展、XPC、界面绘制。
set -eu
cd "$(dirname "$0")"
swift build -c release --quiet
exec "$(swift build -c release --show-bin-path)/traffic-bench" "$@"
