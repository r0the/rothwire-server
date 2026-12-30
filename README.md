# Rothwire Server

Lokale macOS-App für einen Mac als Server: richtet **SSH**, **Bildschirmfreigabe (VNC)** und einen **WireGuard-Servertunnel** ein, überwacht sie laufend, prüft die wichtigsten macOS-Einstellungen dagegen und überwacht zusätzlich den **OpenCode-Server** auf dem Mac. Jedes Feature ist einzeln ein- und ausschaltbar.

Der Name ist bewusst „Server“: Die App ist der Server-Teil einer kleinen Produktfamilie – ein Client für Mac, iPhone oder iPad kann später dazukommen. Die WireGuard-Client-Profile sind bereits Standard-`.conf`-Dateien und damit mit jedem WireGuard-Client nutzbar.

## Bausteine

| Baustein | Rolle |
| --- | --- |
| `RothwireCore` | Zustand, Checks, Reconciliation, WireGuard-Konfiguration und -Supervisor, OpenCode-Überwachung, Statusmodell. Ohne UI. |
| `rothwire-serverd` | LaunchDaemon (root). Einziger privilegierter Prozess: liest den Zustand, setzt ihn um, startet/supervisiert `wireguard-go`, schreibt den Status. |
| `rothwire-server` | CLI mit denselben Funktionen für Terminal und Diagnose. |
| `Rothwire Server.app` | SwiftUI-Menüleisten-App (ungesprivilegiert): Seitenleiste mit SSH, VNC, WireGuard, Clients, OpenCode und Einstellungen; Liquid-Glass-Oberfläche (ab macOS 26, davor Material-Fallback). |
| `RothwireServer-<version>.pkg` | Installer: App nach `/Applications`, Dienst, LaunchDaemon, gebündelte WireGuard-Werkzeuge. |

## Bedienung

1. Paket installieren (Administratorkonto nötig). Der Installer legt den Zustand mit allen drei Features an und startet den Dienst. Eine ältere Installation namens „Remote Access“ wird dabei übernommen und entfernt.
2. `Rothwire Server` öffnen. Die Seitenleiste führt zu **SSH**, **VNC** und **WireGuard**. Jede Seite zeigt den Schalter des Features und alle zugehörigen Checks mit Sollwert, Istwert und Hinweis. „Jetzt prüfen & reparieren“ in der Seitenleiste stößt den Dienst sofort an.
3. Unter **Clients** Geräte anlegen: Schlüsselpaar und nächste freie Adresse werden erzeugt, der Status pro Client (Handshake, Transfer) erscheint direkt in der Liste, Details und Aktionen in einem Dialog. Die Konfiguration (Standard-`.conf`, importierbar in der offiziellen WireGuard-App) enthält den privaten Schlüssel des Clients und erscheint im Client-Dialog als QR-Code; der Klartext wird nicht angezeigt. Über „Konfiguration sichern…“ lässt sie sich in eine Datei schreiben. Der Endpoint der Profile wird automatisch bestimmt: öffentliche IP, wenn sie von aussen erreichbar ist, sonst die lokale IP des Macs (siehe **Checks**). Ohne ermittelbare IP fällt das Profil auf die WireGuard-IP des Servers (`10.77.0.1`) zurück.
4. Unter **Einstellungen** Benutzer (SSH- und VNC-Zugriff), optionalen manuellen Endpoint, UDP-Port und optionalen Client-DNS pflegen. **DynDNS** hat eine eigene Seite direkt unter WireGuard (Schalter, Hostname, Update-URL, Benutzername, Passwort, Checks). **System** zeigt die System- und macOS-Checks sowie Dateien und Versionen. Ist kein Endpoint eingetragen, ermittelt der Dienst die öffentliche IP und prüft, ob der UDP-Port über den Router von aussen erreichbar ist. Ist DynDNS aktiv, wird der Hostname regelmässig auf die aktuelle öffentliche IP aktualisiert und als Endpoint in die Client-Profile übernommen (Vorrang vor manuellem Endpoint und öffentlicher IP).
5. **OpenCode** überwacht den OpenCode-Hintergrunddienst des Zustands-Benutzers (`opencode serve --service`, launchd-Label `ai.opencode.service`): LaunchAgent vorhanden, Dienst in launchd aktiv, Server-Prozess und der dokumentierte Standardport 49374 (macOS; OpenCode-Doku). Die Konfigurationsdatei von OpenCode wird nicht gelesen. Die Seite ist rein beobachtend und ändert den OpenCode-Dienst nicht.
6. **DynDNS** aktualisiert den konfigurierten Hostnamen auf die öffentliche IP; **WireGuard** zeigt zusätzlich fremde WireGuard-Dienste und -Interfaces an; **System** bündelt Systemchecks, Dateien und Versionen.

Schalter wirken sofort. Bei SSH und VNC werden auch im ausgeschalteten Zustand Dienst und Port geprüft: Remote Login beziehungsweise Bildschirmfreigabe muss deaktiviert sein, Port 22 beziehungsweise 5900 muss geschlossen sein. Ein noch aktiver Dienst oder ein lauschender Port wird als Fehler gemeldet und repariert. Die übrigen Checks eines ausgeschalteten Features bleiben neutral; bei den anderen Features werden nur eingeschaltete Features geprüft und repariert.

## Checks

- **SSH** – `Include` in `sshd_config`, Drop-in vorhanden/aktuell, effektive Konfiguration (`sshd -T`: nur Keys, kein Root, `AllowUsers`), Dienst aktiv, Port 22 lauscht, pro Benutzer Konto + `authorized_keys` mit korrekten Rechten. Bei „aus“: Dienst deaktiviert und Port 22 geschlossen.
- **VNC** – Bildschirmfreigabe aktiv (launchd-Dienst ist socket-aktiviert, geprüft werden Override und Port 5900), Zugriff für die konfigurierten Benutzer (Gruppe `com.apple.access_screensharing`), Display vorhanden (Headless-Warnung). Bei „aus“: Bildschirmfreigabe deaktiviert und Port 5900 geschlossen.
- **WireGuard** – Werkzeuge vorhanden, Interface mit Adresse aktiv, Konfigurationsdatei aktuell (`0600`, root), UDP-Port gebunden, öffentliche IP ermittelbar, Erreichbarkeit über die öffentliche IP (externer UDP-Probe-Dienst, per Paketmitschnitt auf dem gebundenen UDP-Port nachgewiesen; die Portfreigabe im Router bleibt manuell), Endpoint für Client-Profile (DynDNS-Hostname, sonst manueller Endpoint, sonst öffentliche IP, sonst lokale IP), fremde WireGuard-Dienste und -Interfaces. Handshake-Alter und Transfer pro Client erscheinen auf der Seite **Clients**, nicht bei WireGuard.
- **DynDNS** – Konfiguration (Update-URL und Hostname gültig) und letztes Update (Erfolg/Fehler, aktuelle IP), Seite **DynDNS**.
- **OpenCode** – LaunchAgent vorhanden, Dienst über launchd aktiv (`ai.opencode.service`), Server-Prozess (`opencode serve --service`), Standardport 49374 lauscht; installierte und aktuelle CLI-Version werden verglichen.
- **macOS** – `sleep 0`, `autorestart 1`, `womp 1`, Firewall, FileVault (Warnung), automatische Updates (Seite **System**).
- **System** – auf der Seite **System** gebündelt; die Prüfungen auf fremde WireGuard-Dienste/-Interfaces erscheinen auf der Seite **WireGuard**.

Automatisch behoben werden: SSH-Drop-in, SSH-Dienst, Bildschirmfreigabe-Dienst und -Zugriff, WireGuard-Konfiguration und -Tunnel, `pmset`-Werte und die Firewall. Nicht automatisch: fehlende `authorized_keys`, FileVault, Update-Einstellungen, fremde Dienste, die Portfreigabe im Router (der Check meldet sie als Warnung mit Hinweis) und der OpenCode-Dienst (nur Überwachung, Hinweise auf `opencode service start/restart`). Wo macOS für das Ein-/Ausschalten der Dienste Full Disk Access verlangt, meldet der Check das mit Hinweis.

Für die Endpoint-Ermittlung kontaktiert der Dienst `api.ipify.org` (Rückfall: `ifconfig.me`, `icanhazip.com`), um die öffentliche IPv4 zu erfragen, und `check-host.net`, das eine UDP-Probe an die öffentliche IP sendet; der Dienst prüft per Paketmitschnitt (`tcpdump`, als root), ob die Probe am WireGuard-Port ankommt. Ermittlung und Probe laufen beim Start, bei Portwechsel und danach alle 5 Minuten im Hintergrund (der Status wird währenddessen weiter aktualisiert). Die Ergebnisse stehen im Status-Snapshot (`endpoint`), nicht in der Zustandsdatei.

Zugriff: SSH und VNC sind im LAN und über WireGuard erreichbar. Eine Beschränkung auf das Tunnelnetz (pf) ist bewusst nicht eingebaut.

## Dateien

| Pfad | Inhalt |
| --- | --- |
| `/Library/Application Support/Rothwire Server/state/state.json` | Autoritativer Zustand (`0600`, `root:wheel`): Features, Benutzer, WireGuard-Einstellungen, Clients inkl. Schlüssel. |
| `/var/run/rothwire-serverd/api.sock` | Lokale Daemon-API; App und CLI werden über Peer-UID-Autorisierung zugriffsbeschränkt. |
| `/Library/Application Support/Rothwire Server/status.json` | Status-Snapshot (`0644`, keine Geheimnisse) für App und CLI. |
| `/etc/wireguard/wg0.conf` | Verwaltete Server-Konfiguration (`0600`, root). |
| `/etc/ssh/sshd_config.d/300-rothwire-server.conf` | Verwalteter SSH-Drop-in. |
| `/Library/PrivilegedHelperTools/rothwire-server/tools/` | `wireguard-go`, `wg` (gebündelt, keine Homebrew-Abhängigkeit). |
| `/Library/LaunchDaemons/dev.r0the.rothwire.serverd.plist` | Dienstdefinition. |
| `/var/log/rothwire-serverd.log` | Dienstprotokoll. |

## Sicherheitsmodell

Der Daemon läuft als root und liest den root-eigenen Zustand aus dem Systemverzeichnis. App und CLI ändern ihn ausschließlich über die lokale Daemon-API; der Server prüft vor jeder Anfrage die Peer-UID des bei der Installation gewählten Owners. Der Daemon validiert den Zustand streng (Benutzernamen, Schlüssel, Adressen, Ports) und schreibt nur benannte, verwaltete Dateien. Die WireGuard-Schlüssel und das DynDNS-Passwort liegen in der `0600`-Zustandsdatei (Server-Key zusätzlich in `wg0.conf` mit `0600` root); eine Keychain wird nicht verwendet, damit sich alles im Terminal nachvollziehen lässt. Zugangsdaten und Update-URL werden dem `curl`-Aufruf per STDIN-Konfiguration übergeben, nicht als Kommandozeilenargument; der Status-Snapshot enthält keine Zugangsdaten.

## Bauen und testen

Voraussetzungen: Xcode (SwiftUI-Makros), macOS 14+ (Liquid Glass ab macOS 26, davor Material-Fallback), `pkgbuild`/`productbuild` aus den Xcode Command Line Tools.

```sh
swift build
swift test
swift build --product rothwire-server --product rothwire-serverd
sh Tests/CommandLineTests/cli-validation.sh
./scripts/make-bundle.sh                      # build/Rothwire Server.app (ad-hoc signiert)
./scripts/make-pkg.sh                      # build/RothwireServer-<version>.pkg
sudo installer -pkg build/RothwireServer-<version>.pkg -target /
```

Der API-Owner wird bei der Installation über `ROTHWIRE_OWNER` oder den Console-Benutzer bestimmt; das Paket enthält keinen festen Build-Benutzer.

`scripts/make-icon.sh` erzeugt `Resources/RothwireServer.icns` aus `app-icon.svg` (benötigt Homebrew `cairo`; der fertige `.icns` liegt im Repo). Das Paket ist wie die App nur ad-hoc signiert und für den lokalen Einsatz gedacht.

## CLI

```sh
rothwire-server status            # letzter Status des Dienstes (--json für Maschinen)
rothwire-server check             # Checks aus dem Status
rothwire-server check --direct    # Checks direkt über die Daemon-API (State-Zugriff benötigt laufenden Dienst)
rothwire-server peer list
rothwire-server peer add iPhone   # legt Peer an und gibt die .conf aus
rothwire-server peer conf iPhone
rothwire-server peer remove iPhone
rothwire-server init --users alice,bob --enable [--endpoint host] [--force]
rothwire-server version
```

## Grenzen

- DynDNS: Update-URL, Benutzername, Passwort und Hostname sind auf der Seite **DynDNS** konfigurierbar. Ohne Platzhalter wird die Update-URL nach DynDNS2-Protokoll mit `hostname`/`myip` und Basic-Auth aufgerufen; alternativ `{hostname}` und `{ip}` in der URL verwenden (z. B. für tokenbasierte Anbieter). Der Dienst aktualisiert beim Start, bei IP-Wechsel, danach alle 30 Minuten (5 Minuten nach Fehlern). Ist DynDNS aktiv, verwenden Client-Profile den Hostnamen als Endpoint. Die Portfreigabe (UDP 51820) im Router bleibt manuell – ohne sie verwenden Client-Profile die lokale IP.
- Kein externes Monitoring/Heartbeat: Überwachung läuft lokal auf dem Mac.
- Die OpenCode-Überwachung ist beobachtend: Sie startet oder repariert den Dienst nicht, sondern meldet Abweichungen mit Hinweis auf `opencode service start/restart`.
- Automatik für Remote Login/Bildschirmfreigabe nutzt `launchctl` mit `systemsetup`-Rückfall; falls macOS Full Disk Access verlangt oder ein Schalter nur in den Systemeinstellungen geht, bleibt der Check rot mit Hinweis.
- FileVault an bedeutet: Nach Neustart ist lokale Anmeldung nötig, der Dienst startet erst danach.
- Die WireGuard-Werkzeuge in `Resources/Tools` sind vorgebaute Upstream-Binaries (`wireguard-go` MIT, `wireguard-tools` GPL-2.0, siehe `VERSIONS` und Lizenzdateien).
