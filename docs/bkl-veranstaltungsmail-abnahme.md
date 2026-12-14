# Abnahme: E-Mail bei wesentlicher BKL-Änderung

`supabase/setup/bkl-event-change-mail.sql` legt Versandaufträge atomar mit der Änderung an. Diese Migration ist vorbereitet, nicht in der Beta eingespielt. Sie sendet keine E-Mails und ändert keine Zustimmung.

- Auslöser: Datum, Startzeit, Veranstaltungsort/Navigationsziel oder inhaltliche Regeln bzw. Strafzeiten eines bereits veröffentlichten regulären BKL.
- Kein Versandauftrag bei Erstveröffentlichung, erneuter Speicherung desselben Zustands, kosmetischen Änderungen oder einem Test-BKL.
- Pro Änderung und bestätigtem BKL-Konto ein Auftrag, einschließlich Zuschauerkonten. Die private Warteschlange enthält Konto-IDs, keine Mailadressen. Der Versanddienst muss die aktuell bestätigte Adresse erst beim Versand prüfen.
- Vor der Beta-Migration die mögliche Überschreibung neuerer Regeln durch einen alten Veranstaltungstab serverseitig absichern. Regelzustimmung separat behandeln: nur betroffene Teilnehmer, nur wenn erneute Bestätigung erforderlich ist; niemals Zuschauer. Es gibt keinen erneuten Zustimmungsaufruf in dieser Migration.
- Der bestehende geschützte Dienst kann die zusätzliche Queue nur bei serverseitig gesetztem `BKL_EVENT_MAIL_ENABLED=true` lesen. Ohne Flag bleibt der Zahlungspfad unverändert. Im Testmodus filtern sowohl Datenbank als auch Versanddienst auf das eine freigegebene Postfach. Der Dienst liest die aktuelle bestätigte Adresse erst beim Abholen des Auftrags. Vor der Beta-Freigabe muss der echte GMX-Versand mit diesem Filter geprüft werden. Versandannahme und Eingang separat bestätigen. Keine echten Kontoinhaber in diesem Test anschreiben.

Isolierter Datenbanktest: `node --test supabase/tests/event-change-mail.test.mjs`.
