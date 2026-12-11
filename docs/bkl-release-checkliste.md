# BKL-App: Abnahme vor Freigabe

Funktionen nur als abgenommen markieren, wenn der veröffentlichungsnahe Stand
mit passenden Rollen, isolierten Daten und erwarteten Ergebnissen geprüft ist.
Alte Reiter, lokale Simulation, Datenbanktabellen oder ein erfolgreicher Build
allein zählen nicht als Abnahme.

| Bereich | Wesentliche Abnahme | Stand zu Beginn |
|---|---|---|
| Konto | Externe Registrierung, Bestätigungslink, Login, Reset, Löschung und erneute Registrierung, sichtbarer GMX-Absender | Produktion: SMTP-Anmeldung scheitert mit 535 |
| Team | Kapitän, Einladung/Anfrage, 2–4 bei Einreichung, Aliase, persönliche Bestätigungen, Ersatzteilnehmer | Mitgliederansicht auf dem Arbeitszweig ergänzt; übrige Fälle offen |
| Zahlung | Konfigurierbarer Betrag je Person/Team, Teilbetrag ohne Bestätigung, voller verbuchter Betrag bestätigt automatisch; genau eine E-Mail pro berechtigtem Mitglied | SQL/Worker lokal testbar; echte Zustellung und Auslieferung offen |
| Veranstaltung | Status, Zeitpunkt und Limit mit serverseitiger Prüfung, Testmodus, unabhängige Ausgaben und Kopien | Zeitfenster und Testrollen nicht abgenommen |
| Rennen | Tatsächlicher Start, Stationsreihenfolge, Bonus/Quiz, Zielzeit, Orga-Prüfung, manueller Ausfallweg mit Grund, Strafzeiten | Einzelteile vorhanden; Gesamtdurchlauf offen |
| Karte & Ergebnisse | Veranstaltungsabhängige QR-Position, keine echten Bonusstandorte, Zugang nach Berechtigung, sechs Ranglistenspalten, Historie | Regression und Zugriffsprüfung offen |
| Inhalte | Galerie-Moderation, Sponsoren ohne Platzhalter, öffentliche aktuelle Rechtstexte, Master-only PDF-Verwaltung | Daten und Rollen separat prüfen |
| Administration | Rollenmodell, Konto-Sperren, Sicherheitsprotokoll, Wiederöffnung und Master-Löschung | Master-Löschung separat abgenommen; andere Eingriffe noch prüfen |

Regression: bestehende Oberfläche und Bedienung erhalten, reale Veranstaltungen
und Konten nicht für destruktive Tests verwenden, Test- und Produktivprojekt nie
verwechseln, SMTP-Zugangsdaten weder in Git noch in Protokolle schreiben.

### Manueller Zieleinlauf bei Netzausfall

Vor dem Frontend-Deploy die separat geprüfte SQL-Funktion aus
`supabase/setup/bkl-manual-finish.sql` installieren. Die aktive Rennverwaltung
speichert entweder die auf Papier notierte Polcher Ortszeit oder, wenn ohne Uhrzeit
abgeschickt, die aktuelle Serverzeit. Ein Pflichtgrund und die ausführende
Orga-Person werden protokolliert. Der Eintrag ersetzt weder einen QR-Einlauf noch
die danach vorgesehene Orga-Prüfung. Bei Abnahme mit zwei isolierten Teamdaten
je einen Papiernachtrag und einen bereits per QR erfassten Zieleinlauf prüfen.

### Weitere konkrete Abnahmefälle

- Bereits bezahltes Team: Nur dem bestätigten Ersatzmitglied nach persönlicher
  Alters-/Einwilligungsprüfung eine neue Teilnahmebestätigung zustellen. Keine
  zweite Zahlung und keine erneute Rundmail. Ausscheidende Person in der App informieren.
- Teilnahmeformular: Version der tatsächlich angezeigten Regeln/Bedingungen beim
  Einreichen prüfen und speichern. Veraltetes Formular nach Dokumenttausch nicht
  stillschweigend mit der neuen Version verbuchen. Foto-Freigabe bleibt freiwillig.
