#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 nxtlvltech. B-Line, built on Niluthon's Xenithium; Apache-2.0 (see LICENSE, NOTICE).
#
# bline-restore-tuning.sh - put this fork's host tuning back after a reinstall, or on a fresh clone of this repo on a
# machine of the same shape. install.sh seeds ~/.local/share/bline/copies.env only when it is missing, and then only
# with the low-RAM defaults: no VRAM cap, no decode tuning. On a card shared with the desktop an uncapped server
# plans for the whole card and the desktop starves (the first bring-up of this fork crashed that way). This script
# writes the tuned copies.env from scripts/data/bline-tuning-b70-shared.env -- an existing file is kept as
# copies.env.bak-<timestamp> -- and seeds the recorded hot-expert ranking from models/hot-rank/ into the repo's
# .cache/experts/<model folder>/hot-rank.xrc, only when that does not exist yet (a ranking the server has been
# training while serving is newer and is kept).
#
#   scripts/bline-restore-tuning.sh                       write the tuning, seed the ranking, say what is left
#   BLINE_HOME=/path scripts/bline-restore-tuning.sh      another state dir (default ~/.local/share/bline)
set -euo pipefail
BLINE_HOME=$(realpath -m "${BLINE_HOME:-$HOME/.local/share/bline}")
REPO=$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/.." && pwd)
TEMPLATE=$REPO/scripts/data/bline-tuning-b70-shared.env

[[ -f $TEMPLATE ]] || { echo "bline-restore-tuning: $TEMPLATE is missing" >&2; exit 1; }

# 1) the tuning itself
DST=$BLINE_HOME/copies.env
mkdir -p "$BLINE_HOME"
if [[ -e $DST ]]; then
  BAK=$DST.bak-$(date +%Y%m%d-%H%M%S)
  cp -a "$DST" "$BAK"
  echo "kept your existing tuning as $BAK"
fi
( umask 077; cp "$TEMPLATE" "$DST" )
echo "wrote $DST (cap 21 GiB, 160K context, vision off, MoE CPU path, prefill chunk 1024 -- the file's comments say what each line is for)"

# 2) the recorded hot-expert ranking (the model folder from the layout, then paths.conf, then the usual place)
MODEL=$(sed -n 's|^model=||p' "$BLINE_HOME/layout" 2>/dev/null | head -1 || true)
[[ -n $MODEL ]] || MODEL=$(sed -n 's|^BAKED_DIR=||p' "$BLINE_HOME/paths.conf" 2>/dev/null | head -1 | tr -d "'" || true)
[[ -n $MODEL ]] || MODEL=$HOME/models/qwen4-35b-a3b-w4
NAME=$(basename "${MODEL%/}")
RANK_SRC=$REPO/models/hot-rank/$NAME.xrc
[[ -f $RANK_SRC ]] || RANK_SRC=$(find "$REPO/models/hot-rank" -maxdepth 1 -name '*.xrc' 2>/dev/null | head -1 || true)
RANK_DST=$REPO/.cache/experts/$NAME/hot-rank.xrc
if [[ -n $RANK_SRC && -f $RANK_SRC ]]; then
  if [[ -e $RANK_DST ]]; then
    echo "hot-expert ranking already at $RANK_DST (the server's own is newer while you used it) -- kept"
  else
    mkdir -p "$(dirname "$RANK_DST")"
    cp "$RANK_SRC" "$RANK_DST"
    echo "seeded the hot-expert ranking: $RANK_SRC -> $RANK_DST"
  fi
else
  echo "no recorded ranking in $REPO/models/hot-rank/ -- the server retrains it while serving (slower for the first hours)"
fi

echo
echo "done. If B-Line is not installed yet (fresh machine): run scripts/install.sh --model qwen4 --bits 4 --no-serve --downloader native --yes"
echo "then, if another LLM server holds the card: scripts/bline-switch.sh to-bline   (otherwise: scripts/bline-ctl.sh start)"