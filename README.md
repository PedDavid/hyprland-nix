# hyprland-nix

A "Hyprland (Nix)" GDM session for Ubuntu: Nix-built Hyprland, a
Quickshell bar/launcher/polkit agent, the patched Hymission plugin (sidebar
and presenter regions) and voxtype dictation, sitting next to the stock
Ubuntu sessions. Not NixOS and not home-manager: Nix provides the packages,
and plain files provide the config.

## Layout

```
home/      mirrors $HOME, installed as is
  .config/hypr-nix/     Hyprland config (hyprland.lua), Quickshell UIs, terminal/launcher configs
  .config/nix-env/      the flake: package set, Hymission build + patches
  .config/voxtype/      voxtype config + hooks
  .config/systemd/user/ xdph drop-in (runs it under nixGL)
  .local/bin/           session launcher and helper scripts
system/    root-owned files (templates), installed with sudo
install.sh
```

`home/` mirrors `$HOME` path for path, so moving all of this into a
`$HOME`-rooted dotfiles repo later is just a copy (see below).

## Install

```bash
git clone https://github.com/PedDavid/hyprland-nix.git ~/src/hyprland-nix
~/src/hyprland-nix/install.sh --dry-run   # see what it would do
~/src/hyprland-nix/install.sh
```

Then log out and choose **Hyprland (Nix)** in GDM.

`install.sh` is idempotent. It:

1. **Symlinks `home/` into `$HOME`.** `hypr-nix`, `nix-env` and `voxtype`
   are linked as whole directories, so new files created there land in the
   repo. Everything else is linked file by file, because those directories
   are shared with other software. Anything it replaces is moved to
   `~/.local/state/hyprland-nix/backup/<timestamp>/` unless it is
   byte-identical.
2. **Downloads the brand logos** the bar shows for Claude, Kiro and Google
   Chat windows into `~/.local/share/hyprland-nix/icons/`. They're the
   brands' own artwork, so they aren't committed here. Files already there
   are kept, so you can drop in your own. The bar's `clawd.svg` and `kiro.png`
   are optional local files that take priority over the downloads. If none
   loads, the bar falls back to the app's installed icon, then to its name.
3. **Installs the flake into your Nix profile**, if it isn't there yet. If the
   profile entry exists but points somewhere else, it re-points it.
4. **Installs the system pieces**, using sudo only when something differs:
   the GDM session entry (`/usr/share/wayland-sessions/hyprland-nix.desktop`)
   and the portal wiring that lets Ubuntu's xdg-desktop-portal find the Nix
   xdph. The reasons behind each step are in `home/.config/hypr-nix/README.md`.

Prerequisites: Ubuntu with GDM, multi-user Nix with flakes enabled, and an
Intel/Mesa GPU. For other GPUs, swap `nixGLIntel` for another nixGL variant
in the flake and in `hyprland-nix-session`.

## Update

```bash
cd ~/.config/nix-env && nix flake update   # bump pins (or: nix flake update hymission)
nix profile upgrade '.*'                    # build + apply; takes effect at next login
```

The profile is installed from `path:<repo>/home/.config/nix-env`, the real
directory, not the `~/.config/nix-env` symlink. A `path:` flake whose root
is a symlink fails to evaluate ("flake.nix escapes from source"). Using
`path:` rather than a bare path also means files you haven't `git add`ed yet
are still part of the build.

Config edits need no Nix step. `hyprland.lua` reloads on save, and the
Quickshell UIs hot-reload.

In link mode the live config *is* this working tree. Git commands that
rewrite files, such as `checkout`, `switch`, `rebase` or `stash`, also change
the running session, and Hyprland can catch `hyprland.lua` mid-rewrite. Run
`hyprctl reload` afterwards if `hyprctl configerrors` complains.

## Not in this repo

These are needed at runtime but live elsewhere:

- **Dotfiles** (`$HOME`-rooted bare repo): `~/.config/hypr/xdph.conf` (xdph
  always reads that path), `~/.config/shell/login` (the session's login
  environment), and `~/.local/bin/,hyprland-{toggle-master-width,toggle-center-master,snap-pip}`,
  which are shared with the Omarchy session.
- **Separate repos:** `shot-ui` (`shot`, `annotate`, `shot-rec-ctl`; the
  screenshot/recording/annotation UIs), `hypr-daily-note`
  (`,hyprland-daily-note`), and the voxtype fork (the `voxtype` flake input).
- **Kiro:** `kiro-cli` and the `~/.config/kiro/bin/pkexec` shim, which the
  polkit agent labels.

## Moving into the dotfiles later

```bash
~/src/hyprland-nix/install.sh --copy   # symlinks → real files (backs up anything else)
```

This also re-points the Nix profile entry to `path:$HOME/.config/nix-env`.
Then track the same paths in the dotfiles repo (`home/<path>` ↔ `~/<path>`),
and copy `system/` wherever the dotfiles keep root-owned files.

## License

MIT (see `LICENSE`), except the files copied or adapted from other
projects, listed with their licenses in `THIRD_PARTY_NOTICES.md`.
