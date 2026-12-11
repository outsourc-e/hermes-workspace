# Harness/Provider Contract — Buzz Desktop ↔ Goose ↔ Ollama

**Status:** verbindlich ab 2026-12-11 · **Guard:** `ops/bin/harness-doctor.sh`
**Anlass:** Zwei Fehlschläge in Folge („Provider is not configured: ollama", dann
dieselbe Klasse mit `openai`), weil Buzz und Goose je eine eigene Provider-Wahl
kannten und niemand wusste, wer schreibt.

## 1. Wer besitzt was

| Layer | Datei / Ort | Besitzer | Regel |
|---|---|---|---|
| Provider + Modell der Desktop-Agenten | `~/.config/goose/config.yaml` | **Buzz Desktop** (`Settings → Agent setup → Goose → Save defaults`) | Buzz schreibt diese Datei beim Speichern. Manuelle Edits sind flüchtig. |
| Agent-Identitäten | `~/Library/Application Support/xyz.block.buzz.desktop/agents/identities.json` | Buzz Desktop | Enthält Pubkey, Relay, Owner und den NIP-OA-`auth`-Tag. Wird beim Anlegen erzeugt — **kein manuelles `compute_auth_tag` nötig**. |
| Modelle | Ollama `:11434` | Ollama (launchd) | Dienst, kein App-Prozess. |

**Merksatz:** Buzz ist der Validator *und* der Schreiber. Goose ist der Leser.
Wer `config.yaml` von Hand ändert, ändert eine Datei, die beim nächsten
„Save defaults" überschrieben wird.

## 2. Feld-Mapping

| Buzz-Dialog | Goose-Config | Wirkung |
|---|---|---|
| Provider = `Ollama` | `active_provider: ollama` + `providers.ollama` | nativer Ollama-Pfad |
| Provider = `OpenAI` | `active_provider: openai` + `providers.openai` | OpenAI-kompatibel (lokale Server, Cloud) |
| Host | `providers.<id>.host` bzw. Top-Level `OLLAMA_HOST` | Endpunkt |
| Base URL | Basispfad-Override | nur bei OpenAI-kompatiblen Endpunkten |
| API key | `providers.<id>.api_key` | bei lokalem Endpunkt beliebig/leer |
| *(kein Feld)* | `providers.<id>.model` | **Modell wird im Dialog nicht gesetzt** — kommt aus der Config bzw. Ollama-Default |

Der Fehlertext `Provider is not configured: <id>` bedeutet immer: `active_provider`
zeigt auf `<id>`, aber `providers.<id>.configured` ist nicht `true` (oder der Block
fehlt). Genau das prüft `H02`/`H04`.

## 3. Modellwechsel — das Verfahren

1. Neues Modell in Ollama bereitstellen (`ollama pull`/`ollama cp`), **nicht** in
   Goose oder Buzz eintragen.
2. Buzz → `Settings → Agent setup → Goose → Provider`. Nur wenn sich der
   **Endpunkt** ändert, `Host` anpassen; für einen reinen Modellwechsel bleibt
   alles unverändert.
3. Modell in `providers.<id>.model` setzen (Buzz-Dialog oder einmalig per Editor,
   danach im Dialog „Save defaults", damit Buzz die Datei normalisiert).
4. `ops/bin/harness-doctor.sh` → alle Checks PASS.
5. Erste Nachricht an den Agenten im Kanal; Antwort = Modell lebt.

**Endpunkt-Stabilität:** `http://127.0.0.1:11434` ist der einzige dauerhafte
Endpunkt (launchd-verwaltet). `:8888` (Unsloth Studio) ist sitzungsgebunden —
pro Start ein neuer API-Key, kein LaunchAgent — und darf **nie** der
Dauerendpunkt eines Agenten sein. `:8555` ist der Flotten-Proxy und bleibt der
Flotte vorbehalten.

## 4. Fehlerbild → Ursache

| Symptom | Ursache | Fix |
|---|---|---|
| `Provider is not configured: X` | `providers.X.configured ≠ true` | Dialog öffnen, speichern |
| Agent antwortet nicht, kein Fehler | `goose-acp` läuft nicht | Buzz neu starten; `H10` prüfen |
| Erste Antwort 404 / „model not found" | Modell nicht in Ollama | `H06` prüfen, `ollama pull` |
| Antwort plötzlich kaputt nach Studio-Start/Stop | Host zeigt auf `:8888` | Host auf `:11434` |
| Alles grün, Agent stumm | Mac schläft / Relay-Session weg | Buzz-Fenster offen lassen; `buzz auth desktop list` |

## 5. Wer prüft wann

| Auslöser | Prüfung | Ort |
|---|---|---|
| stündlich | `harness-doctor.sh --quiet` — loggt nur FAILs | `~/hermes_scripts/hermes_watchdog.sh` (cron `0 * * * *`), Log `~/hermes_scripts/watchdog.log` |
| Test-Suite-Lauf | `T15 harness/provider contract` | `ops/tests/test-hermes-health.sh` |
| nach jedem Buzz-Dialog „Save defaults" | manuell | `ops/bin/harness-doctor.sh` |

Der stündliche Lauf ist die eigentliche Absicherung: Drift wird innerhalb einer
Stunde sichtbar, nicht erst wenn ein Agent stumm bleibt.

## 6. Was der Guard nicht kann

Er liest Buzz-Dateien, aber er bedient die GUI nicht: Ein Klick auf
„Save defaults" lässt sich nicht erzwingen. Er erkennt Drift innerhalb von
Sekunden statt beim nächsten Agenten-Auftrag — das ist der Zweck, nicht
Autoreparatur.
