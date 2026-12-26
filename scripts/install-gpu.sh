#!/usr/bin/env bash
# Install only the optional NVML bindings on a single SSH host.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ $# -ne 1 || -z "$1" || "$1" == -* || "$1" =~ [[:space:]] ]]; then
  echo 'Usage: ./scripts/install-gpu.sh <ssh-alias-or-user@host>' >&2
  exit 2
fi

ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=5 -- "$1" '
  set -eu
  target="$HOME/.local/share/ai-usage-system-monitor/python"
  # Give pip a pipe it can reopen even when SSH uses a socket for stdin.
  cat | python3 -m pip install --upgrade --target "$target" -r /dev/stdin
  python3 -I - "$target" <<\PY
import sys
sys.path.insert(0, sys.argv[1])
import pynvml

try:
    pynvml.nvmlInit()
    count = pynvml.nvmlDeviceGetCount()
    pynvml.nvmlShutdown()
except pynvml.NVMLError as error:
    sys.exit("패키지 설치 완료. 서버의 NVIDIA 드라이버와 NVML을 확인하세요. " + str(error))
print("NVIDIA GPU", count, "개 감지")
PY
' < "$ROOT/requirements.txt"
