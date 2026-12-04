# BKL: Konto- und Zahlungs-E-Mails

## Was sich ändert

- Supabase Auth verschickt die separate Konto-Bestätigung und Passwort-Wiederherstellung. HTML-Vorlagen stehen unter `supabase/templates/`; für den Betrieb sind sie im Projekt zu konfigurieren.
- Orga/Master verbuchen Zahlung im Bereich **Zahlungen**. Der Server liest das Startgeld der ausgewählten Veranstaltung (pro Person oder pro Team), prüft die Pflichtbestätigungen und verarbeitet die Buchung und ggf. Teilnahmebestätigung in einer Transaktion.
- Keine Mail bei Teilzahlung. Bei vollständiger Zahlung bekommt jedes aktive, registrierte Teammitglied eine einzelne Nachricht. Zahlungsanforderungen und Mail-Aufträge sind eindeutig; erneute Klicks auf eine bereits abgeschlossene Zahlung legen keine neuen Aufträge an.
- Das Protokoll unterscheidet offene Aufträge und Annahme durch den Maildienst. Annahme ist keine Garantie für Zustellung ins Postfach. Der Worker wiederholt fehlgeschlagene Versuche mit derselben Idempotenz-ID und stoppt vor Ablauf der Idempotenzfrist des Providers. Nach Ablauf: Anbieterprotokoll prüfen, nicht blind erneut senden.
- Diese Änderung rührt weder QR, Galerie noch PDFs an. Keine lokalen Demo-Teams werden als echte Datensätze importiert.

## Vor der Freischaltung in einer separaten Testumgebung

1. App-Branch ausschließlich mit einer Test-Supabase-URL und Test-Schlüsseln öffnen. Den bestehenden Supabase-Projektstand nicht als Testdatenbank verwenden. Test-Veranstaltungen für diesen Ablauf als normale Veranstaltung **im isolierten Testprojekt** anlegen: echte Testveranstaltungen der App werden serverseitig von der Buchung ausgeschlossen.
   Die neue Orga-Oberfläche bleibt standardmäßig deaktiviert. Setze nur im Test-Webclient `window.BKL_PAYMENT_MAIL_ENABLED = true` vor `app.js`, z. B. in der Test-`supabase-config.js`.
2. `supabase/setup/bkl-payment-mail.sql` einmalig mit dem vorhandenen Schema in das Testprojekt einspielen. Der Hauptstand wird dadurch nicht geändert.
3. Im Testprojekt die Bestätigungs- und Reset-Vorlagen in Supabase Auth hinterlegen; `{{ .ConfirmationURL }}` nicht entfernen. Auth Site URL und erlaubte Weiterleitungs-URLs auf die passenden App-URLs setzen, E-Mail-Bestätigung einschalten und SMTP mit einem autorisierten Absender konfigurieren. Link-Tracking des SMTP-Dienstes für Auth-Mails deaktivieren.
4. Edge Function `bkl-confirmation-mail` mit projektinternen Secrets `RESEND_API_KEY`, `BKL_MAIL_FROM`, `BKL_MAIL_WORKER_TOKEN` (lang und zufällig) und optional `BKL_MAIL_REPLY_TO` (Standard: offizielles BKL-GMX-Postfach) konfigurieren. Kein Secret in Repo, Browser oder Chat. Resend benötigt eine verifizierte Absenderdomain; die GMX-Adresse hier nicht als Absender ausgeben.
5. Die Funktion darf nur vom Scheduler per POST und mit `Authorization: Bearer <BKL_MAIL_WORKER_TOKEN>` aufgerufen werden. Für diesen Endpunkt muss die JWT-Prüfung am Gateway deaktiviert sein (Worker prüft seinen eigenen Token). Für den Test zunächst manuell mit Testdaten auslösen. Vor Freischaltung einen Scheduler (z. B. Supabase Cron mit pg_net und Secret in Vault) im selben Projekt einrichten; Takt z. B. jede Minute. Nur den Endpoint des jeweiligen Projekts verwenden.
6. Mit einem freigegebenen Testpostfach prüfen: Registrierung, Klick auf Bestätigungslink, Passwort-Reset inklusive Rücksprung, Teilzahlung ohne Mail, Vollzahlung mit genau einer Mail je aktiver Person, Wiederholungsversuch und Versandprotokoll. Erst nach bestandener Probe und Freigabe den bestehenden Stand umstellen und die Option im Hauptstand setzen.

## Lokale Tests

- `node --check app.js`; Worker-Test ab Node 22: `node supabase/tests/worker.test.mjs`.
- DB-Test: `cd supabase/tests && npm install --no-save --ignore-scripts @electric-sql/pglite@0.3.14 && node payment.test.mjs`. Der Test verwendet isolierte Tabellen und erfundene Adressen.
