# Entscheidungsvorlage: Kollaborationsschicht für unsere KI-Entwicklungs-Agenten

**Zielgruppe:** Geschäftsführung · **Status:** freigegeben, Umsetzung laufend · **Stand:** 2026-12-11

## Empfehlung (Kurzfassung)

Wir verbinden unsere bereits vorhandenen und bezahlten KI-Entwicklungs-Agenten (Goose, OpenCode, Hermes-Flotte) über eine gemeinsame, lückenlos dokumentierte Zusammenarbeitsschicht (Buzz). Jede Änderung, jede Freigabe und jede Beteiligung — ob Mensch oder Agent — wird zu einem signierten, unveränderlichen Protokolleintrag.

**Investition:** rund 1,5 Ingenieurtage Aufbau (überwiegend Werkzeugzeit, nicht Arbeitszeit), plus eine Woche Pilotbetrieb. Keine neuen Lizenzen, keine neue Plattforminfrastruktur.
**Erbetene Freigabe:** (1) Pilotbetrieb, (2) nach erfolgreichem Pilot die Stufe „externer Partner", (3) Benennung eines Freigabe-Verantwortlichen mit Tages-SLA.

## Stand heute (bewusst vor den Argumenten)

| Bereich | Stand |
|---|---|
| Technische Grundlage | hergestellt: Nachrichtenbus verbunden, Brücke gebaut, Werkzeuge einsatzbereit |
| Erster Agent im Kanal | **noch nicht aktiv** — es fehlen zwei Bedienschritte, die nur der Eigentümer ausführen kann |
| Nachweisführung | **noch keine Evidenz erzeugt** — entsteht erst mit dem ersten Agentenlauf |
| Pilot | nicht gestartet |

Diese Vorlage beschreibt Wert und Plan. Sie behauptet nicht, dass der Nutzen schon realisiert ist. Der ehrliche Status ist: die Infrastruktur steht, der erste Beweis fehlt noch.

## Ausgangslage

Die Werkzeuge existieren und werden täglich genutzt — aber isoliert in einzelnen Terminals. Wer was angeordnet, geändert und genehmigt hat, ist danach nur mühsam rekonstruierbar. Das kostet zweifach: bei Zertifizierungs-Audits (Nachweisführung) und bei der Einarbeitung externer Partner (Zugriffsregelung).

Messbare Ausgangsbasis für den späteren Vergleich (8 Wochen Projekthistorie): 31 Commits, davon 7 Korrektur- oder Rücknahme-Commits (~23 %).

## Warum jetzt — und was die Industrie zeigt

Die Wertsteigerung durch KI-Agenten entsteht nach heutigem Erkenntnisstand **nicht** durch „Agenten schreiben Code", sondern durch Struktur: Verifikation, Freigabe, Messung.

- **Google** (Fallstudie, FSE 2025): 74 % der Code-Änderungen bei Großmigrationen automatisch erstellt; eine Migration, die manuell zwei Jahre dauerte, wurde in etwa der halben Zeit abgeschlossen — mit menschlicher Steuerung bei Identifikation, Review und Rollout.
- **Meta** (FSE 2024): KI-generierte Testverbesserungen werden erst nach harter automatischer Verifikation (baut, läuft, deckt mehr ab) in Produktion übernommen — 73 % Akzeptanzquote.
- **Gegenbefund** (Vercel-Studie 2025): ohne Review-Gates korreliert KI-generierter Code mit 41 % mehr Fehlern. Agenten-Tempo ohne Prüfschleusen heißt nur: Fehler schneller versenden.

**Konsequenz:** Wir bauen den Teil, der den Unterschied macht — Prüfschleusen, Nachweisführung, Messung — und hängen die Agenten dort ein.

## Was die Schicht liefert

**1. Entwicklungsgeschwindigkeit.** Zwei unabhängige Coding-Agenten arbeiten parallel an denselben Projekten, mit getrennten Identitäten und Rechten. Der Engpass verschiebt sich vom Agenten-Bedienen zur Aufgaben-Formulierung und -Prüfung.

**2. Zertifizierungsnachweise als Nebenprodukt.** Der aufwendigste Teil von ISO 27001 und SOC 2 im Entwicklungsbereich ist die Nachweisführung über Änderungsmanagement und Zugriffe. Hier entsteht sie im Betrieb: Change Management (A.8.32 / CC8.1), sichere Entwicklung (A.8.25, A.8.28), Protokollierung (A.8.15/A.8.16 / CC7.2), Zugriffssteuerung (A.8.2/A.8.3 / CC6.1), Partnerbeziehungen (A.5.19–A.5.22).

*Ehrliche Einordnung:* Das System liefert die **Evidenz**, nicht die Zertifizierung. Richtlinien, Risikoregister und Management-Review bleiben menschliche Arbeit. Und: Evidenz entsteht erst mit echtem Betrieb — heute liegt sie noch nicht vor. „Buzz macht uns ISO-ready" wäre überverkauft; „Buzz nimmt der Zertifizierung den teuersten Handarbeitsteil ab, sobald es läuft" ist korrekt.

**3. Partner-Integration ohne Schlüsseltausch.** Externe Entwickler und deren Agenten bekommen eigene Identitäten mit projektgenauen Rechten — nie unsere Zugangsdaten. Rechte werden erteilt und entzogen, ohne dass Passwörter die Firma verlassen. Dasselbe Muster trägt später eine skalierbare „Software-Factory": jede Agentenrolle ist eine Identität mit definiertem Zugriff; eine neue Instanz ist ein Schlüssel plus eine Freigabe.

**4. Lern-Loop.** Jede erledigte Aufgabe ist ein auswertbarer Datensatz: Auftrag, Kontext, Ergebnis, Freigabe. Daraus entstehen bessere Arbeitsanweisungen für Agenten, ein Trainingskorpus für künftige Modelle und eine belastbare Antwort auf die Frage „warum ist dieser Code so". Der Lerneffekt ist ein Nebenprodukt der Dokumentation, kein Zusatzprojekt.

## Risiken

| Risiko | Einordnung | Gegenmaßnahme |
|---|---|---|
| Verfügbarkeit der lokalen Modell-Lane | Der Agent läuft nur, wenn der Modellserver läuft — aktuell kein Dauerbetrieb | Modellserver als Dienst einrichten oder Zweitweg konfigurieren; Verfügbarkeit ist Teil der Abnahme |
| Ein Arbeitsplatzrechner als Engpass | Agenten und Betrieb laufen auf einer Maschine | Pilot misst real; Server-Umzug ist vorbereitet (Runbook existiert) |
| Nachvollziehbarkeit der eigenen Änderungen | Umfangreiche Umbauten liegen noch unversioniert | Vor Pilotbeginn abschließen und versionieren — sonst ist der Audit-Trail lückenhaft |
| Schlüsselverwahrung | Wird zur kritischen Disziplin | Jede Identität eigener Schlüssel; quartalsweise Prüfung |
| Externer Dienst für den Nachrichtenbus | Datenresidenz-Fragen bei Kundendaten | Projektdaten klassifizieren; Compliance-Kanäle ohne Agentenzugriff |
| „Niemand gibt frei" | Häufigste Fehlerursache solcher Setups — technisch gesund, organisatorisch tot | Freigabe-Verantwortlicher mit Tages-SLA (Bestandteil der Freigabe) |
| Qualitätsrisiko bei Agenten-Code | Branche: 41 % mehr Fehler ohne Prüfschleusen | Review-Gate ist Pflichtbestandteil, nie optional |

## Zeitplan und Messgrößen

| Phase | Zeit | Inhalt | Status |
|---|---|---|---|
| Grundlage | Tag 1–3 | Bus verbunden, Brücke gebaut, Werkzeuge geprüft | erledigt |
| Aktivierung | Tag 3 | Erster Agent im Kanal, ein Funktionstest mit echtem Werkzeugzugriff | **offen: 2 Bedienschritte** |
| Absicherung | Tag 4–5 | Dauerbetrieb des Modellservers, Testsuite grün, Änderungen versioniert | offen |
| Pilot | Woche 2 | Ein echtes Projekt, Aufgaben ausschließlich über den Kanal | nicht gestartet |
| Go/No-Go | Ende Woche 2 | Entscheidung nach Messgrößen | — |
| Partnerstufe | nach Go | Erster externer Entwickler mit eigenen Rechten | — |

**Pilot-Messgrößen (vorab definiert):** Anteil der Commits aus Kanal-Aufgaben · Zeit von Aufgabe bis mergefähigem Ergebnis · Fehler-/Rücklaufquote gegen Baseline 23 % · Einhaltung der Freigabe-SLA.

## Entscheidungen, die jetzt anstehen

1. **Freigabe-Verantwortlicher benennen** (Tages-SLA). Ohne diese Rolle ist das häufigste Scheiternsrisiko unadressiert.
2. **Modell-Lane als Dauerbetrieb bestätigen.** Kleine technische Entscheidung mit großer Wirkung: ohne dauerhaft laufenden Modellserver ist der Agent nach jedem Neustart tot.
3. **Partnerstufe erst nach dem Pilot-Gate.** Kein Vorgriff, auch wenn technisch vorbereitet.

## Empfehlung

Freigabe erteilen und die zwei verbleibenden Bedienschritte diese Woche abschließen. Der Aufwand ist gering, die Werkzeuge sind vorhanden, und der größte Nutzen (Nachweisführung, Partnerskalierung, Lern-Loop) ist Nebenprodukt des Betriebs. Das Pilot-Gate nach zwei Wochen begrenzt das Risiko auf wenige Ingenieurtage.
