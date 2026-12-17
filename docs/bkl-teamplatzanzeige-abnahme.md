# Abnahme: Anzeige freier Teamplätze

Startseite sowie die beiden Anmeldeknöpfe im Veranstaltungsdetail folgen derselben Antwort von `bkl_public_registration_summary`. Das Teamlimit, die Zahl bestätigter Teams und die aktuell buchbaren Plätze sind unterschiedliche Angaben. Der Server reserviert Plätze weiterhin nach den bisherigen Regeln.

| Testfall | Erwartung |
| --- | --- |
| Limit 50, 49 bestätigte Teams, ein eingesandtes unbezahltes Team, innerhalb des Anmeldefensters | 49 von 50 bestätigt, alle Plätze belegt, keine Anmeldeknöpfe |
| Dasselbe mit Limit 51 | 49 von 51 bestätigt, noch 1 Teamplatz frei, Anmeldeknöpfe sichtbar |
| Anmeldung manuell geschlossen oder Frist vorbei | Anmeldung geschlossen, keine Aussage „alle Plätze belegt“, keine Anmeldeknöpfe |
| Fehlende Veranstaltungszuordnung, leere Antwort oder Verbindungsfehler | Keine behauptete Platz- oder Teamzahl, keine Anmeldeknöpfe |
| Entwurf, private Testveranstaltung, Archiv oder fremde ID | Öffentliche Abfrage liefert keine Daten |
| Anmeldung ab 25.12.2026 00:00 Uhr (Europe/Berlin), wenn ein passender BKL veröffentlicht und zugeordnet ist | 24.12. um 23:59:59 Ortszeit geschlossen; ab 00:00 Uhr offen, wenn Plätze frei sind |

Keine echten Teams oder Veranstaltungen für diese Tests anlegen. Die Frist alleine legt keine Veranstaltung an und veröffentlicht nichts.
