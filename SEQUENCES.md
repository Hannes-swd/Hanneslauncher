# Abläufe mit Wenn und Solange

Unter **Einstellungen → Apps → Abläufe** legst du zuerst den Unterablauf an,
den die Bedingung starten soll. Er kann mehrere normale Schritte enthalten.
Im Hauptablauf fügst du eine HTTP-Anfrage und danach **Wenn** oder **Solange**
hinzu. Wähle den Unterablauf aus und gib Feld, Vergleich und Wert ein.

## Wetter prüfen

Angenommen, deine Wetter-API liefert

```json
{"current":{"weather_code":0,"temperature":4.5},"hourly":{"temperature":[4,6]}}
```

1. Erstelle „Sonnenschein“ mit einer Nachricht oder einer App deiner Wahl.
2. Erstelle „Wetter prüfen“ und rufe darin die URL deiner Wetter-API per GET ab.
3. Füge **Wenn** hinzu, wähle „Sonnenschein“ und stelle `current.weather_code` **=** `0` ein.
4. Teste den Ablauf. Bei Code 0 läuft „Sonnenschein“ einmal. Bei anderen Codes geht es direkt mit dem nächsten Schritt weiter.

Die Bedeutung der Codes hängt von deiner API ab. Passe die Feldnamen an ihre Antwort an.

| JSON-Feld | Vergleich | Wert | Wirkung im Beispiel |
| --- | --- | --- | --- |
| `current.temperature` | < | `5` | Führt den Unterablauf aus |
| `hourly.temperature.0` | ≥ | `6` | Überspringt ihn, der erste Wert ist 4 |
| `current.weather_code` | ≠ | `0` | Überspringt ihn |

Punkte trennen verschachtelte Felder. Listen beginnen bei Index 0.
Für Zahlen gibt es **=, ≠, <, ≤, >, ≥**. Schreibe Dezimalzahlen mit Punkt.
Für Text und Wahrheitswerte verwende **=** oder **≠**. Gib Text ohne Anführungszeichen
und Wahrheitswerte als `true` oder `false` ein. Groß- und Kleinschreibung zählt.
Zahlen in Anführungszeichen in der API-Antwort sind Text.

## PC aufwecken und RustDesk starten

Ersetze `SERVER` durch die Adresse des Rechners mit dem Python-Dienst.
Bei jeder HTTP-Anfrage trägst du im Header-Feld `X-Token: DEIN_TOKEN` mit
deinem eigenen Token ein. Der Token wird in den Ablaufdaten gespeichert.
Teile keine Backups mit Zugangsdaten. HTTP überträgt den Token unverschlüsselt.
Verwende ein vertrauenswürdiges Netz oder einen geschützten Zugang.

Lege zwei Unterabläufe an.

| Ablauf | Schritte in dieser Reihenfolge |
| --- | --- |
| PC wecken | GET `http://SERVER:8787/wake` |
| Erneut prüfen | 5 Sekunden warten, dann GET `http://SERVER:8787/status` |

Erstelle anschließend den Hauptablauf „PC verbinden“.

1. **HTTP** – GET `http://SERVER:8787/status`
2. **Wenn** – „PC wecken“ auswählen und `pc_online` **=** `false` einstellen.
3. **Solange** – „Erneut prüfen“ auswählen und `pc_online` **=** `false` einstellen. Das Limit von 60 entspricht fünf Minuten Wartezeit zuzüglich der Anfragen.
4. **URL öffnen** – `rustdesk://connect/123456789` mit der eigenen RustDesk-ID verwenden. Alternativ kannst du RustDesk über die App-Auswahl öffnen. [Hinweise zu RustDesk-Links](https://github.com/rustdesk/rustdesk/issues/616)

Ist der PC schon online, überspringt der Launcher beide Unterabläufe.
Andernfalls sendet er genau einen Wake-Befehl. Der Server prüft den SSH-Port 22.
RustDesk kann etwas später bereit sein. Füge bei Bedarf vor dem Link eine kurze
Pause ein. RustDesk kann eine Anmeldung oder Bestätigung verlangen.

## Ausführung und Fehler

- **Wenn** prüft die letzte HTTP-Antwort im aktuellen Ablauf. Anfragen im Wenn-Unterablauf ändern diese Antwort im Hauptablauf nicht. Du kannst daher mehrere Bedingungen auf dieselben Daten anwenden.
- **Solange** prüft vor dem ersten Durchlauf und nach jeder Wiederholung. Die letzte HTTP-Antwort des Schleifendurchlaufs wird dabei zur neuen Antwort im Hauptablauf. Baue eine Wartezeit ein, um den Server zu schonen.
- Das Limit ist zwischen 1 und 1000 einstellbar. Ist die Bedingung nach dem letzten erlaubten Durchlauf noch erfüllt, stoppt der Ablauf.
- Fehlende Felder, null, ungültige Antworten, unpassende Vergleiche, Fehler im Unterablauf und Schleifen ohne neue Antwort stoppen den Ablauf auch bei deaktiviertem Fehlerstopp. Für HTTP-Antworten in Abläufen mit Bedingungen gilt ein Limit von 1.048.576 Zeichen.
- Testen führt die Aktionen wirklich aus. Zum Ausprobieren kannst du zuerst eine Nachricht als Unterablauf verwenden.
