# Agent harness configs (external buzz-acp path)

Status: **vorbereitet, nicht aktiv** (Stand 2026-12-11).

Diese Configs starten einen eigenen `buzz-acp`-Prozess pro Identität
(`ops/bin/buzz-agent.sh <name>`). Sie brauchen ein Agenten-Keypair und einen
NIP-OA-Auth-Tag.

Der aktive Weg ist derzeit der Buzz-Desktop-native Agent (Harness-Plugin,
Settings → Agent setup), der keine eigenen Keys braucht. Diese Dateien bleiben
als dokumentierter Alternativpfad für Agenten, die der Desktop nicht startet.
