#!/usr/bin/env bash
set -euo pipefail

MODEL="${1:-mlx-community/gemma-4-e2b-it-4bit}"

echo "============================================="
echo "  Downloading Model: $MODEL"
echo "============================================="
echo ""

if command -v uv >/dev/null 2>&1; then
    exec uv run --with huggingface-hub python -c "
import sys
from huggingface_hub import snapshot_download

repo_id = '$MODEL'
print(f'Fetching weights for {repo_id} from Hugging Face...')
try:
    path = snapshot_download(repo_id=repo_id)
    print(f'\nModel successfully downloaded and cached at:\n{path}')
except Exception as e:
    print(f'\nError downloading {repo_id}: {e}', file=sys.stderr)
    sys.exit(1)
"
elif command -v python3 >/dev/null 2>&1; then
    python3 -c "import huggingface_hub" 2>/dev/null || pip3 install huggingface-hub
    exec python3 -c "
import sys
from huggingface_hub import snapshot_download

repo_id = '$MODEL'
print(f'Fetching weights for {repo_id} from Hugging Face...')
try:
    path = snapshot_download(repo_id=repo_id)
    print(f'\nModel successfully downloaded and cached at:\n{path}')
except Exception as e:
    print(f'\nError downloading {repo_id}: {e}', file=sys.stderr)
    sys.exit(1)
"
else
    echo "Error: Neither uv nor python3 found."
    exit 1
fi
