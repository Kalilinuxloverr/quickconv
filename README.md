# QuickConv

**Dateien umwandeln mit einer Handbewegung, direkt aus dem Finder.**
QuickConv sitzt in der Menüleiste. Du ziehst eine Datei, drückst kurz eine Taste, und ein Rad mit allen passenden Formaten erscheint unter dem Mauszeiger. Loslassen, fertig.

Kein Abo, kein Limit, alles passiert lokal auf deinem Mac.

**[⬇︎ QuickConv.dmg herunterladen](https://github.com/Kalilinuxloverr/quickconv/releases/latest/download/QuickConv.dmg)** · macOS 14 oder neuer · Intel und Apple Silicon

---

## So geht's

1. Eine Datei im Finder anklicken und **ziehen**.
2. Beim Ziehen kurz **⌃ control** drücken. Das Rad erscheint.
3. Über dem gewünschten Format **loslassen**. Die neue Datei liegt neben dem Original.

| Taste beim Ziehen | Rad | Beispiele |
|---|---|---|
| ⌃ control | Konvertieren | JPG, PNG, HEIC, WebP, AVIF, MP4, MP3, PDF, Word … |
| ⇧ shift | Aktionen | Komprimieren, ZIP, Entpacken, Infos, AirDrop, Mail, Metadaten entfernen, QR-Code lesen … |
| ⌥ option | Werkzeuge | Freistellen, Text erkennen, Drehen, Spiegeln, Zeitlupe, Rückwärts, 2× Tempo … |

Doch nicht? Kurz nichts tun, die Datei weit wegziehen oder dieselbe Taste noch einmal drücken, dann verschwindet das Rad. Ohne Ziehen geht's über das Symbol in der Menüleiste; dort lässt sich das Rad auch mit den Pfeiltasten und Return bedienen.

## Was QuickConv kann

- **Bilder:** JPG, PNG, HEIC, WebP, AVIF, TIFF, GIF, BMP, ICO, PDF
- **Videos:** MP4, MOV, MKV, WebM, GIF, Ton als MP3/M4A/WAV
- **Audio:** MP3, M4A, WAV, FLAC, Opus, AIFF
- **PDFs:** zu Bildern, Text, RTF, Word; zusammenfügen, Seiten trennen, drehen, komprimieren
- **Dokumente:** Word, RTF, ODT, HTML, TXT, Markdown → PDF und zurück
- **Werkzeuge:** Hintergrund entfernen, Text erkennen (OCR), drehen, spiegeln, halbe Größe, quadratisch, schwarzweiß, ohne Ton, 2× Tempo, Zeitlupe, rückwärts, lauter, Standbild
- **Aktionen:** komprimieren, Metadaten entfernen, ZIP, entpacken (ZIP, TAR, 7z, RAR …), Infos, Pfad kopieren, AirDrop, Mail, Terminal, verschieben

Dazu: Farbthemen (inklusive Regenbogen), Trackpad-Haptik, ein Verlauf der zuletzt erstellten Dateien und Liquid Glass ab macOS 26.

## Installieren

1. **[QuickConv.dmg](https://github.com/Kalilinuxloverr/quickconv/releases/latest/download/QuickConv.dmg)** herunterladen und öffnen.
2. **QuickConv** auf den Ordner **Programme** ziehen.
3. QuickConv öffnen. Beim ersten Mal blockiert macOS die App, weil sie nicht aus dem App Store kommt:
   - Die Warnung mit **„Fertig“** schließen.
   - **Systemeinstellungen → Datenschutz & Sicherheit** öffnen, ganz nach unten scrollen und bei QuickConv **„Dennoch öffnen“** klicken.
   - Falls macOS meldet, die App sei „beschädigt“, im Terminal ausführen und die App danach erneut öffnen:
     ```sh
     xattr -dr com.apple.quarantine /Applications/QuickConv.app
     ```
4. Die Einführung führt dich durch den Rest: Ordner freigeben, Farbe wählen, Autostart.

> Nach einem Update fragt macOS einmal neu nach dem Ordnerzugriff. QuickConv erledigt das direkt beim Start, nicht erst mitten beim Umwandeln.

## Einstellungen

Menüleiste → QuickConv → **Einstellungen …**

- Tasten für die drei Räder
- Rad ausblenden nach 2/3/5 Sekunden oder nie, und beim Wegziehen
- Farbthema: Bunt, Indigo, Ozean, Abendrot, Wald, Graphit, Regenbogen
- Konfetti, Töne, Trackpad-Haptik (leicht, mittel, stark)
- Speicherort: neben dem Original, Schreibtisch oder Downloads
- Bildqualität für JPG, HEIC und WebP
- Original nach dem Umwandeln in den Papierkorb legen
- Autostart beim Anmelden

## Selbst bauen

Voraussetzung: Xcode 26 oder neuer.

```sh
git clone https://github.com/Kalilinuxloverr/quickconv.git
cd quickconv
swift test        # Tests für Formate, Umwandlung und Aktionen
./build.sh        # lädt ffmpeg (Prüfsumme wird geprüft) und baut build/QuickConv.app und build/QuickConv.dmg
```

## Datenschutz

QuickConv arbeitet komplett offline. Es gibt keine Konten, keine Analyse und keine Netzwerkverbindungen; deine Dateien verlassen den Mac nicht.

## Lizenz

Der Code steht unter der [MIT-Lizenz](LICENSE).

Die DMG enthält [ffmpeg](https://ffmpeg.org) als statischen Build von [ffmpeg.martin-riedl.de](https://ffmpeg.martin-riedl.de) unter der GPL. Den Quellcode gibt es auf [ffmpeg.org](https://ffmpeg.org/download.html), die Build-Skripte unter [git.martin-riedl.de/ffmpeg/build-script](https://git.martin-riedl.de/ffmpeg/build-script).

Die Trackpad-Haptik steuert das Trackpad über das private macOS-Framework MultitouchSupport an, damit sie auch beim Ziehen aus dem Finder ankommt, während QuickConv nicht die aktive App ist. Fehlt das Framework, nutzt QuickConv die normale Haptik-Schnittstelle.
