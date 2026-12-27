#!/bin/sh
# 转发测试台:改了扩展的拨号、转发、计量后跑一遍,和上次的数字比。约 1 分钟;--quick 只查行为,约 10 秒。
# 不装扩展、不碰系统网络。测不到的:系统把 flow 交给扩展的那一段(NEAppProxyTCPFlow),那要真机。
set -eu
cd "$(dirname "$0")"
swift build -c release --quiet
exec python3 -I bench.py "$(swift build -c release --show-bin-path)/forward-bench" "$@"
