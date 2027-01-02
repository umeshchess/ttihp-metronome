#!/usr/bin/env bash
set -euo pipefail

TAG="${OSS_CAD_TAG:-2026-12-19}"
VER="${OSS_CAD_VER:-20261219}"
INSTALL_DIR="${OSS_CAD_DIR:-$HOME/.local/oss-cad-suite}"
MARKER="${INSTALL_DIR}/.metronome_version"

# 1. Install lightweight OS packages if missing (Ubuntu/Debian CI & Codespaces)
if command -v apt-get >/dev/null 2>&1; then
  NEED_PKGS=()
  command -v sigrok-cli >/dev/null 2>&1 || NEED_PKGS+=(sigrok-cli)
  python3 -c "import yaml" >/dev/null 2>&1 || NEED_PKGS+=(python3-yaml)
  command -v curl >/dev/null 2>&1 || NEED_PKGS+=(curl)
  command -v xz >/dev/null 2>&1 || NEED_PKGS+=(xz-utils)
  if [ "${#NEED_PKGS[@]}" -gt 0 ]; then
    SUDO=""
    [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1 && SUDO="sudo"
    $SUDO apt-get update -qq
    $SUDO apt-get install -y -qq "${NEED_PKGS[@]}"
  fi
fi

# 2. Install pinned OSS CAD Suite (verilator, yosys, sby, z3, iverilog)
if [ ! -f "$MARKER" ] || [ "$(cat "$MARKER")" != "$TAG" ]; then
  URL="https://github.com/YosysHQ/oss-cad-suite-build/releases/download/${TAG}/oss-cad-suite-linux-x64-${VER}.tgz"
  TMP_TGZ="$(mktemp /tmp/oss-cad-suite.XXXXXX.tgz)"
  TMP_DIR="$(mktemp -d /tmp/oss-cad-extract.XXXXXX)"
  trap 'rm -rf "$TMP_TGZ" "$TMP_DIR"' EXIT

  echo "[bootstrap] Downloading OSS CAD Suite ${TAG}..."
  curl -fsSL "$URL" -o "$TMP_TGZ"
  echo "[bootstrap] Extracting to ${INSTALL_DIR}..."
  tar -xzf "$TMP_TGZ" -C "$TMP_DIR"
  mkdir -p "$(dirname "$INSTALL_DIR")"
  rm -rf "$INSTALL_DIR"
  mv "$TMP_DIR/oss-cad-suite" "$INSTALL_DIR"
  echo "$TAG" > "$MARKER"
else
  echo "[bootstrap] OSS CAD Suite ${TAG} already installed at ${INSTALL_DIR}"
fi

# 3. Put pinned OSS CAD Suite ahead of system apt tools (avoids Ubuntu 24.04 Verilator 5.020)
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "${INSTALL_DIR}/bin" >> "$GITHUB_PATH"
else
  LINE="export PATH=\"${INSTALL_DIR}/bin:\$PATH\""
  for RC in "$HOME/.bashrc" "$HOME/.profile"; do
    touch "$RC"
    grep -Fq "$LINE" "$RC" || echo "$LINE" >> "$RC"
  done
  echo "[bootstrap] Added ${INSTALL_DIR}/bin to ~/.bashrc and ~/.profile"
fi

echo "[bootstrap] Installed versions:"
"${INSTALL_DIR}/bin/verilator" --version
"${INSTALL_DIR}/bin/yosys" -V
"${INSTALL_DIR}/bin/sby" --version || true
sigrok-cli --version | head -n 1 || true
