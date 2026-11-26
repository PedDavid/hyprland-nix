# Hyprland (Nix) session — notes

Nix-built Hyprland on Ubuntu (packages: `~/.config/nix-env/flake.nix`,
install/update steps in the hyprland-nix repo's README). This file covers
what the Nix side needs on top of that.

## Screen sharing

Browsers share the screen through `xdg-desktop-portal` (Ubuntu's) →
`xdg-desktop-portal-hyprland` (xdph, from the flake) → a share picker.

### One-time setup per machine

The repo's `install.sh` does all of this (idempotently); kept here for the
reasons behind each step.

```bash
# Ubuntu's xdg-desktop-portal (1.18) only reads portal definitions from
# /usr/share, not XDG_DATA_DIRS, so it can't see the Nix one. Symlink (not
# copy) so it follows `nix profile upgrade`. GNOME sessions are unaffected:
# the file's UseIn= limits it to Hyprland/wlroots.
sudo ln -s ~/.nix-profile/share/xdg-desktop-portal/portals/hyprland.portal \
  /usr/share/xdg-desktop-portal/portals/hyprland.portal

# The user systemd manager doesn't search ~/.nix-profile for units.
# (`systemctl --user link` refuses: the profile's unit file is itself a symlink.)
mkdir -p ~/.config/systemd/user
ln -sfn ~/.nix-profile/share/systemd/user/xdg-desktop-portal-hyprland.service \
  ~/.config/systemd/user/xdg-desktop-portal-hyprland.service
systemctl --user daemon-reload
systemctl --user restart xdg-desktop-portal
```

### Other pieces

- `~/.config/systemd/user/xdg-desktop-portal-hyprland.service.d/nixgl.conf`
  (in this repo) runs xdph under `nixGLIntel`. systemd starts it outside the session's
  nixGL wrapper, and without it xdph can't load Mesa's GBM
  (`MESA-LOADER: failed to open dri: /run/opengl-driver/lib/gbm/dri_gbm.so`).
- `~/.config/hypr/xdph.conf` (Omarchy's, in the dotfiles — *not* this repo;
  xdph always reads this path) sets
  `custom_picker_binary = hyprland-preview-share-picker`. That's why the
  picker and `slurp` are in the flake. If the picker binary is missing,
  xdph cancels every share immediately and Meet just says it "needs permission".
- `~/.config/hyprland-preview-share-picker/config.yaml` points the picker's
  Region button at `~/.local/bin/,share-region`: a fuzzel menu with
  Main region (fixed rectangle: GNOME gTile's Super+Alt+4 preset, edit it in
  the script) or Select region (drag with slurp).
- `quickshell/shell.qml` draws a red outline just outside a shared region,
  for as long as the share is live. How it tells when a share is live is
  explained in the file.

### Troubleshooting

- The user systemd manager (and `xdg-desktop-portal`) survives logout, so
  logging out doesn't reload portal config. Restart it instead:
  `systemctl --user restart xdg-desktop-portal xdg-desktop-portal-hyprland`.
  Restart the browser too if it was running before the portal came up.
- Check that ScreenCast is offered:
  `busctl --user introspect org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop | grep ScreenCast`.
- xdph buffers its log output, so `journalctl` can show nothing even while
  it's refusing requests. For real-time logs, stop the unit and run
  `nixGLIntel ~/.nix-profile/libexec/xdg-desktop-portal-hyprland -v` in a
  terminal.
- The picker logs to `/tmp/hyprland-preview-share-picker.log`.
- `DMA-BUF fixation failed … falling back to SHM` in xdph's log is expected
  here and harmless.

## Screen lock

`SUPER+ESCAPE` (in `hyprland.lua`) locks with **Ubuntu's** `swaylock`,
styled by `~/.config/hypr-nix/swaylock.conf`. Deliberately *not* Nix's
`hyprlock`, and nothing to deploy: swaylock and its `/etc/pam.d/swaylock`
already ship with Ubuntu.

### Why host swaylock, not Nix hyprlock

Found the hard way, by getting locked out. A locker authenticates via PAM,
and a **Nix-built** locker links Nix's own libpam and resolves PAM
*modules* from the Nix store (`/nix/store/…-linux-pam-*/lib/security/`),
not Ubuntu's `/lib/x86_64-linux-gnu/security/`. So Nix's hyprlock:

- couldn't parse Ubuntu's `@include`-based `common-auth`/`-account`/
  `-session` (logged `illegal module type: @include`), and
- had no `pam_sss.so` / `pam_cap.so` / `pam_systemd.so` in the Nix store
  for the modules Ubuntu's stack expects → PAM "faulty module", auth
  always failed.

The lock screen rendered fine (nixGL was never the problem), but every
password submit gave `pam_unix(hyprlock:auth): authentication failure` →
**no way to unlock**. An `/etc/pam.d/hyprlock` service file does *not* fix
it: the mismatch is which libpam/module dir the binary is bound to, not
the service file.

`swaylock` avoids all of it by being **host-built**: it links the host
libpam (`ldd` shows `/lib/x86_64-linux-gnu/libpam.so.0`) and its shipped
`/etc/pam.d/swaylock` is just `auth include login` — the same stack a TTY
login uses, known to work. Same call as foot/nautilus in `hyprland.lua`: a
binary that talks to host system services should be host-built, launched
through the `run` env-strip so it doesn't inherit nixGL's
`LD_LIBRARY_PATH`.

## VPN passwords

`nm-applet --indicator` runs from the autostart block in `hyprland.lua` as
NetworkManager's **secret agent** — the job `gnome-shell` does on GNOME.
Its tray icon never renders (Quickshell has no SNI tray); the agent role is
the only reason it's here. Host-built (`/usr/bin/nm-applet`, Ubuntu's) for
the same reason as swaylock — it talks to the host's NetworkManager.

The Quickshell bar's VPN toggle (see `quickshell/shell.qml`) runs plain
`nmcli connection up`, which is non-interactive: it can't answer a password
prompt itself. Without a secret agent registered, bringing up a VPN whose
secret is agent-owned fails with:

> password for 'vpn.secrets.password' not given in 'passwd-file' and nmcli
> cannot ask without ask option

### Why this session needs it and GNOME doesn't

When a VPN secret has `password-flags=1` (agent-owned) or `=2` (ask every
time), the password isn't in the connection file — NM requests it over
D-Bus from whatever secret agent is registered on the session bus. GNOME
registers `gnome-shell`; a bare Hyprland session registers nothing, so the
request has no responder. `gnome-keyring-daemon` running (it is, for the
Secret Service) is *not* enough — that's storage, not an NM agent. The
missing piece was specifically an agent, which `nm-applet` provides.

### One-time secret capture per connection

With `nm-applet` running, mark the secret agent-owned and bring the
connection up once so the agent captures the password into gnome-keyring
(`<vpn>` is the connection's name or uuid, see `nmcli connection show`):

```bash
nmcli connection modify <vpn> +vpn.data 'password-flags=1'
nmcli --ask connection up <vpn>   # enter the password once; it's stored
```

After that the keyring answers silently and the bar toggle works with no
prompt. Verify: `nmcli -g GENERAL.STATE connection show <vpn>` → `activated`.

The alternative, `password-flags=0`, stores the password in
`/etc/NetworkManager/system-connections/` (root-readable) and needs no agent
at all — rejected here to keep the secret in the keyring instead of on disk.

TODO: the error kept "coming back" (2026-09-30) — but `nm-applet` was never
actually crashing. The autostart line was added while this Hyprland session
was already running, and `hyprland.start` only fires at Hyprland launch (not
on `hyprctl reload`), so the line had simply never executed. Confirmed: the
session PID predated the edit by hours. First step is just to log out/in so
`hyprland.start` runs the line — it should then stay up. If it's ever flaky
after that, move it to a systemd user service (starts at session init +
`Restart=on-failure`), which removes the dependency on `hyprland.start`
timing altogether. (To start it mid-session without relogging, use `setsid
nm-applet --indicator &` — a plain `nohup … &` from a subshell gets reaped
when that shell exits.) Note the connection is half-and-half — root-owned
certs (`/root/.cert/…`, system-scoped) but a user-keyring password
(`password-flags=1`); if the agent stays troublesome, `password-flags=0`
matches the cert scoping and drops the agent dependency entirely.

## Kiro usage

The robot glyph left of the VPN shield opens a card with the Kiro plan, a
meter per usage limit and the reset date. It's modelled on Omarchy's
`omarchy.agents` widget, cut down to what `/usage` reports (no token history).
The glyph turns red at 90% of a limit.

kiro-cli has no usage subcommand or API, so the shell runs the slash command
headless every 15 minutes, and when the card opens on data over a minute old:

```bash
kiro-cli chat --v2 --output-format stream-json /usage
```

That takes ~2s and no model turn, but every run creates an empty chat session.
The widget deletes it right after, by the session id in the stream. Runs start
in `$XDG_RUNTIME_DIR`, so a session leaked by a shell reload mid-run lands in
that directory's `/chat` list, not a project's. Headless runs don't fire the
stop hook's desktop notification (checked with `dbus-monitor`); if a kiro-cli
update changes that, expect a Kiro toast every 15 minutes.

- Parsed state, as the card renders it:
  `qs -p ~/.config/hypr-nix/quickshell/shell.qml ipc call kiro status`
  (also `toggle`, `refresh`).
- The parser is scraping human-readable text. It checks itself against a
  sample of real `/usage` output on every load and logs
  `kiro: /usage parser self-check failed` if it breaks
  (`qs log -p ~/.config/hypr-nix/quickshell/shell.qml`). Lines it doesn't
  recognise still show verbatim in the card.
- Leaked sessions, if any:
  `cd "$XDG_RUNTIME_DIR" && kiro-cli chat --list-sessions`, then
  `kiro-cli chat --delete-session <id>`.
