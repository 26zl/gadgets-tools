#!/usr/bin/env bash
# Install Claude Code and on-demand llama.cpp models inside the S10 Kali chroot as root.
# Usage over ssh-setup.sh's channel:
#   ssh s10 'bash -s' < scripts/ai-setup.sh
# Exynos 9820 needs explicit dotprod flags and cores 0-5 to avoid M4 throttling stalls.
set -uo pipefail

command -v apt-get >/dev/null 2>&1 || { echo "Run this INSIDE the Kali chroot (no apt-get here)."; exit 1; }
[ "$(id -u)" = 0 ] || { echo "Run as root inside the chroot."; exit 1; }
step(){ printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
sha256(){ if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

LLAMA_SRC=/opt/llama.cpp
MODELS=/opt/models
# Pin the initial llama.cpp checkout to a reviewed commit.
LLAMA_COMMIT="a9d27ac693ff0a1d3cba449c912c2b891904a4c7"
M3="$MODELS/Llama-3.2-3B-Instruct-Q4_K_M.gguf"
M1="$MODELS/Llama-3.2-1B-Instruct-Q4_K_M.gguf"
# Models are pinned to a Hugging Face revision; each SHA256 is the file's LFS object id there.
M3_URL="https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/5ab33fa94d1d04e903623ae72c95d1696f09f9e8/Llama-3.2-3B-Instruct-Q4_K_M.gguf"
M1_URL="https://huggingface.co/bartowski/Llama-3.2-1B-Instruct-GGUF/resolve/067b946cf014b7c697f3654f621d577a3e3afd1c/Llama-3.2-1B-Instruct-Q4_K_M.gguf"
M3_SHA256="6c1a2b41161032677be168d354123594c0e6e67d2b9227c84f296ad037c728ff"
M1_SHA256="6f85a640a97cf2bf5b8e764087b1e83da0fdb51d7c9fab7d0fece9385611df83"
# Reviewed copy of https://claude.ai/install.sh; when it changes, review it and update this.
CLAUDE_INSTALLER_SHA256="3a68d3406cf674e17bed1733a4dcf37805e2e47d87417700007d7e1aa766a944"

step "1/6  Claude Code CLI"
if command -v claude >/dev/null 2>&1; then
  echo "    already installed: $(claude --version 2>/dev/null | head -1)"
else
  installer="$(mktemp)"
  if ! curl -fsSL -o "$installer" https://claude.ai/install.sh; then
    echo "    (could not download the installer — check network)"
  elif [ "$(sha256 "$installer" | awk '{print $1}')" = "$CLAUDE_INSTALLER_SHA256" ]; then
    bash "$installer" || echo "    (claude install returned nonzero — check network)"
  else
    echo "    !! install.sh changed upstream — not running it. Review it, then update CLAUDE_INSTALLER_SHA256."
  fi
  rm -f "$installer"
fi
# Symlink so `claude` resolves in ANY shell, not just an interactive zsh that sources ~/.zshrc.
[ -x /root/.local/bin/claude ] && ln -sf /root/.local/bin/claude /usr/local/bin/claude
command -v claude >/dev/null 2>&1 && echo "    claude -> $(command -v claude)"

step "2/6  Build dependencies"
export DEBIAN_FRONTEND=noninteractive
apt-get install -y --no-install-recommends build-essential cmake git curl libcurl4-openssl-dev 2>&1 | tail -3

step "3/6  Build llama.cpp with dotprod forced"
if [ ! -d "$LLAMA_SRC/.git" ]; then
  [ -n "$LLAMA_COMMIT" ] || { echo "LLAMA_COMMIT is unset — edit ai-setup.sh to pin a reviewed commit."; exit 1; }
  [ ! -e "$LLAMA_SRC" ] || rmdir "$LLAMA_SRC" || { echo "$LLAMA_SRC exists but is not a git checkout — move it away"; exit 1; }
  # Check out beside the target and move it into place, so a failed or interrupted run leaves no unpinned tree to build.
  rm -rf "$LLAMA_SRC.new"
  # Blobless partial clone keeps it lean while still allowing checkout of the pinned commit.
  git clone --filter=blob:none --no-checkout https://github.com/ggml-org/llama.cpp "$LLAMA_SRC.new" || { echo "llama.cpp clone failed"; exit 1; }
  git -C "$LLAMA_SRC.new" checkout --detach "$LLAMA_COMMIT" || { echo "cannot check out $LLAMA_COMMIT"; exit 1; }
  mv "$LLAMA_SRC.new" "$LLAMA_SRC" || { echo "cannot move the checkout to $LLAMA_SRC"; exit 1; }
fi
cd "$LLAMA_SRC" || { echo "cannot enter $LLAMA_SRC"; exit 1; }
if [ ! -x build/bin/llama-cli ]; then
  cmake -B build -DGGML_NATIVE=OFF -DGGML_CPU_ARM_ARCH="armv8.2-a+dotprod+fp16" \
        -DLLAMA_CURL=ON -DCMAKE_EXPORT_COMPILE_COMMANDS=ON >/dev/null
  cmake --build build -j4 --target llama-cli
fi
install -m755 build/bin/llama-cli /usr/local/bin/
echo "    llama-cli -> $(command -v llama-cli)  (arch: $(grep -hoE 'march=armv8[^" ]*' build/compile_commands.json 2>/dev/null | sort -u | head -1))"

step "4/6  Download models (~2.7 GB: 3B + 1B)"
mkdir -p "$MODELS"
for pair in "$M3|$M3_URL|$M3_SHA256" "$M1|$M1_URL|$M1_SHA256"; do
  f="${pair%%|*}"; rest="${pair#*|}"; url="${rest%%|*}"; want="${rest##*|}"
  if [ -s "$f" ] && [ "$(sha256 "$f" | awk '{print $1}')" = "$want" ]; then
    echo "    have $(basename "$f"), sha256 ok"
    continue
  fi
  [ -s "$f" ] && echo "    $(basename "$f") does not match its pinned sha256 — downloading again"
  echo "    fetching $(basename "$f") ..."
  if ! curl -L --fail --retry 3 -o "$f" "$url"; then
    echo "    !! download failed: $url"; rm -f "$f"; continue
  fi
  if [ "$(sha256 "$f" | awk '{print $1}')" = "$want" ]; then
    echo "    -> $(du -h "$f" | cut -f1), sha256 ok"
  else
    echo "    !! sha256 mismatch for $(basename "$f") — removing"; rm -f "$f"
  fi
done

step "5/6  Install llm / llmf wrappers (pinned to cores 0-5)"
mkwrap(){ # $1 command name  $2 model path
  cat > "/usr/local/bin/$1" <<WRAP
#!/bin/bash
# Local LLM — on-demand. Loads model, answers, EXITS (nothing stays resident).
M=$2
if [ \$# -gt 0 ]; then
  taskset -c 0-5 llama-cli -m "\$M" -t 6 -c 4096 -st --simple-io -p "\$*" </dev/null
else
  taskset -c 0-5 llama-cli -m "\$M" -t 6 -c 4096 -cnv
fi
WRAP
  chmod +x "/usr/local/bin/$1"
}
mkwrap llm  "$M3"
mkwrap llmf "$M1"
echo "    llm (3B), llmf (1B) installed"

step "6/6  Verify"
echo -n "    claude:    "; command -v claude >/dev/null 2>&1 && claude --version 2>/dev/null | head -1 || echo MISSING
echo -n "    llm/llmf:  "; { command -v llm && command -v llmf; } >/dev/null 2>&1 && echo ok || echo MISSING
ng=0; for g in "$MODELS"/*.gguf; do [ -e "$g" ] && ng=$((ng+1)); done
echo    "    models:    $ng gguf in $MODELS"
echo -n "    llmf live: "; timeout 60 llmf "Reply with exactly: ok" 2>/dev/null | tr -d '\n' | grep -oiE 'ok' | head -1 || echo "(no output)"

cat <<'DONE'

Done — both are on-demand (nothing runs in the background; RAM freed on exit):
  claude               # first run: log in (browser OAuth); needs internet
  llmf "your prompt"   # fast local model (~8 tok/s)
  llm  "your prompt"   # better local model (~3.7 tok/s); no args = chat, /exit to quit
DONE
