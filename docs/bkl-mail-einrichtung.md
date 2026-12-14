# BKL: Konto- und Zahlungs-E-Mails

## Konto-E-Mails

Supabase Auth verschickt separate Mails für Registrierung und Passwort-Reset. Die Vorlagen unter `supabase/templates/` werden im Supabase-Projekt hinterlegt; `{{ .ConfirmationURL }}` nicht entfernen. Der GMX-Absender lautet `bkl-polch@gmx.de`. Die SMTP-Einstellungen in Auth und im Zahlungsdienst sind getrennt.

### Änderung der Konto-Adresse

„Mein Profil → E-Mail ändern“ startet die Bestätigung über Supabase Auth. Vorlage: `supabase/templates/email-change.html`, Betreff: **BKL Polch: Neue E-Mail-Adresse bestätigen**. Bestätigungslink und neue Adresse werden von Supabase eingesetzt. Bei aktivierter sicherer Adressänderung verwendet Supabase die Vorlage für die bisherige und die neue Adresse; sie setzt bei keinem der beiden Texte voraus, in welchem Postfach sie angezeigt wird.

Abnahme nur mit einem isolierten, bestätigten Testkonto und zwei ausdrücklich freigegebenen Adressen. Einstellungen unverändert lassen. Prüfen: alter Login bleibt vor der nötigen Bestätigung gültig, beide erwarteten Nachrichten zeigen tatsächlichen GMX-Absender und BKL-Design, und die Adressänderung ist erst nach allen erforderlichen Bestätigungen wirksam. Adressen echter BKL-Konten nicht ändern. Die getrennte Sicherheitsmeldung nach erfolgreicher Änderung ist nur dann zu erwarten, wenn sie im Projekt ausdrücklich aktiviert ist.

## Zahlungs-E-Mails

Die Orga verbucht Zahlungen serverseitig. Startgeld und Abrechnungsart stammen aus dem ausgewählten BKL. Bei vollständiger Zahlung werden Teilnahmebestätigung und je ein Versandauftrag pro bestätigtem aktivem Mitglied gemeinsam gespeichert. Bei Teilzahlung entsteht kein Auftrag. Erneute Buchung nach der Bestätigung führt nicht zu doppeltem Versand. In der nicht freigeschalteten Beta sind keine lokalen Scheinbuchungen möglich.

1. Datenbankskript `supabase/setup/bkl-payment-mail.sql` zuerst gegen eine kompatible isolierte Datenbank prüfen. Die ursprüngliche Löschtest-Datenbank hat nicht das notwendige Zahlungsschema. Keine Testdaten in bestehende BKL oder Teams importieren.
2. Funktion `bkl-confirmation-mail` mit aktiver JWT-Prüfung bereitstellen. Interne Secrets: `BKL_GMX_SMTP_PASSWORD` (GMX-App-Passwort), `BKL_MAIL_WORKER_TOKEN` (zufällig und separat), `BKL_MAIL_MODE` (zunächst `test`), `BKL_MAIL_TEST_TO` (ein ausdrücklich freigegebenes Testpostfach). Keine Secrets im Repository oder im Chat ablegen.
3. Der serverseitige Aufrufer benötigt sowohl einen gültigen Supabase-JWT in `Authorization` als auch den separaten Token im Header `x-bkl-worker-token`. Der Worker verwendet `mail.gmx.net:465` mit TLS und GMX als sichtbare Absenderadresse. Im Testmodus werden nur Aufträge für die konfigurierte Testadresse abgeholt und gesendet.
4. Eine isolierte Buchung vom Orga-Formular bis zum Posteingang testen: Teilzahlung ohne Mail, Vollzahlung, je eine Mail pro aktivem Mitglied, kein zweiter Versand bei Wiederholung. SMTP-Annahme und tatsächliche Zustellung separat protokollieren. Bei einer nicht eindeutigen SMTP-Antwort bleiben Aufträge zur Prüfung gesperrt. Nur eindeutig vorübergehende SMTP-Fehler werden erneut versucht.
5. Erst danach den Scheduler im Beta-Projekt einrichten, SMTP und Versandweg prüfen und `window.BKL_PAYMENT_MAIL_ENABLED = true` vor `app.js` in der Beta aktivieren. Vor Freigabe keine echten Teilnehmer anschreiben.

Die Vorlagen für Ersatzteilnahme, wesentliche Veranstaltungsänderung und Kontolöschung sind vorbereitet; ihre realen Auslöser sind nicht in diesem Zahlungsablauf enthalten.

## Tests

`node --check app.js`; danach mit installiertem PGlite `node --test supabase/tests/*.test.mjs`. Die lokalen Tests senden keine echten Mails.
