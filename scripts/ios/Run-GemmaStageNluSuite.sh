#!/bin/zsh
set -euo pipefail

# Builds the installable GemmaDemo app and runs the shared 140-case staged NLU
# corpus on a physical device. Output between the start and summary records is
# newline-delimited JSON and can be redirected directly to a results file.
script_dir="$(cd "$(dirname "$0")" && pwd)"

GEMMA_DEMO=1 \
GEMMA_NLU_SUITE=1 \
"$script_dir/Run-FirstAidCopilotAppOnDevice.sh"
