# Changelog

Alle wichtigen Änderungen an QuickConv. Versionen folgen [Semantic Versioning](https://semver.org/lang/de/).

## [1.1.0] – 2026-12-02

### Neu
- **Ordnerzugriff gleich in der Einführung:** Schreibtisch, Dokumente, Downloads und iCloud Drive werden vorab freigegeben. Kein macOS-Fenster mehr mitten beim Umwandeln. Nach einem Update fragt QuickConv beim Start automatisch neu.
- **Das Rad verschwindet von selbst:** nach 3 Sekunden ohne Bewegung oder wenn du die Datei weit wegziehst. Dieselbe Taste noch einmal drücken schließt es ebenfalls. Beides ist in den Einstellungen anpassbar.
- **Farbthemen:** Bunt, Indigo, Ozean, Abendrot, Wald, Graphit und **Regenbogen** mit schimmernden Kugeln, drehendem Farbring und Regenbogen-Konfetti.
- **Trackpad-Haptik:** spürbares Einrasten auf jedem Format, ein Tick beim Tastendruck, ein Doppel-Tick beim Umwandeln und ein eigenes Muster für „fertig“ und „Fehler“. Funktioniert auch, während der Finder vorne ist. Stärke einstellbar.
- **Neue Werkzeuge:** Spiegeln (Bild, Video), Zeitlupe und Rückwärts (Video, Audio).
- **Neue Aktionen:** Infos (Größe, Auflösung, Länge, Seiten), Per Mail, Entpacken (ZIP, TAR, 7z, RAR …).
- **Neue Einstellungen:** Speicherort (neben dem Original, Schreibtisch, Downloads), Bildqualität, Original in den Papierkorb, Ausblende-Verhalten, Konfetti, Haptik.
- **Verlauf:** Die zuletzt erstellten Dateien stehen im Menüleisten-Menü, ein Klick zeigt sie im Finder.
- **Zuletzt benutzt:** Ein Punkt markiert das Format, das du für diese Dateiart zuletzt gewählt hast.
- **Animationen:** Druckwelle beim Öffnen, die Kugeln wirbeln heraus, das gewählte Format leuchtet. Mit „Bewegung reduzieren“ (Bedienungshilfen) bleibt es ruhig.
- **Tastatur:** Im Rad aus dem Menü wählen die Pfeiltasten ein Format, Return wandelt um. ⌘W schließt Fenster, ⌘, öffnet die Einstellungen.

### Behoben
- Blaues Viereck um das markierte Format: Das Leuchten wurde im Glas-Layer eckig abgeschnitten.
- Farbige Kugeln saßen schief: Das Glas benachbarter Kugeln floss ineinander. Der Ring wächst jetzt mit der Zahl der Formate, damit immer Abstand bleibt.
- Eine einzeln gezippte Datei landete im Archiv in einem zusätzlichen Ordner.
- Am Bildschirmrand schloss sich das Rad manchmal sofort wieder.
- Ein Klick auf die Anzeige während einer laufenden Umwandlung ließ das Ergebnis verschwinden. Liefen mehrere Aufträge gleichzeitig, ging das Ergebnis des älteren verloren.
- „Einführung anzeigen“ öffnete auf der letzten Seite und schaltete den Autostart wieder ein.
- Zwei Räder auf derselben Taste: Jetzt tauschen die beiden ihre Tasten, statt dass eins unerreichbar wird.
- Verschieben in den Ordner, in dem die Datei schon liegt, benannte sie um. Dateien ohne Endung ließen sich nicht verschieben.
- Schlug eine Umwandlung fehl, blieben halbfertige Dateien oder Ordner liegen.
- Nach einem Update konnten alte und neue Version gleichzeitig laufen.

## [1.0.0] – 2026-11-16

### Neu
- Datei im Finder ziehen und kurz ⌃ drücken: Das Rad öffnet sich, über dem Format loslassen, fertig.
- Umwandeln von Bildern (JPG, PNG, HEIC, WebP, AVIF, TIFF, GIF, BMP, ICO, PDF), Videos (MP4, MOV, MKV, WebM, GIF), Audio (MP3, M4A, WAV, FLAC, Opus, AIFF), PDFs und Dokumenten (Word, RTF, ODT, HTML, TXT).
- Aktionen-Rad (⇧): Komprimieren, Metadaten entfernen, zu PDF zusammenfügen, QR-Code lesen, ZIP, Pfad kopieren, AirDrop, Terminal, Verschieben.
- Werkzeuge-Rad (⌥): Freistellen, Drehen, halbe Größe, Quadrat, Schwarzweiß, ohne Ton, 2× Tempo, lauter, Standbild, PDF-Seiten trennen, Text erkennen, Bild kopieren.
- Einführung beim ersten Start, Liquid Glass ab macOS 26, ffmpeg eingebaut, läuft auf Intel und Apple Silicon ab macOS 14.

[1.1.0]: https://github.com/Kalilinuxloverr/quickconv/releases/tag/v1.1.0
