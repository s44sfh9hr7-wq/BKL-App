# Abnahme: E-Mail bei wesentlicher BKL-Änderung

Entwurf im Repository, nicht in Supabase installiert oder aktiviert.

- Datum, Startzeit, Veranstaltungsort/Navigationsziel oder geänderte Regeln/Strafen bei bereits veröffentlichtem regulärem BKL. Keine Erstveröffentlichung, kosmetische Änderung oder Testveranstaltung.
- Pro Änderung und bestätigtem BKL-Konto ein Auftrag, einschließlich Zuschauerkonten. Die private Queue speichert Konto-IDs; die bestätigte Adresse wird beim Abholen geprüft. Keine Aufforderung an Zuschauer, Regeln erneut zu akzeptieren.
- Die SQL-Datei `supabase/setup/bkl-event-change-mail.sql` legt keine Freigabefenster an. Erfassung und Versand benötigen getrennte Freigaben für genau diese Veranstaltung, jeweils mit Ablauf. Der Schutz des Regelwerks vor alten Formularen ist bereits separat in der Beta vorhanden.
- `bkl-event-change-mail` ist ein unabhängiger Worker. Er prüft dieselbe Veranstaltungs-ID in Abfrage und Antwort. Ohne `BKL_EVENT_CHANGE_MAIL_ENABLED` und eigenes Worker-Token findet kein Versand statt. Testversand verlangt das freigegebene Postfach in `BKL_EVENT_CHANGE_TEST_RECIPIENT`; das Postfach ist sowohl in der Abfrage als auch vor SMTP begrenzt. Ohne Testpostfach ist eine zusätzliche Freigabe über `BKL_EVENT_CHANGE_MAIL_REAL_ENABLED` nötig. Den alten Schalter nicht verwenden.
- Eindeutige SMTP-4xx dürfen erneut versucht werden. Unklare Zustellung, verlorene Bestätigung oder permanente Fehler werden nicht automatisch wieder versendet.
- Lokale Prüfungen ohne SMTP: `node --test supabase/functions/bkl-event-change-mail/worker.test.mjs supabase/tests/event-change-mail.test.mjs` (Datenbanktest mit PGlite 0.3.15). Echte SMTP-Annahme und Posteingang sind getrennt nachzuweisen. Keine echten Kontoinhaber während des Tests anschreiben.
