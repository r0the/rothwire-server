# Remote Access

Lokale macOS-App für einen Mac als Server: richtet **SSH**, **Bildschirmfreigabe (VNC)** und einen **WireGuard-Servertunnel** ein, überwacht sie laufend und prüft die wichtigsten macOS-Einstellungen dagegen. Jedes Feature ist einzeln ein- und ausschaltbar.

## Bausteine

| Baustein | Rolle |
| --- | --- |
| `RemoteAccessCore` | Zustand, Checks, Reconciliation, WireGuard-Konfiguration und -Supervisor, Statusmodell. Ohne UI. |
| `remote-accessd` | LaunchDaemon (root). Einziger privilegierter Prozess: liest den Zustand, setzt ihn um, startet/supervisiert `wireguard-go`, schreibt den Status. |
| `remote-access` | CLI mit denselben Funktionen für Terminal und Diagnose. |
| `RemoteAccess.app` | SwiftUI-Menüleisten-App (ungesprivilegiert): Übersicht, Schalter, Checks, Peers mit QR-Code/`.conf`, Einstellungen. |
| `RemoteAccess-<version>.pkg` | Installer: App nach `/Applications`, Dienst, LaunchDaemon, gebündelte WireGuard-Werkzeuge. |

Die App ist unabhängig von `freeside` und fasst dessen Dateien nicht an. Vorhandene Altlasten (z. B. ein laufender freeside-WireGuard-Helper oder `local.sshd.wireguard`) werden nur als Warnung gemeldet.

## Bedienung

1. Paket installieren (Administratorkonto nötig). Der Installer legt den Zustand mit allen drei Features an und startet den Dienst.
2. `Remote Access` öffnen. Die **Übersicht** zeigt pro Feature einen Schalter und darunter alle Checks mit Sollwert, Istwert und Hinweis. „Jetzt prüfen & reparieren“ stößt den Dienst sofort an.
3. Unter **Peers** Geräte anlegen: Schlüsselpaar und nächste freie Adresse werden erzeugt, das Profil erscheint als QR-Code und Standard-`.conf` (importierbar in der offiziellen WireGuard-App) und kann kopiert oder gesichert werden.
4. Unter **Einstellungen** Benutzer (SSH- und VNC-Zugriff), Endpoint, UDP-Port und optionalen Client-DNS pflegen. Der Endpoint ist aktuell manuell; eine DynDNS-Anbindung ist noch nicht eingebaut.

Schalter wirken sofort. Ein Feature „aus“ erscheint neutral, nicht als Fehler; nur eingeschaltete Features werden geprüft und repariert.

## Checks

- **SSH** – `Include` in `sshd_config`, Drop-in vorhanden/aktuell, effektive Konfiguration (`sshd -T`: nur Keys, kein Root, `AllowUsers`), Dienst aktiv, Port 22 lauscht, pro Benutzer Konto + `authorized_keys` mit korrekten Rechten.
- **VNC** – Bildschirmfreigabe aktiv (launchd-Dienst ist socket-aktiviert, geprüft werden Override und Port 5900), Port 5900 lauscht, Zugriff für die konfigurierten Benutzer (Gruppe `com.apple.access_screensharing`), Display vorhanden (Headless-Warnung).
- **WireGuard** – Werkzeuge vorhanden, Interface mit Adresse aktiv, Konfigurationsdatei aktuell (`0600`, root), UDP-Port gebunden, Endpoint gesetzt, pro Peer Handshake-Alter und Transfer, Konflikt-Check gegen fremde WireGuard-Interfaces/Prozesse und Altlast-Dienste.
- **macOS** – `sleep 0`, `autorestart 1`, `womp 1`, Firewall, FileVault (Warnung), automatische Updates.
- **System** – fremde WireGuard-Manager (freeside-Helper, `local.sshd.wireguard`, fremde `wireguard-go`-Prozesse) als Warnung.

Automatisch behoben werden: SSH-Drop-in, SSH-Dienst, Bildschirmfreigabe-Dienst und -Zugriff, WireGuard-Konfiguration und -Tunnel, `pmset`-Werte und die Firewall. Nicht automatisch: fehlende `authorized_keys`, FileVault, Update-Einstellungen und fremde Dienste. Wo macOS für das Ein-/Ausschalten der Dienste Full Disk Access verlangt, meldet der Check das mit Hinweis.

Zugriff: SSH und VNC sind im LAN und über WireGuard erreichbar. Eine Beschränkung auf das Tunnelnetz (pf) ist bewusst nicht eingebaut.

## Dateien

| Pfad | Inhalt |
| --- | --- |
| `~/Library/Application Support/RemoteAccess/state.json` | Gewünschter Zustand (`0600`, dem Benutzer gehörend): Features, Benutzer, WireGuard-Einstellungen, Peers inkl. Schlüssel. |
| `/Library/Application Support/RemoteAccess/status.json` | Status-Snapshot (`0644`, keine Geheimnisse) für App und CLI. |
| `/etc/wireguard/wg0.conf` | Verwaltete Server-Konfiguration (`0600`, root). |
| `/etc/ssh/sshd_config.d/300-remote-access.conf` | Verwalteter SSH-Drop-in. |
| `/Library/PrivilegedHelperTools/remote-access/tools/` | `wireguard-go`, `wg` (gebündelt, keine Homebrew-Abhängigkeit). |
| `/Library/LaunchDaemons/dev.wintermute.remote-accessd.plist` | Dienstdefinition. |
| `/var/log/remote-accessd.log` | Dienstprotokoll. |

## Sicherheitsmodell

Der Daemon läuft als root und liest eine dem Benutzer gehörende Zustandsdatei. Das ist die Vertrauensgrenze: Wer als dieser Benutzer Prozesse starten kann, kann den Remote-Zugang umkonfigurieren – nicht aber beliebige Befehle ausführen. Der Daemon validiert den Zustand streng (Benutzernamen, Schlüssel, Adressen, Ports) und schreibt nur benannte, verwaltete Dateien. Die WireGuard-Schlüssel liegen in der `0600`-Zustandsdatei (Server-Key zusätzlich in `wg0.conf` mit `0600` root); eine Keychain wird nicht verwendet, damit sich alles im Terminal nachvollziehen lässt.

## Bauen und testen

Voraussetzungen: Xcode (SwiftUI-Makros), macOS 14+, `pkgbuild`/`productbuild` aus den Xcode Command Line Tools.

```sh
swift build
swift test
./scripts/make-bundle.sh                      # build/RemoteAccess.app (ad-hoc signiert)
RA_USERS=alice,bob ./scripts/make-pkg.sh      # build/RemoteAccess-<version>.pkg
sudo installer -pkg build/RemoteAccess-<version>.pkg -target /
```

`scripts/make-icon.sh` erzeugt `Resources/RemoteAccess.icns` aus `app-icon.svg` (benötigt Homebrew `cairo`; der fertige `.icns` liegt im Repo). Das Paket ist wie die App nur ad-hoc signiert und für den lokalen Einsatz gedacht.

## CLI

```sh
remote-access status            # letzter Status des Dienstes (--json für Maschinen)
remote-access check             # Checks aus dem Status
remote-access check --direct    # Checks direkt auf diesem Mac (ohne Dienst, teils ohne Root unvollständig)
remote-access peer list
remote-access peer add iPhone   # legt Peer an und gibt die .conf aus
remote-access peer conf iPhone
remote-access peer remove iPhone
remote-access init --users alice,bob --enable [--endpoint host] [--force]
remote-access version
```

## Grenzen

- Kein DynDNS: Endpoint manuell in den Einstellungen setzen; Portfreigabe (UDP 51820) im Router bleibt manuell.
- Kein externes Monitoring/Heartbeat: Überwachung läuft lokal auf dem Mac.
- Automatik für Remote Login/Bildschirmfreigabe nutzt `launchctl` mit `systemsetup`-Rückfall; falls macOS Full Disk Access verlangt oder ein Schalter nur in den Systemeinstellungen geht, bleibt der Check rot mit Hinweis.
- FileVault an bedeutet: Nach Neustart ist lokale Anmeldung nötig, der Dienst startet erst danach.
- Die WireGuard-Werkzeuge in `Resources/Tools` stammen aus freeside (`wireguard-go` MIT, `wireguard-tools` GPL-2.0, siehe `VERSIONS` und Lizenzdateien).
