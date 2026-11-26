#!/usr/bin/env bash
# Lay out the "Hyprland (Nix)" session on an Ubuntu (non-NixOS) machine:
#
#   1. home/   → $HOME   symlinks (default) or copies (--copy)
#   2. icons   → downloads the third-party logos the bar shows (Claude, Kiro,
#                Google Chat), which the repo doesn't redistribute
#   3. Nix     → installs the package set from ~/.config/nix-env if the
#                profile doesn't have it yet (upgrades stay manual, see README)
#   4. system  → GDM session entry + xdg-desktop-portal wiring (sudo, only
#                when something actually needs changing)
#
# Idempotent: re-running changes nothing that's already in place. Anything it
# would overwrite (and that isn't byte-identical) is moved to
# ~/.local/state/hyprland-nix/backup/<timestamp>/ first, never deleted.
#
# Usage: ./install.sh [--dry-run] [--copy] [--no-icons] [--no-nix] [--no-system]
set -euo pipefail

REPO=$(cd "$(dirname "$0")" && pwd -P)
SRC=$REPO/home
MODE=link DRY=0 DO_ICONS=1 DO_NIX=1 DO_SYSTEM=1

# Directories that belong wholly to this setup are linked as one unit, so a
# file newly created in one lands in the repo. Everything else under home/
# sits in directories shared with other software (~/.local/bin,
# ~/.config/systemd/user) and is linked file by file.
WHOLE_DIRS=(.config/hypr-nix .config/nix-env .config/voxtype)

usage() { sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"; }
for a in "$@"; do
  case $a in
    -n|--dry-run) DRY=1 ;;
    --copy) MODE=copy ;;
    --no-icons) DO_ICONS=0 ;;
    --no-nix) DO_NIX=0 ;;
    --no-system) DO_SYSTEM=0 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $a" >&2; usage >&2; exit 2 ;;
  esac
done

BACKUP=${XDG_STATE_HOME:-$HOME/.local/state}/hyprland-nix/backup/$(date +%Y%m%d-%H%M%S)
changed=0 restart_portal=0

say() { printf '%s\n' "$*"; }
run() { # print, and run unless --dry-run
  say "  + $*"
  [ "$DRY" = 1 ] || "$@"
}

backup() { # move $HOME/<rel> out of the way, keeping its relative path
  local rel=$1
  run mkdir -p "$(dirname "$BACKUP/$rel")"
  run mv "$HOME/$rel" "$BACKUP/$rel"
  say "    (backed up to $BACKUP/$rel)"
}

place() { # lay out one entry (file or whole dir) at $HOME/<rel>
  local rel=$1 src=$SRC/$1 dst=$HOME/$1 same=0

  if [ "$MODE" = link ]; then
    [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ] && return
    say "link  ~/$rel"
    if [ -L "$dst" ]; then
      run rm "$dst" # a different symlink: nothing to back up
    elif [ -f "$dst" ] && [ -f "$src" ] && cmp -s "$src" "$dst"; then
      run rm "$dst" # identical regular file
      same=1
    elif [ -e "$dst" ]; then
      backup "$rel"
    fi
    run mkdir -p "$(dirname "$dst")"
    run ln -s "$src" "$dst"
  else
    if [ -d "$src" ]; then
      [ ! -L "$dst" ] && [ -d "$dst" ] && diff -rq "$src" "$dst" >/dev/null 2>&1 && return
    else
      [ ! -L "$dst" ] && [ -f "$dst" ] && cmp -s "$src" "$dst" && return
    fi
    say "copy  ~/$rel"
    if [ -L "$dst" ]; then
      run rm "$dst" # our (or some) symlink: replace with the real thing
    elif [ -e "$dst" ]; then
      backup "$rel"
    fi
    run mkdir -p "$(dirname "$dst")"
    run cp -a "$src" "$dst"
  fi
  changed=1
  # Same bytes behind a symlink now: nothing for systemd to pick up.
  [ "$same" = 1 ] || case $rel in .config/systemd/*) restart_portal=1 ;; esac
}

is_in_whole_dir() {
  local rel=$1 d
  for d in "${WHOLE_DIRS[@]}"; do
    case $rel in "$d"/*) return 0 ;; esac
  done
  return 1
}

# ---- 1. home/ → $HOME --------------------------------------------------------
say "== files ($MODE mode)"
for d in "${WHOLE_DIRS[@]}"; do place "$d"; done
while IFS= read -r -d '' f; do
  rel=${f#"$SRC"/}
  is_in_whole_dir "$rel" || place "$rel"
done < <(find "$SRC" \( -type f -o -type l \) -print0 | sort -z)

# ---- 2. brand icons ----------------------------------------------------------
# Logos are the brands' own, so they're fetched rather than committed. Pinned
# URLs; a file that's already there is kept (drop your own in to override).
# A failed download isn't fatal: the bar falls back to the app's theme icon,
# then to its name (see titleIsland in quickshell/shell.qml).
ICON_DIR=${XDG_DATA_HOME:-$HOME/.local/share}/hyprland-nix/icons
SIMPLE_ICONS=https://cdn.jsdelivr.net/npm/simple-icons@16.38.1/icons
ICONS=(
  "claude.svg     $SIMPLE_ICONS/claude.svg"
  "googlechat.svg $SIMPLE_ICONS/googlechat.svg"
  "kiro.svg       https://kiro.dev/icon.svg"
)
if [ "$DO_ICONS" = 1 ]; then
  say "== icons"
  for entry in "${ICONS[@]}"; do
    read -r name url <<<"$entry"
    [ -s "$ICON_DIR/$name" ] && continue
    say "fetch $name"
    say "  + curl $url"
    [ "$DRY" = 1 ] && continue
    mkdir -p "$ICON_DIR"
    tmp=$(mktemp "$ICON_DIR/.$name.XXXXXX")
    # Only keep it if it really is an SVG (not an HTML error page).
    if curl -fsSL --max-time 20 "$url" -o "$tmp" && grep -q '<svg' "$tmp"; then
      mv "$tmp" "$ICON_DIR/$name"
      changed=1
    else
      rm -f "$tmp"
      say "  ! couldn't fetch $name; the bar will fall back (re-run to retry)"
    fi
  done
fi

# ---- 3. Nix package set ------------------------------------------------------
# The profile must point at a *real* directory: a `path:` flake whose root is a
# symlink fails ("flake.nix escapes from source"), so in link mode that's the
# repo's copy, not ~/.config/nix-env. `path:` (not a bare path) also keeps Nix
# from treating it as a git flake, which would hide files not yet `git add`ed.
if [ "$MODE" = link ]; then FLAKE="path:$SRC/.config/nix-env"; else FLAKE="path:$HOME/.config/nix-env"; fi
if [ "$DO_NIX" = 1 ]; then
  say "== nix profile"
  # Our entry, wherever it was installed from (repo or ~/.config/nix-env).
  # Nix 2.19 lists elements as an array and removes them by index.
  # python3, not jq: it ships with Ubuntu.
  entry=$(nix profile list --json 2>/dev/null | python3 -c '
import json, sys
for i, e in enumerate(json.load(sys.stdin).get("elements", [])):
    url = e.get("originalUrl") or ""
    if url.endswith("/.config/nix-env"):
        print(i, url); break')
  idx=${entry%% *} url=${entry#* }
  if [ -z "$entry" ]; then
    run nix profile install "$FLAKE"
    changed=1
  elif [ "$url" != "$FLAKE" ]; then
    # Same flake, new location: re-point the entry so `nix profile upgrade`
    # keeps working. Unchanged inputs → same store path, nothing rebuilds.
    say "  re-pointing profile entry $idx: $url → $FLAKE"
    run nix profile remove "$idx"
    if [ "$DRY" = 0 ] && ! nix profile install "$FLAKE"; then
      say "  install failed; rolling the profile back to keep the old entry"
      nix profile rollback
      exit 1
    fi
    [ "$DRY" = 1 ] && say "  + nix profile install $FLAKE"
    changed=1
  else
    say "  installed from $FLAKE; apply changes with: nix profile upgrade '.*'"
  fi
fi

# ---- 4. system bits ----------------------------------------------------------
if [ "$DO_SYSTEM" = 1 ]; then
  say "== system"
  # GDM session entry. Session files can't expand $HOME, hence the template.
  session=/usr/share/wayland-sessions/hyprland-nix.desktop
  rendered=$(sed -e '/^#/d' -e "s|@HOME@|$HOME|g" "$REPO/system$session.in")
  if [ "$(cat "$session" 2>/dev/null)" != "$rendered" ]; then
    say "install $session"
    if [ "$DRY" = 1 ]; then
      say "  + sudo install -m 644 <rendered template> $session"
    else
      printf '%s\n' "$rendered" | sudo install -D -m 644 -o root -g root /dev/stdin "$session"
    fi
    changed=1
  fi

  # Ubuntu's xdg-desktop-portal only reads /usr/share for portal definitions,
  # not XDG_DATA_DIRS. Symlink so it follows `nix profile upgrade`.
  portal=/usr/share/xdg-desktop-portal/portals/hyprland.portal
  portal_src=$HOME/.nix-profile/share/xdg-desktop-portal/portals/hyprland.portal
  if [ "$(readlink "$portal" 2>/dev/null)" != "$portal_src" ]; then
    say "link  $portal"
    run sudo ln -sfn "$portal_src" "$portal"
    changed=1 restart_portal=1
  fi

  # The user systemd manager doesn't search ~/.nix-profile for units, and
  # `systemctl --user link` refuses a unit that is itself a symlink.
  unit=$HOME/.config/systemd/user/xdg-desktop-portal-hyprland.service
  unit_src=$HOME/.nix-profile/share/systemd/user/xdg-desktop-portal-hyprland.service
  if [ "$(readlink "$unit" 2>/dev/null)" != "$unit_src" ]; then
    say "link  ~/.config/systemd/user/xdg-desktop-portal-hyprland.service"
    run mkdir -p "$(dirname "$unit")"
    run ln -sfn "$unit_src" "$unit"
    changed=1 restart_portal=1
  fi
fi
# Portal wiring or the xdph drop-in changed: make systemd and the portal see it.
if [ "$restart_portal" = 1 ]; then
    run systemctl --user daemon-reload
    run systemctl --user restart xdg-desktop-portal
fi

if [ "$changed" = 0 ]; then
  say "== nothing to do"
elif [ "$DRY" = 1 ]; then
  say "== dry run: nothing changed"
fi
