#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 nxtlvltech. B-Line, built on Niluthon's Xenithium; Apache-2.0 (see LICENSE, NOTICE).
#
# bline-switch.sh - the handover between another LLM server on this machine's card (llama-server, Unsloth Studio,
# vLLM, Ollama, ...) and B-Line. Nothing is force-killed and nothing blocks: `to-bline` warns about a program that
# could serve a model still running (the desktop may stay -- the card guard warns about model servers, it never
# blocks) and goes on, and `to-llama` stops B-Line gracefully (SIGTERM; the KV spill is flushed on shutdown) and
# hands the card back.
#
#   scripts/bline-switch.sh to-bline   hand the card to B-Line (runs scripts/install.sh; finished steps are skipped;
#                                      extra arguments go to install.sh, e.g. --sudo for the optional clock step)
#   scripts/bline-switch.sh to-llama   give the card back: stop B-Line, then start your other server yourself
#   scripts/bline-switch.sh status     what runs: B-Line and other model servers
set -euo pipefail
BLINE_HOME=$(realpath -m "${BLINE_HOME:-$HOME/.local/share/bline}")
REPO=$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/.." && pwd)
CTL=$REPO/scripts/bline-ctl.sh
LAYOUT=$BLINE_HOME/layout

server_pids() {  # "PID COMM" of the running programs that look like an LLM server (B-Line's own copies excluded)
  local p c tag
  { pgrep -x 'llama-server|llama-cli|llama-quant|unsloth|ollama|vllm|koboldcpp|llamafile|lmstudio|sglang|tabby|xenithium-serve' 2>/dev/null || true
    pgrep -f 'vllm\.entrypoints|sglang\.launch|text-generation-launcher' 2>/dev/null || true; } | sort -un |
  while read -r p; do
    [ -n "$p" ] || continue
    c=$(cat "/proc/$p/comm" 2>/dev/null) || continue
    tag=$(tr '\0' '\n' < "/proc/$p/environ" 2>/dev/null | sed -n 's/^BLINE_TAG=//p')
    case $tag in "$BLINE_HOME:"*) continue ;; esac   # one of ours
    printf '%s %s\n' "$p" "$c"
  done
}

cmd=${1:-status}
case $cmd in
  to-bline)
    echo "== bline-switch: to-bline =="
    srv=$(server_pids)
    if [ -n "$srv" ]; then
      echo "WARNING: these look like model servers and are still running -- B-Line will start beside them and" >&2
      echo "both will fight the card for VRAM (you are responsible for this machine):" >&2
      printf '  pid %s: %s\n' $srv >&2
      echo "To hand the card over cleanly, stop them first (Quit Unsloth Studio, it takes its llama-server with it)." >&2
    fi
    echo "The card guard warns about model servers, it never blocks; the desktop may stay."
    echo "Running install.sh (finished steps are skipped) ..."
    cd "$REPO"
    if ! BLINE_SPILL_GIB=16 "$REPO/scripts/install.sh" --model qwen4 --bits 4 --downloader native --yes "${@:2}"; then
      echo "bline-switch: install.sh did not finish -- see its output above" >&2
      exit 1
    fi
    [ -f "$LAYOUT" ] || { echo "bline-switch: no $LAYOUT after the install: something is off" >&2; exit 1; }
    port=$(sed -n 's/^port=//p' "$LAYOUT" | head -1); port=${port:-8000}
    uiport=$(sed -n 's/^ui_port=//p' "$LAYOUT" | head -1)
    name=$(sed -n 's/^served_name=//p' "$LAYOUT" | head -1); name=${name:-qwen4-35b-a3b}
    keyfile=$(sed -n 's/^keyfile=//p' "$LAYOUT" | head -1)
    echo "== waiting for the server (a copy loads in 30-90 s; up to 3 min) =="
    ok=0
    for _ in $(seq 1 36); do
      if curl -fsS -m 3 -o /dev/null "http://127.0.0.1:$port/health" 2>/dev/null; then ok=1; break; fi
      sleep 5
    done
    "$CTL" status || true
    if [ "$ok" != 1 ]; then
      echo "bline-switch: not healthy after 3 min: check: scripts/bline-ctl.sh logs copy1" >&2
      exit 1
    fi
    echo
    echo "bline-switch: B-Line is up. For your agent:"
    echo "  Base URL: http://127.0.0.1:$port/v1"
    echo "  Model:    $name"
    [ -z "$keyfile" ] || [ ! -r "$keyfile" ] || echo "  API key:  $(cat "$keyfile")"
    [ -z "$uiport" ] || echo "  Web UI:   http://127.0.0.1:$uiport/ui"
    ;;
  to-llama)
    echo "== bline-switch: to-llama =="
    "$CTL" stop || echo "bline-switch: not everything stopped (see above)" >&2
    echo "The card is free. Start your other server now (Unsloth Studio / llama-server) and check: scripts/bline-switch.sh status"
    ;;
  status)
    echo "== B-Line =="
    if [ -f "$LAYOUT" ]; then "$CTL" status || true; else echo "no layout ($LAYOUT): install.sh has not served yet"; fi
    echo "== model servers (warned about, never blocked) =="
    srv=$(server_pids)
    if [ -n "$srv" ]; then printf '  pid %s: %s\n' $srv; else echo "  none"; fi
    ;;
  *) echo "usage: bline-switch.sh to-bline|to-llama|status" >&2; exit 2 ;;
esac