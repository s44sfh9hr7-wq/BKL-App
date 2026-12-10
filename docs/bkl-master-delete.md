# Einen BKL endgültig löschen
Im Orga-Bereich als aktiver Master-Admin **BKL löschen** öffnen, den gewünschten
BKL bewusst auswählen und Name, Datum, Typ und Status im Bestätigungsdialog
prüfen. Die Funktion ist nicht vom Veranstaltungsstatus abhängig. Normale
Orga-Mitglieder und Teilnehmende dürfen weder löschen noch offene Löschungen
einsehen. Ein Löschvorgang erteilt keine Berechtigung, Nutzerkonten zu löschen.

Die Veranstaltung und unmittelbar verknüpfte Daten werden in einer
Datenbanktransaktion gelöscht. Dazu gehören Teams, Zahlungen, Teilnahme-
bestätigungen, QR-Daten, direkt zugeordnete Ergebnislisten und Galerie-Einträge.
Andere Veranstaltungen, Nutzerkonten, unabhängige Ergebnislisten und gemeinsam
verwendbare Streckenkarten sowie globale Dokumente bleiben erhalten. Bei einem
Verweis auf einen anderen BKL bricht die Löschung ab. Bereits empfangene E-Mails,
externe Videos und Backups werden nicht gelöscht.

Danach löscht die App nur Dateien im exakten Veranstaltungsordner des Galerie-
Buckets über die Storage API. Bei einem Abbruch steht im gleichen Menü
**Bereinigung offen**. Erst wenn auch die Storage-Prüfung keine Dateien mehr
findet, meldet die App die Löschung als vollständig. Die Datenbank behält nur
eine technische Sperre für die alte ID, damit ein alter Browser-Stand den
gelöschten BKL nicht wiederherstellt. Das bestehende Sicherheitsprotokoll
enthält genau einen Eintrag zur Datenbanklöschung (Veranstaltungs-ID,
auslösendes Master-Konto, Aktion und Zeitpunkt). Die Galerie kann zu diesem
Zeitpunkt noch offen sein. Eine Fortsetzung, auch durch einen anderen Master,
schreibt keinen weiteren Eintrag. Master können ihn lesen, nicht bearbeiten
oder löschen. Wird das ausführende Konto später gelöscht, kann der vorhandene
Kontoverweis gemäß Datenbankschema leer werden.

## Einbau und Prüfung
1. Auf einer isolierten Datenbank mit der BKL-Struktur das Skript
   `supabase/setup/bkl-master-delete.sql` und die Branch-App gemeinsam testen.
2. Mindestens zwei getrennte BKL und ein reguläres Konto anlegen. Den BKL mit
   Zahlung, QR-Scan, Ergebnisliste und Testbild als Master löschen. Die andere
   Veranstaltung, eine nicht verknüpfte gleichnamige Ergebnisliste und das Konto
   müssen unverändert bleiben. Denselben Test für einen Orga-Test-BKL wiederholen.
   Das Sicherheitsprotokoll muss in beiden Fällen genau einen Eintrag enthalten.
   PDF- und
   Streckenkarten-Buckets werden nicht angefasst.
3. Galerie mit einem echten Dummybild prüfen: Abbruch vor dem Storage-Aufruf,
   Menü neu öffnen, Bereinigung fortsetzen. Direkten Bildlink vor/nach der
   Löschung separat prüfen; ein zwischengespeicherter Link kann noch
   vorübergehend angezeigt werden. Falls der Galerie-Bucket Versionierung
   nutzt, müssen frühere Versionen für eine physische Löschung separat behandelt
   werden. Es werden keine Storage-Metadaten über SQL gelöscht.
4. Eine Veröffentlichung setzt eine gesonderte Freigabe und ein Backup voraus.
   Der Datenbank-Einbau allein aktiviert nicht die Browser-Oberfläche. Der alte
   direkte Löschpfad kann nach dem Datenbank-Einbau nicht mehr teilweise löschen;
   Datenbank und App daher im selben Wartungsfenster bereitstellen. Bereits
   endgültig gelöschte Daten lassen sich nicht durch Code-Rollback zurückholen.

Lokaler Test (PGlite 0.3.15): Abhängigkeit vorübergehend installieren
(`npm install --no-save --package-lock=false @electric-sql/pglite@0.3.15`),
danach `node --test supabase/tests/master-delete.test.mjs`. Der Test verwendet
ausschließlich Beispieldaten, echte PostgreSQL-Constraints und Rollen im
Speicher. Die App-RPCs und den Storage-Client testet er mit Testdoubles;
er führt keine Löschung in einem Supabase-Projekt durch.
