#!/usr/bin/env bash
# 重启整个栈（会短暂中断服务）。
set -euo pipefail

. "$(dirname "$0")/_common.sh"

"$ROOT/scripts/30-stop.sh"
"$ROOT/scripts/20-start.sh"
