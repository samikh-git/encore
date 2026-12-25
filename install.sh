#!/bin/bash
# Modified by the Encore project (2026-12-25): project name; installs from uv.lock.
# One-command installer for Skydive-Agent (macOS Apple Silicon / Intel, macOS 14+)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

echo "============================================================"
echo "  Encore Installer (built on MiniSkydive)"
echo "  Project root: $ROOT"
echo "============================================================"

# 1. Check macOS Swift toolchain
if ! command -v swift >/dev/null 2>&1; then
  echo "[ERR] Swift / Xcode Command Line Tools not found." >&2
  echo "      Run: xcode-select --install" >&2
  exit 1
fi
echo "[OK] Swift: $(swift --version | head -n 1)"

# 2. Python and every package, at the exact versions in uv.lock
if ! command -v uv >/dev/null 2>&1; then
  echo "[ERR] uv is needed to install Encore's Python packages." >&2
  echo "      Run: brew install uv   (or see https://docs.astral.sh/uv/)" >&2
  exit 1
fi
echo "[..] Installing the Python environment from uv.lock..."
uv sync --locked --no-dev

# 3. Verify local Silero ONNX VAD + Quartz bindings
echo "[..] Verifying Python runtime & local Silero ONNX VAD..."
"$ROOT/.venv/bin/python" -c "
from skydive_agent.audio.vad import make_vad
from skydive_agent.config import load_config
cfg = load_config('config.toml')
vad = make_vad(cfg.vad)
print('[OK] Local VAD backend ready:', vad.backend_name)
"

# 4. Build native Skydive-Agent.app & register local brain path
echo "[..] Building native macOS menu-bar app (Release)..."
chmod +x "$ROOT/app/scripts/bundle.sh" "$ROOT/start_app.sh"
"$ROOT/app/scripts/bundle.sh"

echo ""
echo "============================================================"
echo "  Install complete!"
echo "============================================================"
echo "Next steps:"
echo "  1. Configure your API Base URL, Model, and API Token in .env.local (see .env.example),"
echo "     config.toml, POST /v1/config, or directly inside the macOS App -> API Config."
echo "  2. Launch Skydive-Agent:"
echo "       ./start_app.sh"
echo "  3. First launch: grant macOS Microphone, Accessibility, and"
echo "     Screen Recording permissions when prompted (or in System Settings)."
echo "============================================================"
