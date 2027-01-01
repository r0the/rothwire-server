# Rothwire Server

Local macOS app for a Mac as a server: sets up **SSH**, **screen sharing (VNC)** and a **WireGuard server tunnel**, monitors them continuously, checks the most important macOS settings against them and additionally monitors the **OpenCode server** on the Mac. Each feature can be enabled and disabled individually.

The name is deliberately “Server”: the app is the server part of a small product family – a client for Mac, iPhone or iPad may be added later. The WireGuard client profiles are already standard `.conf` files and can therefore be used with any WireGuard client.

## Components

| Component | Role |
| --- | --- |
| `RothwireCore` | State, checks, reconciliation, WireGuard configuration and supervisor, OpenCode monitoring, status model. No UI. |
| `rothwire-serverd` | Launch daemon (root). The only privileged process: reads the state, applies it, starts/supervises `wireguard-go` and writes the status. |
| `rothwire-server` | CLI with the same functions for the terminal and diagnostics. |
| `Rothwire Server.app` | SwiftUI menu bar app (unprivileged): sidebar with SSH, VNC, WireGuard, Clients, OpenCode and Settings; Liquid Glass interface (macOS 26+, with a Material fallback before that). |
| `RothwireServer-<version>.pkg` | Installer: app to `/Applications`, service, launch daemon, bundled WireGuard tools. |

## Usage

The app supports German and English. Use the **Language** picker in Settings or the menu bar; the default follows the system language.

1. Install the package (an administrator account is required). The installer creates the state with all features and starts the service. An older installation named “Remote Access” is taken over and removed.
2. Open `Rothwire Server`. The sidebar leads to **SSH**, **VNC** and **WireGuard**. Each page shows the feature switch and all related checks with target value, actual value and hint. **Check & repair now** in the sidebar immediately triggers the service.
3. Under **Clients**, create devices: a key pair and the next available address are generated, the status per client (handshake, transfer) appears directly in the list, and details and actions are in a dialog. The configuration (standard `.conf`, importable into the official WireGuard app) contains the client's private key and appears in the client dialog as a QR code; the plaintext is not shown. Via **Save configuration…** it can be written to a file. The endpoint of the profiles is determined automatically: the public IP if it is reachable from outside, otherwise the local IP of the Mac (see **Checks**). If no IP can be determined, the profile falls back to the server's WireGuard IP (`10.77.0.1`).
4. Under **Settings**, manage users (SSH and VNC access), an optional manual endpoint, the UDP port and an optional client DNS. **Pure server mode** (enabled by default) controls whether the additional checks for sleep (must be off) and FileVault (must be off) apply. **DynDNS** has its own page directly under WireGuard (switch, hostname, update URL, username, password, checks). **System** shows the system and macOS checks as well as files and versions. If no endpoint is configured, the service determines the public IP and checks whether the UDP port is reachable from outside via the router. If DynDNS is active, the hostname is regularly updated to the current public IP and used as the endpoint in the client profiles (taking precedence over the manual endpoint and public IP).
5. **OpenCode** monitors the OpenCode background service of the state user (`opencode serve --service`, launchd label `ai.opencode.service`): LaunchAgent present, service active in launchd, server process and the documented default port 49374 (macOS; OpenCode documentation). The OpenCode configuration file is not read. The page is purely observational and does not change the OpenCode service.
6. **DynDNS** updates the configured hostname to the public IP; **WireGuard** additionally shows unrelated WireGuard services and interfaces; **System** bundles system checks, files and versions.

Switches take effect immediately. With SSH and VNC, the service and port are also checked while disabled: Remote Login or Screen Sharing must be disabled, and port 22 or 5900 must be closed. An active service or listening port is reported as an error and repaired. The remaining checks of a disabled feature stay neutral; for the other features, only enabled features are checked and repaired.

## Checks

- **SSH** – `Include` in `sshd_config`, drop-in present/up to date, effective configuration (`sshd -T`: keys only, no root, `AllowUsers`), service active, port 22 listening, and per user account + `authorized_keys` with correct permissions. Per-user entries are also classified for post-quantum hybrid signature algorithms (`ssh-mldsa44-ed25519`, `ssh-mldsa87-p384`, including certificate variants); classical or unknown algorithms produce a migration warning. PQ support requires an OpenSSH version with those algorithms. When “off”: service disabled and port 22 closed.
- **VNC** – Screen Sharing active (the launchd service is socket-activated; the override and port 5900 are checked), access for the configured users (group `com.apple.access_screensharing`), display present (headless warning). When “off”: Screen Sharing disabled and port 5900 closed.
- **WireGuard** – tools present, interface with address active, configuration file current (`0600`, root), UDP port bound, public IP determinable, reachability via the public IP (external UDP probe service, verified by a packet capture on the bound UDP port; router port forwarding remains manual), endpoint for client profiles (DynDNS hostname, otherwise manual endpoint, otherwise public IP, otherwise local IP), and unrelated WireGuard services and interfaces. Handshake age and transfer per client appear on the **Clients** page, not under WireGuard.
- **DynDNS** – configuration (update URL and hostname valid) and last update (success/error, current IP), **DynDNS** page.
- **OpenCode** – LaunchAgent present, service active via launchd (`ai.opencode.service`), server process (`opencode serve --service`), default port 49374 listening; installed and current CLI versions are compared.
- **macOS** – `sleep 0`, `autorestart 1`, `womp 1`, firewall, FileVault (warning), automatic updates (**System** page). The `sleep 0` and FileVault checks are only active with **Pure server mode**.
- **System** – bundled on the **System** page; the checks for unrelated WireGuard services/interfaces appear on the **WireGuard** page.

Automatically fixed: SSH drop-in, SSH service, Screen Sharing service and access, WireGuard configuration and tunnel, `pmset` values and the firewall. Not automatic: missing `authorized_keys`, FileVault, update settings, unrelated services, router port forwarding (the check reports it as a warning with a hint) and the OpenCode service (monitoring only, with hints to `opencode service start/restart`). Where macOS requires Full Disk Access to enable or disable services, the check reports this with a hint.

For endpoint determination, the service contacts `api.ipify.org` (fallback: `ifconfig.me`, `icanhazip.com`) to query the public IPv4 address, and `check-host.net`, which sends a UDP probe to the public IP; the service checks via a packet capture (`tcpdump`, as root) whether the probe arrives at the WireGuard port. Determination and probing run at startup, on a port change and then every 5 minutes in the background (the status continues to be updated during this). The results are in the status snapshot (`endpoint`), not in the state file.

Access: SSH and VNC are reachable on the LAN and via WireGuard. A restriction to the tunnel network (pf) is deliberately not implemented.

## Files

| Path | Contents |
| --- | --- |
| `/Library/Application Support/Rothwire Server/state/state.json` | Authoritative state (`0600`, `root:wheel`): features, users, WireGuard settings, clients including keys. |
| `/var/run/rothwire-serverd/api.sock` | Local daemon API; app and CLI access requires membership in the macOS `admin` group (root remains allowed). |
| `/Library/Application Support/Rothwire Server/status.json` | Status snapshot (`0644`, no secrets) for app and CLI. |
| `/etc/wireguard/wg0.conf` | Managed server configuration (`0600`, root). |
| `/etc/ssh/sshd_config.d/300-rothwire-server.conf` | Managed SSH drop-in. |
| `/Library/PrivilegedHelperTools/rothwire-server/tools/` | `wireguard-go`, `wg` (bundled, no Homebrew dependency). |
| `/Library/LaunchDaemons/dev.r0the.rothwire.serverd.plist` | Service definition. |
| `/var/log/rothwire-serverd.log` | Service log. |

## Security model

The daemon runs as root and reads the root-owned state from the system directory. App and CLI modify it exclusively through the local daemon API; before each request, the server checks the peer UID and requires membership in the macOS `admin` group. The installation owner remains responsible for the state and per-user OpenCode service. The daemon strictly validates the state (usernames, keys, addresses, ports) and writes only named, managed files. The WireGuard keys and the DynDNS password are in the `0600` state file (the server key additionally in `wg0.conf` with `0600` root); no Keychain is used so that everything can be traced in the terminal. Credentials and the update URL are passed to the `curl` invocation via STDIN configuration, not as a command-line argument; the status snapshot contains no credentials.

## Building and testing

Requirements: Xcode (SwiftUI macros), macOS 14+ (Liquid Glass from macOS 26, with a Material fallback before that), `pkgbuild`/`productbuild` from the Xcode Command Line Tools.

```sh
swift build
swift test
swift build --product rothwire-server --product rothwire-serverd
sh Tests/CommandLineTests/cli-validation.sh
./scripts/make-bundle.sh                      # build/Rothwire Server.app (ad-hoc signed)
./scripts/make-pkg.sh                      # build/RothwireServer-<version>.pkg
sudo installer -pkg build/RothwireServer-<version>.pkg -target /
```

The state/OpenCode owner is determined during installation via `ROTHWIRE_OWNER` or the console user; the package contains no fixed build user. Daemon API access is separately restricted to the macOS `admin` group.

`scripts/make-icon.sh` generates `Resources/RothwireServer.icns` from `app-icon.svg` (requires Homebrew `cairo`; the finished `.icns` is in the repo). The package is, like the app, only ad-hoc signed and intended for local use. Installer welcome and conclusion pages are available in English and German; `make-pkg.sh` generates the English fallback, `en.lproj`, and `de.lproj` resources.

## CLI

CLI help, errors, status/check output, events, JSON snapshots, and daemon logs are English. Configuration payloads are data and are not translated.

```sh
rothwire-server status            # last status of the service (--json for machine-readable output)
rothwire-server check             # checks from the status
rothwire-server check --direct    # checks directly via the daemon API (requires running service for state access)
rothwire-server peer list
rothwire-server peer add iPhone   # creates a peer and outputs the .conf
rothwire-server peer conf iPhone
rothwire-server peer remove iPhone
rothwire-server init --users alice,bob --enable [--endpoint host] [--force]
rothwire-server version
```

## Limitations

- DynDNS: update URL, username, password and hostname are configurable on the **DynDNS** page. Without placeholders, the update URL is called according to the DynDNS2 protocol with `hostname`/`myip` and Basic Auth; alternatively, use `{hostname}` and `{ip}` in the URL (e.g. for token-based providers). The service updates at startup, on an IP change, then every 30 minutes (5 minutes after errors). If DynDNS is active, client profiles use the hostname as the endpoint. Router port forwarding (UDP 51820) remains manual – without it, client profiles use the local IP.
- No external monitoring/heartbeat: monitoring runs locally on the Mac.
- OpenCode monitoring is observational: it does not start or repair the service, but reports deviations with a hint to `opencode service start/restart`.
- Automation for Remote Login/Screen Sharing uses `launchctl` with a `systemsetup` fallback; if macOS requires Full Disk Access or a switch only works in System Settings, the check remains red with a hint.
- FileVault on means: after a restart, local login is required; the service starts only after that.
- The WireGuard tools in `Resources/Tools` are prebuilt upstream binaries (`wireguard-go` MIT, `wireguard-tools` GPL-2.0, see `VERSIONS` and the license files).
