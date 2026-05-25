# reality-scripts

Two small scripts to set up and manage a VLESS + Reality server (Xray-core) on any fresh Ubuntu/Debian VPS.

- **`reality-init.sh`** — bootstraps Xray, generates server keys, writes systemd-managed config, creates the first user.
- **`reality-users.sh`** — adds, lists, revokes, and re-prints user URIs after init.

No hardcoded IPs or domains. Everything is autodetected at init time or read from `/etc/xray-reality/.env`. Drop the two files on any box and it just works.

## Why Reality

WireGuard and similar UDP-based VPNs are increasingly fingerprintable by modern DPI systems (TSPU in RU, GFW in CN, Iranian carrier-grade boxes). VLESS+Reality mitigates this by:

- Running on TCP/443 (indistinguishable from normal HTTPS at L4).
- Mimicking a real Chrome TLS handshake (uTLS fingerprint).
- Proxying unauthenticated probes to a real third-party site (`www.microsoft.com` by default), so active probing returns a genuine page from a real popular website.
- Authenticating users by an X25519 key embedded in the TLS ClientHello — so the server doesn't need its own TLS certificate.

The result: on the wire, your VPN traffic looks like a Chrome browser visiting Microsoft. Active probes get served real Microsoft content. ASN reputation hits stop mattering because the visible SNI is a major site.

## Requirements

- Ubuntu 22.04+ or Debian 11+ (anything systemd-based with `apt` should work).
- Root access.
- A public IPv4 address.
- Port 443/tcp open in both your OS firewall AND your cloud provider's firewall panel.
- A reasonably modern Xray-compatible client on each device.

## Install

On a fresh server:

```bash
git clone https://github.com/<you>/reality-scripts.git
cd reality-scripts
chmod +x reality-init.sh reality-users.sh

sudo ./reality-init.sh --user mika
sudo install -m 755 reality-users.sh /usr/local/bin/reality-users
```

The init script will:

1. Install Xray-core via the official upstream installer (sets up systemd unit running as `nobody`).
2. Generate an X25519 keypair, UUID, and short ID — saved to `/etc/xray-reality/.env`.
3. Write `/usr/local/etc/xray/config.json` listening on `0.0.0.0:443` with `www.microsoft.com` as the SNI destination.
4. Open UFW 443/tcp if UFW is active.
5. Start `xray.service` and validate it.
6. Print a ready-to-import `vless://...` URI and QR code for the first user.

### Init flags

| Flag | Default | Notes |
|---|---|---|
| `--user <name>` | `main` | First user label (used by `reality-users` to identify the user) |
| `--ip <addr>` | autodetect | Override public IP if autodetect picks wrong (NAT, multiple IPs) |
| `--port <n>` | `443` | Listen port; keep 443 unless something else needs it |
| `--sni <host>` | `www.microsoft.com` | "Borrowed" SNI; must support TLS 1.3 + X25519 |
| `--force` | off | Wipe existing state and reinstall (regenerates keys) |
| `--uninstall` | off | Remove Xray, state dir, and `reality-users` command |

## User management

After init, manage users with `reality-users`:

```bash
sudo reality-users add <name>      # generate UUID, add user, print URI + QR
sudo reality-users list            # show all users on this server
sudo reality-users uri <name>      # re-print URI/QR for an existing user
sudo reality-users revoke <name>   # remove user; connection drops within ~1s
```

`<name>` is just a label — anything goes (`alice`, `mika-iphone`, `work-laptop-2026`). Internally it's stored as the `email` field in the Xray config. One human → one UUID, but the same UUID can be used on multiple devices belonging to that person.

Example session:

```
$ sudo reality-users list
Server: 31.220.15.218:443  (SNI: www.microsoft.com)

  NAME                            UUID
  ----                            ----
  main                            a1b2...
  wife                            c3d4...
  iphone                          e5f6...

$ sudo reality-users revoke wife
Revoked user: wife
```

The script:

- Validates the config with `xray -test` before restarting the service.
- Backs up `config.json` to `config.json.bak.<timestamp>` on every change.
- Preserves file permissions on edit (Xray runs as `nobody` — a permissions slip locks the service out).
- Refuses to revoke the last user (would leave the service running with no valid clients).
- Refuses to add a duplicate name.

## Clients

Use any modern Xray-compatible client. Recommended:

| Platform | Client | Source |
|---|---|---|
| iOS | Streisand | App Store (free) |
| iOS | V2Box | App Store (free) |
| macOS | V2Box | App Store (free) |
| macOS | Hiddify | App Store (free) |
| Android | v2rayNG | GitHub / F-Droid |
| Windows | v2rayN | GitHub |
| Linux | Hiddify-Next | GitHub |
| CLI | xray-core | `brew install xray` / official binaries |

To import a profile, copy the `vless://...` URI to clipboard and use the client's "Import from clipboard" option. For mobile, scan the QR printed by `reality-users add` or `reality-users uri`.

On macOS / iOS clients, after import:

1. Set routing mode to **Global** (route everything through the tunnel).
2. Set transport mode to **Tun** / **VPN** (not local SOCKS — that only proxies apps configured to use it).
3. Approve the system VPN profile prompt the first time.

Verify on a connected client:

```bash
curl -s ifconfig.me
# should return your server's public IP
```

## State and paths

The same paths on every server:

```
/etc/xray-reality/.env                  # keys, IP, port, SNI (root:root 600)
/usr/local/etc/xray/config.json         # live Xray config
/usr/local/etc/xray/config.json.bak.*   # automatic backups from user mgmt
/usr/local/bin/reality-users            # installed user-mgmt command
/etc/systemd/system/xray.service        # systemd unit (managed by Xray installer)
```

## Operational commands

```bash
# Service status and control
sudo systemctl status xray
sudo systemctl restart xray
sudo journalctl -u xray -f             # live logs; useful when debugging client issues

# Confirm listening
sudo ss -tlnp | grep :443

# Validate config after manual edits
sudo xray -test -config /usr/local/etc/xray/config.json

# Inspect state
sudo cat /etc/xray-reality/.env
sudo cat /usr/local/etc/xray/config.json | jq .
```

## Troubleshooting

**"Connection refused" from client**
Either Xray isn't running (`systemctl status xray`), or the cloud provider's firewall is blocking 443. UFW being open on the OS isn't enough — most VPS providers have a separate firewall layer (Hetzner Cloud Firewall, AWS Security Group, etc.).

**Xray fails to start after `reality-users` edit**
Almost always a file-permission issue: Xray runs as `nobody` and needs `/usr/local/etc/xray/config.json` to be world-readable (mode 644). Fix:

```bash
sudo chmod 644 /usr/local/etc/xray/config.json
sudo systemctl restart xray
```

The current `reality-users.sh` preserves perms on every edit, so this shouldn't recur. If it does, you might have an older version of the script installed — verify with `grep -q "chmod --reference" /usr/local/bin/reality-users`.

**Client says "connected" but `curl ifconfig.me` shows real IP**
The client is in SOCKS-proxy mode, not system VPN mode. In V2Box / Hiddify / etc., look for the mode selector and switch to Tun / VPN. macOS will prompt for VPN profile installation the first time — approve it in System Settings → Privacy & Security.

**Handshake never completes**
On the server, `sudo journalctl -u xray -f` while the client reconnects. If you see no log activity at all → connection isn't reaching the server (firewall). If you see "rejected" or "failed" lines → credential mismatch; delete and re-import the URI on the client.

**Wrong public IP in URI**
If the server has multiple IPs or sits behind NAT, autodetect may pick the wrong one. Reinit with `--ip <correct-ip>` or just edit `PUBLIC_IP` in `/etc/xray-reality/.env` and re-run `sudo reality-users uri <name>` to print the corrected URI.

## Multi-server setup

The same two scripts work on as many servers as you want. Each server gets its own keys, its own user list, and its own URIs. Use case: one server per region, hand out different URIs per region, or maintain a backup server.

Servers are fully independent — there's no syncing or central registry. If you want a unified list across servers, just keep a notes file with each server's `reality-users list` output.

## Security notes

- Keys live in `/etc/xray-reality/.env` (root-only, mode 600). Don't commit them anywhere.
- The Reality public key and short ID are not secrets in themselves — they're embedded in client URIs. What matters is keeping the UUIDs of each user private (anyone with a valid UUID can connect).
- Revoke users you no longer need; old UUIDs in the config are still valid.
- `reality-init.sh` runs the official Xray installer from GitHub via `curl | bash`. If you're paranoid about that, install Xray-core manually and skip the `if ! command -v xray` block.
- Reality's anti-DPI properties depend on the SNI target (`--sni`) being a real, popular, third-party HTTPS site that supports TLS 1.3 + X25519. The default `www.microsoft.com` is a safe pick.

## Repo layout

```
.
├── reality-init.sh      # one-shot bootstrap
├── reality-users.sh     # user management (install to /usr/local/bin/reality-users)
└── README.md
```

## License

MIT — do whatever you want with it.

## Credits

- [Xray-core](https://github.com/XTLS/Xray-core) — the engine.
- [XTLS/Xray-install](https://github.com/XTLS/Xray-install) — the upstream installer this script wraps.
- Reality protocol design by the XTLS team.