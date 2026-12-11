#!/usr/bin/env bash
# model-inventory.sh — enumerate ALL local models before any model decision.
# Präventionsregel N1: keine Modell-Empfehlung ohne vorherigen Lauf dieses Skripts.
# Coverage: ollama, goose, atomic-agent, lmstudio, HF-hub, model-quarantine, App-Support, Home-GGUF-Sweep.
set -u

hr() { printf '\n=== %s ===\n' "$1"; }

hr "OLLAMA"
ollama list 2>/dev/null

hr "GOOSE (~/.local/share/goose/models)"
ls -lh ~/.local/share/goose/models 2>/dev/null | awk 'NR>1{print $5"\t"$NF}'

hr "ATOMIC-AGENT (~/.atomic-agent/models)"
du -sh ~/.atomic-agent/models/models/* 2>/dev/null

hr "LM STUDIO (~/.lmstudio/models)"
du -sh ~/.lmstudio/models/* 2>/dev/null

hr "HF-HUB (~/.cache/huggingface/hub)"
du -sh ~/.cache/huggingface/hub/models--* 2>/dev/null
du -sh ~/.cache/huggingface/hub/datasets--* 2>/dev/null

hr "MODEL-QUARANTINE (~/.model-quarantine)"
ls ~/.model-quarantine 2>/dev/null
du -sh ~/.model-quarantine/*/* 2>/dev/null

hr "APP-SUPPORT MODELLE"
du -sh "$HOME/Library/Application Support"/*/models 2>/dev/null

hr "HOME-SWEEP: GGUF >100MB (ohne .Trash)"
find "$HOME" -maxdepth 6 -iname '*.GG[U]F' -size +100M -not -path '*/.Trash/*' \
  -exec ls -lh {} + 2>/dev/null | awk '{print $5"\t"$NF}'

hr "FOOTPRINT"
du -sh ~/.ollama/models ~/.local/share/goose/models ~/.atomic-agent/models \
      ~/.lmstudio/models ~/.cache/huggingface/hub 2>/dev/null
