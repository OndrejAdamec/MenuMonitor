#!/bin/bash
# Run the same checks locally and in GitHub Actions.
set -euo pipefail
cd "$(dirname "$0")"
swift --version
swift test
bash build_app.sh
codesign --verify --strict MenuMonitor.app
