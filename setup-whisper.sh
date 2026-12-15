#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [ ! -x .venv/bin/python ]; then
  uv venv --python 3.12 .venv --cache-dir build/uv-cache
fi
uv pip install --python .venv/bin/python --cache-dir build/uv-cache -r requirements-lock.txt
HF_HUB_DISABLE_XET=1 HF_HOME="$PWD/build/hf-cache" .venv/bin/python - <<'PY'
from huggingface_hub import snapshot_download
snapshot_download('mlx-community/whisper-small-mlx', local_dir='models/whisper-small')
PY
