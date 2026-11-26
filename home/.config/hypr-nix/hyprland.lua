-- Standalone Hyprland config for the "Hyprland (Nix)" GDM session on Ubuntu.
-- Deliberately independent of ~/.config/hypr (Omarchy's config, which needs
-- /usr/share/omarchy and its `o.*` helpers) — so only `hl.*` API here.
-- Loaded via `-c` from ~/.local/bin/hyprland-nix-session.
-- Look'n'feel copied from Omarchy's default/hypr/looknfeel.lua + the
-- tokyo-night theme (github.com/basecamp/omarchy, dev branch, 2026-09).
-- Reference: https://wiki.hypr.land/Configuring/Start/

local home = os.getenv("HOME")
local here = home .. "/.config/hypr-nix"

-- Hyprland runs under nixGLIntel, whose LD_LIBRARY_PATH/driver vars point at
-- Nix's Mesa and break Ubuntu-built apps that inherit them. Strip them for
-- everything we launch (only Quickshell, a Nix GL app, keeps them).
-- Known ceiling: also drops any LD_LIBRARY_PATH GDM itself had set (none today).
local host = "env -u LD_LIBRARY_PATH -u LIBGL_DRIVERS_PATH -u LIBVA_DRIVERS_PATH"
  .. " -u GBM_BACKENDS_PATH -u __EGL_VENDOR_LIBRARY_FILENAMES "

-- kitty is GPU-accelerated (needs working OpenGL/EGL), unlike foot which was
-- CPU-rendered. As a Nix-built GL app it must run under nixGLIntel and KEEP
-- nixGL's driver env — the same treatment Quickshell gets — NOT the `host`
-- env-strip (which is for Ubuntu-built apps and leaves kitty unable to find a
-- valid EGL display → "Failed to create GLFWwindow").
local terminal = "nixGLIntel kitty --config " .. here .. "/kitty.conf" -- Nix-built; see nix-env/flake.nix
-- SUPER+RETURN opens a new terminal in the focused terminal's CWD (falls back
-- to $HOME for non-terminals). kitty runs single-instance (~10ms per window vs
-- ~0.5s cold) and each OS window gets a unique `kitty-<ns>` class — see the
-- script's header; window rules must match `class:^kitty`, not `^kitty$`.
local terminalCwd = home .. "/.local/bin/,hyprland-terminal-cwd " .. terminal
local fileManager = host .. "nautilus --new-window"
-- SUPER+SPACE opens the Quickshell command menu ("Spotlight"): custom actions
-- (power, logout…) merged inline with every .desktop app in one fuzzy list.
-- The menu, and its j4-dmenu-desktop app enumeration/launch, live in
-- quickshell/shell.qml; here we just poke its IpcHandler. `qs` is the Nix
-- Quickshell (keeps nixGL's env — no `host` strip), targeting the same -p
-- config the autostart launched.
local menu = home .. "/.nix-profile/bin/qs -p " .. here
  .. "/quickshell/shell.qml ipc call menu toggle"
-- TEMPORARY (2026-11-26): time each SUPER+SPACE press to catch the
-- intermittent ~2s open. Logs to $XDG_RUNTIME_DIR/menu-timing.log. Delete this
-- line (and menu-toggle-timed.sh) once diagnosed.
menu = here .. "/menu-toggle-timed.sh"
local mainMod = "SUPER"
-- SUPER+SHIFT+P opens the Pomodoro prompt ("25m Fix the lists issue"), also in
-- quickshell/shell.qml. `ipc call pomodoro toggle` pauses/resumes a running task.
local pomodoro = home .. "/.nix-profile/bin/qs -p " .. here
  .. "/quickshell/shell.qml ipc call pomodoro prompt"

-- Lid closed + an external monitor plugged in → turn the laptop panel off.
-- Evaluated on every config load; the "switch:Lid Switch" bind below reloads
-- on each lid toggle, so this is the only place the decision lives. The
-- external-monitor check avoids disabling the only screen (logind suspends
-- on lid close when undocked anyway). Known ceiling: panel name hardcoded.
-- Reads output only: os.execute's exit status is unusable inside Hyprland
-- (it reaps children itself → "No child processes").
local function sh_out(cmd)
  local p = io.popen(cmd .. " 2>/dev/null")
  if not p then return "" end
  local out = p:read("a") or ""
  p:close()
  return out
end
local lid = sh_out("cat /proc/acpi/button/lid/*/state")
-- Only act on the lid state at genuine session start, not on every reload.
-- This file re-runs top-to-bottom on each `hyprctl reload` (config save, lid
-- toggle), but /proc/acpi/button/lid/*/state can get stuck at "closed" after a
-- missed ACPI open-event on this machine — so re-reading it on reload would
-- disable eDP-1 even with the lid open (the "black session" lingering on the
-- external output). A runtime-dir marker (cleared on reboot) makes this a
-- once-per-session decision; after that the switch:on/off binds below, which
-- carry the real transition, own the panel's enabled state.
local first_load = sh_out("test -e \"$XDG_RUNTIME_DIR/hypr-nix-lid-init\" && echo seen"):find("seen") == nil
sh_out("touch \"$XDG_RUNTIME_DIR/hypr-nix-lid-init\"")
-- The lid-closed marker tracks the lid as reported by the switch:on/off
-- events (seeded from the lid file only at session start). It is *only*
-- touched by lid events, never by hotplug: the panel's state is derived from
-- "lid closed AND external connected", re-evaluated on reload and on every
-- monitor add/remove. Previously monitor.removed deleted the marker, so a
-- brief DP-1 hotplug blip (dock/cable/monitor power-save) re-enabled eDP-1
-- with the lid shut and nothing turned it off again when DP-1 came back.
-- Known ceiling: a missed lid-open event leaves the marker stale until the
-- next lid toggle (same as before).
local lid_marker = "\"$XDG_RUNTIME_DIR/hypr-nix-lid-closed\""
if first_load and lid:find("closed") ~= nil then
  sh_out("touch " .. lid_marker)
end
local function external_connected()
  -- %f[%w] so "disconnected" doesn't count as "connected".
  return sh_out("cat /sys/class/drm/card*-DP-*/status /sys/class/drm/card*-HDMI-*/status")
    :find("%f[%w]connected") ~= nil
end
local function lid_closed()
  return sh_out("test -e " .. lid_marker .. " && echo closed"):find("closed") ~= nil
end
-- Never disable the only screen: undocked, the panel stays on regardless.
if lid_closed() and external_connected() then
  hl.monitor({ output = "eDP-1", disabled = true })
end
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })
-- Undocked (or external blipped) with the lid shut → bring the panel back,
-- or there's nothing left to render on. Marker is kept so re-docking works.
hl.on("monitor.removed", function()
  if not external_connected() then
    hl.monitor({ output = "eDP-1", mode = "preferred", position = "auto", scale = "auto", disabled = false })
  end
end)
-- External (re)appeared with the lid shut → turn the panel off again. Covers
-- the hotplug blip above and "closed the lid undocked, then docked".
-- No loop: disabling eDP-1 fires monitor.removed, which is a no-op while
-- docked; re-enabling it fires monitor.added, a no-op while undocked.
hl.on("monitor.added", function()
  if lid_closed() and external_connected() then
    hl.monitor({ output = "eDP-1", disabled = true })
  end
end)

-------------------------------
---- ENVIRONMENT VARIABLES ----
-------------------------------
-- Omarchy leaves the cursor at Adwaita (Arch's default); Ubuntu's fallback
-- here is the old X11 one, so name it explicitly.
hl.env("XCURSOR_THEME", "Adwaita")
hl.env("XCURSOR_SIZE", "24")
hl.env("XCURSOR_PATH", home .. "/.local/share/icons:/usr/share/icons")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("GDK_BACKEND", "wayland,x11,*")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
-- voxtype's Quickshell OSD frontend ([osd] frontend = "quickshell" in
-- ~/.config/voxtype/config.toml) locates its QML via this var. The QML tree
-- isn't shipped in any Nix package output, so it's vendored into the dotfiles
-- here rather than copied to ~/.local/share via `voxtype setup quickshell`
-- (that copy drifts from the daemon on upgrade and isn't tracked). Re-sync from
-- the pinned voxtype source's quickshell/ dir when bumping voxtype in nix-env.
hl.env("VOXTYPE_OSD_QML_PATH", here .. "/voxtype-osd/quickshell")
-- voxtype links Nix's alsa-lib, which hunts for PCM plugins on a Nix path, not
-- the host's /usr/lib. Point it at the PipeWire ALSA plugin pulled into the
-- profile (pipewire in nix-env/flake.nix) so opening the "default" device works
-- — without this, recording fails with snd_pcm_open error 6. Profile path, so
-- it's gc-rooted and stable across upgrades (not a bare /nix/store hash).
hl.env("ALSA_PLUGIN_DIR", home .. "/.nix-profile/lib/alsa-lib")

------------------
---- AUTOSTART ----
------------------
local layer_clients = {
  home .. "/.nix-profile/bin/hyprpaper -c " .. here .. "/hyprpaper.conf",
  "quickshell -p " .. here .. "/quickshell/shell.qml",
  "quickshell -p " .. here .. "/polkit/shell.qml",
}
local function respawn_layer_clients(delay)
  for _, cmd in ipairs(layer_clients) do
    hl.exec_cmd("sh -c 'sleep " .. (delay or 0) .. "; pgrep -u \"$USER\" -xf \"" .. cmd
      .. "\" >/dev/null || exec " .. cmd .. "'")
  end
end
hl.on("hyprland.start", function()
  -- Let D-Bus/systemd-activated services (portals, keyring...) see this session.
  hl.exec_cmd("dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP HYPRLAND_INSTANCE_SIGNATURE")
  -- Polkit agent: Omarchy-style prompt that also names the Kiro session behind a
  -- pkexec (polkit/shell.qml). One agent per session, so it replaces
  -- hyprpolkitagent (still in the profile as a fallback). Needs the polkitHost
  -- override in nix-env/flake.nix to find Ubuntu's helper.
  -- (started by respawn_layer_clients below)
  -- NM secret agent: answers NetworkManager's VPN password requests (the job
  -- gnome-shell does on GNOME). Registers as an agent regardless of whether
  -- its tray icon renders — Quickshell has no SNI tray, so the icon is a no-op
  -- here; we only need the agent. Without it, bringing up a VPN whose secret
  -- is agent-owned (password-flags=1) fails with "cannot ask without ask option".
  hl.exec_cmd("nm-applet --indicator")
  -- voxtype voice-to-text daemon (ALT+SPACE toggles dictation). Nix-built
  -- and wrapped, so no host env-strip. The built-in evdev hotkey is disabled in
  -- ~/.config/voxtype/config.toml ([hotkey] enabled=false) — the daemon takes no
  -- CLI flag for it in v1.1.0 — so we drive record start/stop from the bind and
  -- it never needs the `input` group. Not the systemd unit — that hardcodes
  -- /usr/bin paths (see nix-env/flake.nix).
  hl.exec_cmd(home .. "/.nix-profile/bin/voxtype daemon")
  -- Wallpaper. hyprpaper defaults to ~/.config/hypr/hyprpaper.conf (Omarchy's),
  -- so point it at this session's config explicitly with -c.
  respawn_layer_clients()
end)

-- Respawn the Wayland clients above if they've died. Undocking with the lid
-- closed briefly leaves zero outputs; Hyprland then kills layer-shell clients
-- with a protocol error ("The Wayland connection experienced a fatal error")
-- and nothing restarted them → black screen, no bar, no SUPER+SPACE.
-- Deferred 2s so the replacement output exists before they reconnect.
-- `pgrep -f` matches the full command line, so each guard only fires for its
-- own instance (the voxtype OSD Quickshell has a different -p path).
hl.on("monitor.added", function() respawn_layer_clients(2) end)
hl.on("monitor.removed", function() respawn_layer_clients(2) end)

-- Workspace tiles (Hymission plugin, locally patched): a persistent sidebar
-- region (workspaces "sidebar:N") on the left of the ultrawide, plus presenter
-- mode. Managed by ~/.local/bin/,hyprland-regionctl, driven from the
-- SUPER+SPACE menu.
--
-- Built by nix-env/flake.nix (patched, against the profile's own Hyprland, so
-- the ABI matches). hl.plugin.load only records the path; once this file has
-- been evaluated Hyprland loads it and evaluates the config again, and on that
-- second pass hl.plugin.hymission exists and the block below runs. Plugins are
-- keyed by path string, so this stable profile path is loaded once per session:
-- a `nix profile upgrade` takes effect at the next login, together with the
-- Hyprland it was built against. Don't also `hyprctl plugin load` a store path
-- by hand — that's a second copy.
--
-- Everything below is skipped while the plugin isn't loaded (first pass, or
-- the load failed), which also keeps plugin:hymission:* keys from erroring.
-- Every config load (each save of this file) resets plugin options to
-- defaults — tiles off, sidebar gone — so re-apply them and let
-- `regionctl init` (idempotent; respects a hidden sidebar) re-add the sidebar.
hl.plugin.load(home .. "/.nix-profile/lib/libhymission.so")
local regionctl = host .. home .. "/.local/bin/,hyprland-regionctl"
if hl.plugin and hl.plugin.hymission then
  hl.config({ plugin = { hymission = {
    tiles_enabled = 1,
    tile_min_width = 240,
    tile_divider_hit_width = 20, -- the whole inter-tile gap is grabbable
    tile_divider_modifier = 1, -- local patch: SUPER + left/right drag, resize cursor
  } } })
  hl.exec_cmd(regionctl .. " init")
  -- Re-docking brings the ultrawide back without its sidebar; regionctl skips
  -- monitors narrower than 2560 logical px (the laptop panel).
  hl.on("monitor.added", function() hl.exec_cmd("sh -c 'sleep 2; exec " .. regionctl .. " init'") end)
end

-----------------------
---- LOOK AND FEEL ----
-----------------------
local active_border_color = "rgb(7aa2f7)" -- tokyo-night accent
local inactive_border_color = "rgba(595959aa)"

hl.config({
  general = {
    gaps_in = 5,
    -- css_gaps table (per Hyprland docs: int, or { top, left, right, bottom }).
    -- Smaller top gap so tiled windows sit close under the "islands" bar (its
    -- 32px reserved zone already offsets them); normal 10px on the other sides.
    gaps_out = { top = 4, left = 10, right = 10, bottom = 10 },
    border_size = 2,
    col = { active_border = active_border_color, inactive_border = inactive_border_color },
    resize_on_border = false,
    allow_tearing = false,
    layout = "dwindle",
  },
  decoration = {
    rounding = 0,
    shadow = { enabled = false },
    blur = { enabled = false },
  },
  group = {
    col = { border_active = active_border_color, border_inactive = inactive_border_color },
    -- Tab bar: Omarchy's groupbar layout, but bigger text and solid
    -- tokyo-night fills (Omarchy's translucent black + white text is hard to
    -- read over light windows).
    groupbar = {
      font_size = 14,
      font_family = "DejaVu Sans",
      font_weight_active = "bold",
      font_weight_inactive = "normal",
      height = 24,
      indicator_height = 0,
      gaps_in = 5,
      gaps_out = 0,
      gradients = true,
      gradient_rounding = 0,
      gradient_round_only_edges = false,
      text_color = "rgb(1a1b26)",
      text_color_inactive = "rgb(a9b1d6)",
      col = { active = "rgb(7aa2f7)", inactive = "rgb(32344a)" },
    },
  },
  animations = { enabled = true },
  dwindle = { preserve_split = true, force_split = 2 },
  scrolling = { column_width = 0.49 }, -- Omarchy default: two columns per screen
  -- From ~/.config/hypr/looknfeel.lua; backs SUPER+M / SUPER+ALT+M.
  master = {
    orientation = "center",
    allow_small_split = true,
    mfact = 0.55,
    new_status = "inherit",
    always_keep_position = true,
    slave_count_for_center_master = 0,
  },
  misc = {
    force_default_wallpaper = 0,
    disable_hyprland_logo = true,
    disable_splash_rendering = true,
    disable_scale_notification = true,
    focus_on_activate = true,
  },
  cursor = { hide_on_key_press = true, warp_on_change_workspace = 1 },
})

hl.curve("easeOutQuint", { type = "bezier", points = { { 0.23, 1 }, { 0.32, 1 } } })
hl.curve("easeInOutCubic", { type = "bezier", points = { { 0.65, 0.05 }, { 0.36, 1 } } })
hl.curve("linear", { type = "bezier", points = { { 0, 0 }, { 1, 1 } } })
hl.curve("almostLinear", { type = "bezier", points = { { 0.5, 0.5 }, { 0.75, 1.0 } } })
hl.curve("quick", { type = "bezier", points = { { 0.15, 0 }, { 0.1, 1 } } })

hl.animation({ leaf = "global", enabled = true, speed = 10, bezier = "default" })
hl.animation({ leaf = "border", enabled = true, speed = 5.39, bezier = "easeOutQuint" })
hl.animation({ leaf = "windows", enabled = true, speed = 3.79, bezier = "easeOutQuint" })
hl.animation({ leaf = "windowsIn", enabled = true, speed = 4.1, bezier = "easeOutQuint", style = "popin 87%" })
hl.animation({ leaf = "windowsOut", enabled = true, speed = 1.49, bezier = "linear", style = "popin 87%" })
hl.animation({ leaf = "fadeIn", enabled = true, speed = 1.73, bezier = "almostLinear" })
hl.animation({ leaf = "fadeOut", enabled = true, speed = 1.46, bezier = "almostLinear" })
hl.animation({ leaf = "fade", enabled = true, speed = 3.03, bezier = "quick" })
hl.animation({ leaf = "fadeSwitch", enabled = false })
hl.animation({ leaf = "layers", enabled = true, speed = 3.81, bezier = "easeOutQuint" })
hl.animation({ leaf = "layersIn", enabled = true, speed = 4, bezier = "easeOutQuint", style = "fade" })
hl.animation({ leaf = "layersOut", enabled = true, speed = 1.5, bezier = "linear", style = "fade" })
hl.animation({ leaf = "fadeLayersIn", enabled = true, speed = 1.79, bezier = "almostLinear" })
hl.animation({ leaf = "fadeLayersOut", enabled = true, speed = 1.39, bezier = "almostLinear" })
hl.animation({ leaf = "workspaces", enabled = false })

---------------
---- INPUT ----
---------------
hl.config({
  input = {
    -- us first (ANSI), pt second: keeps every bind layout-independent (Hyprland
    -- resolves binds against the first layout). Alt+Shift cycles between them
    -- via a compositor keybind (see the Alt_L+Shift_L binds below), NOT the XKB
    -- `grp:alt_shift_toggle` option: that toggle runs inside libxkbcommon off
    -- the events forwarded to the focused surface, and a fullscreen Firefox
    -- consumes/reorders the modifier events for its own shortcuts, so the
    -- toggle intermittently never fired in fullscreen. A Hyprland bind is
    -- handled before the event reaches the window, so fullscreen can't eat it.
    -- The Quickshell bar shows the active one (listens to the `activelayout`
    -- IPC event, which fires however the layout changed). kb_model applies to
    -- both — the pt layout still types on this ANSI-physical keyboard, only the
    -- symbol mapping changes.
    kb_layout = "us,pt",
    kb_model = "pc104", -- ANSI
    follow_mouse = 1,
    touchpad = { natural_scroll = true }, -- matches the GNOME setting here
  },
})
hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })

---------------------
---- KEYBINDINGS ----
---------------------
-- Ported from Omarchy's default/hypr/bindings/tiling-v2.lua + utilities.lua
-- + config/hypr/bindings.lua (dev branch, 2026-09) and our own
-- ~/.config/hypr/bindings.lua (vim-style HJKL). Binds that call omarchy-*
-- scripts are left out (not installed here). Workspace keys use keycodes
-- (code:10 = 1 ... code:19 = 0), like Omarchy, so they're layout-independent.
--
-- The optional third argument is a description (or an opts table with
-- `description`). Described binds show up in `hyprctl binds -j` and in the
-- Super-hold tiling hints overlay (quickshell/TilingHints.qml), which reads
-- the list written to $XDG_RUNTIME_DIR/hypr-keybindings.txt at the end of the
-- keybindings section. The overlay looks hints up by these exact strings.
local keymap = {}
local key_print = {
  ["code:10"] = "1", ["code:11"] = "2", ["code:12"] = "3", ["code:13"] = "4",
  ["code:14"] = "5", ["code:15"] = "6", ["code:16"] = "7", ["code:17"] = "8",
  ["code:18"] = "9", ["code:19"] = "0", ["code:20"] = "MINUS", ["code:21"] = "EQUAL",
  ["mouse:272"] = "LEFT MOUSE BUTTON", ["mouse:273"] = "RIGHT MOUSE BUTTON",
}
local function bind(keys, dsp, opts)
  if type(opts) == "string" then opts = { description = opts } end
  if opts and opts.description then
    -- "SHIFT + ALT + code:10" -> "SUPER SHIFT ALT + 1" (Omarchy's printed form)
    local parts = {}
    for part in string.gmatch(keys, "[^+]+") do parts[#parts + 1] = part:match("^%s*(.-)%s*$") end
    local key = table.remove(parts)
    table.insert(parts, 1, mainMod)
    keymap[#keymap + 1] = table.concat(parts, " ") .. " + " .. (key_print[key] or key)
      .. " → " .. opts.description
  end
  hl.bind(mainMod .. " + " .. keys, dsp, opts)
end
local function run(cmd) return hl.dsp.exec_cmd(host .. cmd) end
local browser = "gtk-launch \"$(xdg-settings get default-web-browser)\""

-- Apps
bind("RETURN", hl.dsp.exec_cmd(terminalCwd), "Terminal")
bind("SPACE", hl.dsp.exec_cmd(menu), "Command menu")
bind("SHIFT + P", hl.dsp.exec_cmd(pomodoro))
bind("SHIFT + RETURN", run(browser))
bind("SHIFT + B", run(browser), "Browser")
bind("SHIFT + F", hl.dsp.exec_cmd(fileManager))
-- Voice-to-text: press once to dictate, again to transcribe + submit. voxtype
-- is Nix-built and wrapped (its own wtype/wl-clipboard on PATH), so it does NOT
-- go through `run` (the host env-strip is for Ubuntu-built apps). Daemon is
-- autostarted in the hyprland.start handler above; installed via nix-env/flake.nix.
-- Wrapped by ~/.config/voxtype/dictate-toggle.sh, which also records a raw WAV
-- per dictation for on-demand fluency analysis (second-brain/areas/english).
hl.bind("ALT + SPACE", hl.dsp.exec_cmd(home .. "/.config/voxtype/dictate-toggle.sh"))

-- Keyboard layout switch (us <-> pt). Compositor-level bind on Alt+Shift, done
-- here instead of the XKB `grp:alt_shift_toggle` option (see the kb_layout
-- comment in the input section): the XKB toggle ran off events forwarded to the
-- focused surface, and a fullscreen Firefox consumed/reordered them, so it
-- intermittently never fired. A Hyprland bind is handled before the window sees
-- the event. `all` keeps every keyboard in sync (matches quickshell/shell.qml's
-- switch call); `next` cycles.
--
-- Form matters: the held key must be a modifier NAME (ALT/SHIFT) and the trigger
-- a keysym (Alt_L/Shift_L). The pure-keysym form "Alt_L + Shift_L" never matches
-- on this build (verified empirically — it registers with modmask 0 and never
-- fires). Only Alt-then-Shift is bound: binding Shift-then-Alt too would toggle
-- the layout when tapping Alt mid-selection (Shift held), an easy accidental hit.
hl.bind("ALT + Shift_L", hl.dsp.exec_cmd("hyprctl switchxkblayout all next"))
bind("SHIFT + E", hl.dsp.exit()) -- not Omarchy (it uses its SUPER+ESCAPE menu)
-- Screen lock. swaylock is HOST-built (Ubuntu's, /usr/bin/swaylock): it links
-- the host libpam and authenticates via /etc/pam.d/swaylock -> login, the same
-- stack TTY login uses. Goes through `run` (host env-strip) like foot/nautilus,
-- since a host binary breaks under nixGL's LD_LIBRARY_PATH. The Nix hyprlock was
-- dropped: linked to Nix's libpam, it couldn't load Ubuntu's PAM modules -> the
-- password was never accepted (lockout). Look'n'feel in swaylock.conf.
bind("ESCAPE", run("swaylock -f -C " .. here .. "/swaylock.conf"))

-- Windows
bind("W", hl.dsp.window.close(), "Close window")
bind("CTRL + J", hl.dsp.layout("togglesplit"), "Toggle window split") -- Omarchy: SUPER+J; moved for HJKL
bind("P", hl.dsp.window.pseudo(), "Pseudo window")
bind("T", hl.dsp.window.float({ action = "toggle" }), "Toggle window floating/tiling")
-- SUPER+F: fullscreen *within the window's region*. Hyprland maximizes the
-- window (internal = 1) while telling the app it's fullscreen (client = 2), so
-- browsers/players hide their chrome. Unlike true fullscreen this stays inside
-- a Hymission tile — the sidebar stays visible — and on a plain monitor it just
-- fills the area below the bar. Toggles back to normal on a second press.
-- SUPER+CTRL+F: true fullscreen (covers the whole monitor, tiles included).
-- Was the other way round (Omarchy defaults; CTRL+F was internal 0/client 2).
local function region_fullscreen()
  local w = hl.get_active_window()
  if not w then return end
  if w.fullscreen == 1 and w.fullscreen_client == 2 then
    hl.dispatch(hl.dsp.window.fullscreen_state({ internal = 0, client = 0 }))
  else
    hl.dispatch(hl.dsp.window.fullscreen_state({ internal = 1, client = 2 }))
  end
end
bind("F", region_fullscreen, "Full screen")
bind("CTRL + F", hl.dsp.window.fullscreen({ mode = "fullscreen" }), "Full screen (whole monitor)")
bind("ALT + F", hl.dsp.window.fullscreen({ mode = "maximized" }), "Maximize window")

-- OmniWM/niri-style "consume or expel" on SUPER+ALT+H/J/K: a window
-- in a group leaves it toward that side; otherwise it joins the neighbour
-- on that side (grouping it if needed). So pressing it twice from a plain
-- window ends up like the old swap. With no neighbour it just moves (e.g.
-- to the next monitor).
local function consume_or_expel(dir)
  return function()
    local win = hl.get_active_window()
    if not win or win.floating then return end
    local focus_win = hl.dsp.focus({ window = "address:" .. win.address })
    if win.group and win.group.size > 1 then
      -- A 2-window group would leave its other window as a lone tabbed
      -- group; dissolve that one too, like niri leaves a plain column.
      local other
      if win.group.size == 2 then
        for _, m in ipairs(win.group.members) do
          if m.address ~= win.address then other = m end
        end
      end
      hl.dispatch(hl.dsp.window.move({ out_of_group = dir }))
      if other then
        hl.dispatch(hl.dsp.focus({ window = "address:" .. other.address }))
        hl.dispatch(hl.dsp.group.toggle())
      end
      hl.dispatch(focus_win) -- expelling can move focus elsewhere
      return
    end
    hl.dispatch(hl.dsp.window.move({ into_or_create_group = dir }))
    local after = hl.get_active_window()
    if not (after and after.group and after.group.size > 1) then
      hl.dispatch(hl.dsp.window.move({ direction = dir }))
    end
  end
end

-- Focus / swap: arrows (Omarchy) and HJKL (ours)
for _, d in ipairs({
  { "LEFT", "H", "l" }, { "RIGHT", "L", "r" }, { "UP", "K", "u" }, { "DOWN", "J", "d" },
}) do
  local arrow, vim, dir = d[1], d[2], d[3]
  local word = ({ l = "left", r = "right", u = "up", d = "down" })[dir]
  local side = ({ l = "left", r = "right", u = "above", d = "below" })[dir]
  -- HJKL first: when one description has several keys, the hints overlay
  -- shows the first one listed.
  for _, key in ipairs({ vim, arrow }) do
    bind(key, hl.dsp.focus({ direction = dir }), "Focus on " .. side .. " window")
    bind("SHIFT + " .. key, hl.dsp.window.swap({ direction = dir }),
      dir == "l" and "Swap window to the left" or dir == "r" and "Swap window to the right"
      or "Swap window " .. word)
  end
  -- SUPER+ALT+L is the dwindle/scrolling toggle (as in ~/.config/hypr), so
  -- consume-or-expel right has no HJKL key for now.
  if vim ~= "L" then bind("ALT + " .. vim, consume_or_expel(dir), "Consume or expel " .. word) end
  bind("SHIFT + ALT + " .. arrow, hl.dsp.workspace.move({ monitor = dir }), "Move workspace to " .. word .. " monitor")
  bind("ALT + " .. arrow, hl.dsp.window.move({ into_group = dir }), "Move window to group " .. word)
end

-- Workspaces
-- Two sets when the Hymission sidebar is up: numbered workspaces for the main
-- area, and "sidebar:1", "sidebar:2", ... for the sidebar tile. SUPER+N acts on
-- whichever tile has focus (focus follows the mouse; SUPER+H/L or the bar
-- reach the other one): in the sidebar it means sidebar workspace N, anywhere
-- else workspace N. Hymission opens a hidden workspace in the focused tile, so
-- that's all it takes. Without a sidebar tile (plugin not loaded, laptop
-- panel) a sidebar workspace is just a named one and SUPER+N stays numeric.
-- `regions` is global so the bar can drive it: hyprctl eval "regions.show('3')".
regions = {}
function regions.is_sidebar(name)
  return type(name) == "string" and name:match("^sidebar:%d+$") ~= nil
end
function regions.sidebar_name(n)
  return "sidebar:" .. tostring(n)
end
local function ws_selector(name)
  return name:match("^%-?%d+$") and name or ("name:" .. name)
end
-- The sidebar tile on the focused monitor (nil when there isn't one).
local function sidebar_tile()
  if not (hl.plugin and hl.plugin.hymission) then return nil end
  local ok, s = pcall(hl.plugin.hymission.tiles_state)
  local mon = hl.get_active_monitor()
  if not ok or not s or not s.enabled or not mon then return nil end
  for _, t in ipairs(s.tiles) do
    if t.monitor == mon.name and regions.is_sidebar(t.activeWorkspace.name) then return t end
  end
  return nil
end
-- True when the focused tile shows a sidebar workspace: the sidebar itself,
-- or presenter mode's right-hand "aside" tile (it shows sidebar:N+1), so
-- SUPER+N pages through sidebar:N in either.
function regions.in_sidebar()
  if not (hl.plugin and hl.plugin.hymission) then return false end
  local ok, s = pcall(hl.plugin.hymission.tiles_state)
  local mon = hl.get_active_monitor()
  if not ok or not s or not s.enabled or not mon then return false end
  for _, t in ipairs(s.tiles) do
    if t.monitor == mon.name and t.focused then return regions.is_sidebar(t.activeWorkspace.name) end
  end
  return false
end
-- Workspace N in the focused tile's set.
local function region_ws(n)
  return regions.in_sidebar() and regions.sidebar_name(n) or tostring(n)
end
-- Show a workspace in the tile it belongs to (sidebar ones in the sidebar,
-- the rest in the main area), whichever tile has focus now. The sidebar is
-- always the leftmost tile, the main area the one right of it.
function regions.show(name)
  local side = sidebar_tile()
  if side then
    local want_side = regions.is_sidebar(name)
    if want_side and not side.focused then hl.plugin.hymission.tile_focus("left")
    elseif not want_side and side.focused then hl.plugin.hymission.tile_focus("right") end
  end
  hl.dispatch(hl.dsp.focus({ workspace = ws_selector(name) }))
end
-- A new sidebar workspace: the lowest free "sidebar:N".
function regions.new_sidebar()
  local used = {}
  for _, w in ipairs(hl.get_workspaces()) do used[w.name] = true end
  local n = 1
  while used[regions.sidebar_name(n)] do n = n + 1 end
  regions.show(regions.sidebar_name(n))
end
for i = 1, 10 do
  local key = "code:" .. tostring(i + 9)
  local n = tostring(i)
  bind(key, function()
    hl.dispatch(hl.dsp.focus({ workspace = ws_selector(region_ws(n)) }))
  end, "Switch to workspace " .. n)
  -- Follow opens the target in the focused tile, i.e. the same region.
  bind("SHIFT + " .. key, function()
    hl.dispatch(hl.dsp.window.move({ workspace = ws_selector(region_ws(n)) }))
  end, "Move window to workspace " .. n)
  bind("SHIFT + ALT + " .. key, function()
    hl.dispatch(hl.dsp.window.move({ workspace = ws_selector(region_ws(n)), follow = false }))
  end, "Move window silently to workspace " .. n)
end
bind("S", hl.dsp.workspace.toggle_special("scratchpad"), "Toggle scratchpad")
bind("ALT + S", hl.dsp.window.move({ workspace = "special:scratchpad", follow = false }), "Move window to scratchpad")
bind("TAB", hl.dsp.focus({ workspace = "e+1" }), "Next workspace")
bind("SHIFT + TAB", hl.dsp.focus({ workspace = "e-1" }))
bind("Page_Up", hl.dsp.focus({ workspace = "e-1" }))
bind("Page_Down", hl.dsp.focus({ workspace = "e+1" }))
bind("CTRL + TAB", hl.dsp.focus({ workspace = "previous" }), "Former workspace")
bind("mouse_down", hl.dsp.focus({ workspace = "e+1" }))
bind("mouse_up", hl.dsp.focus({ workspace = "e-1" }))

-- ALT+TAB: two-window flip that follows the last-focused window across
-- workspaces (cyclenext is current-workspace-only, so it can't). Focusing by
-- address is what crosses workspaces (same trick as consume_or_expel above).
-- This is a current<->last toggle, not a full MRU cycle through 3+ windows —
-- for that we'd need a plugin (hycov). SHIFT is the same flip (only two
-- windows are involved, so there's no distinct reverse).
local function focus_last_window()
  local last = hl.get_last_window()
  if not last then return end
  hl.dispatch(hl.dsp.focus({ window = "address:" .. last.address }))
  hl.dispatch(hl.dsp.window.bring_to_top())
end
hl.bind("ALT + TAB", focus_last_window)
hl.bind("ALT + SHIFT + TAB", focus_last_window)
hl.bind("CTRL + ALT + TAB", hl.dsp.focus({ monitor = "+1" }))
hl.bind("CTRL + ALT + SHIFT + TAB", hl.dsp.focus({ monitor = "-1" }))

-- CTRL+ALT+P: fuzzel-based `pass` picker, copies to clipboard (see the script).
-- Raw hl.bind (no SUPER), same form as the CTRL+ALT+TAB binds above. No `host`
-- prefix: the script scrubs nixGL's env itself before calling host pass/gpg.
hl.bind("CTRL + ALT + P", hl.dsp.exec_cmd(home .. "/.local/bin/passmenu-fuzzel"))

-- Print: Quickshell region/window selector (~/src/shot-ui via ~/.local/bin/shot).
-- Needs grim/jq/hyprctl on PATH; stops an in-progress recording if one is running.
hl.bind("Print", hl.dsp.exec_cmd(home .. "/.local/bin/shot"))
-- SUPER+A / SHIFT+Print: presentation annotations (shot-ui/annotate.qml). First press starts it in
-- draw mode; later presses flip draw <-> click-through, keeping the ink. Esc in draw mode closes it.
bind("A", hl.dsp.exec_cmd(home .. "/.local/bin/annotate"), "Presentation annotations")
hl.bind("SHIFT + Print", hl.dsp.exec_cmd(home .. "/.local/bin/annotate"))

-- SUPER+SHIFT+N: daily-note scratchpad (~/Documents/personal/hypr-daily-note).
-- Floating centered pane; the script launches it with class `daily-note`.
hl.window_rule({
  name  = "daily-note",
  match = { class = "^(daily-note)$" },
  float = true,
  center = true,
  size  = { "(monitor_w*0.3)", "(monitor_h*0.6)" },
  -- kitty asks to be maximized on map, which would override the size above.
  suppress_event = "maximize fullscreen",
})
bind("SHIFT + N", hl.dsp.exec_cmd(home .. "/.local/bin/,hyprland-daily-note"))

-- Resize (code:20 = minus, code:21 = equal)
for mod, step in pairs({ [""] = 100, ["ALT + "] = 25, ["CTRL + "] = 300 }) do
  local function d(text) return mod == "" and text or nil end -- hints show the 100px step
  bind(mod .. "code:20", hl.dsp.window.resize({ x = -step, y = 0, relative = true }), d("Window narrower"))
  bind(mod .. "code:21", hl.dsp.window.resize({ x = step, y = 0, relative = true }), d("Window wider"))
  bind(mod .. "SHIFT + code:20", hl.dsp.window.resize({ x = 0, y = -step, relative = true }), d("Window shorter"))
  bind(mod .. "SHIFT + code:21", hl.dsp.window.resize({ x = 0, y = step, relative = true }), d("Window taller"))
end
bind("mouse:272", hl.dsp.window.drag(), { mouse = true, description = "Move window" })
bind("mouse:273", hl.dsp.window.resize(), { mouse = true, description = "Resize window" })

-- Groups
bind("G", hl.dsp.group.toggle(), "Toggle window grouping")
bind("ALT + G", hl.dsp.window.move({ out_of_group = true }), "Move active window out of group")
bind("ALT + TAB", hl.dsp.group.next(), "Next window in group")
bind("ALT + SHIFT + TAB", hl.dsp.group.prev(), "Previous window in group")
bind("Page_Up", hl.dsp.group.prev()) -- OmniWM-style: cycle windows in the group
bind("Page_Down", hl.dsp.group.next())
bind("CTRL + LEFT", hl.dsp.group.prev())
bind("CTRL + RIGHT", hl.dsp.group.next())
-- (Omarchy's SUPER+ALT+1..5 "switch to group window N" dropped: SUPER+ALT+N
-- is our gTile muscle memory from GNOME, see center_focused below.)

-- gTile-style Super+Alt+1/2/3 (GNOME's gTile presets, dconf
-- /org/gnome/shell/extensions/gtile/resize1..3): each window lives in a left,
-- centre or right column; the keys move only the focused window there and the
-- other windows keep their column. Implemented as a custom Lua layout
-- ("lua:gtile") so the column of every window is explicit state, which the
-- built-in master layout can't express (it has a single master + one stack).
--   1: focused → centre (the previous centre window takes its old column);
--      pressing again cycles the centre width through centre_widths
--   2 / 3: focused → bottom of the left / right column
-- Geometry: with a centre window it stays centred and the sides split the
-- rest (an empty side stays empty, like gTile); without one, the sides share
-- the whole width. Windows within a column stack vertically.
-- Known ceilings: state lives in Lua, so `hyprctl reload` (config save, lid
-- toggle) resets it and puts workspaces back on dwindle; gTile's 25%→75%
-- side-width cycle isn't ported.
local centre_widths = { 0.55, 0.75 }
local gtile = {} -- workspace id -> { col = { [id] = "l"|"c"|"r" }, order = { ids }, width = idx }

local function wid(target) return target.window and tostring(target.window.stable_id) end

local function gtile_state(ctx)
  local first = ctx.targets[1]
  local ws = first and first.window and first.window.workspace
  local key = ws and ws.id or 0
  gtile[key] = gtile[key] or { col = {}, order = {}, width = 1 }
  local st = gtile[key]

  -- Drop windows that left, then place new ones: centre if free, else the
  -- side with fewer windows.
  local present = {}
  for _, t in ipairs(ctx.targets) do
    local id = wid(t)
    if id then present[id] = t end
  end
  local order = {}
  for _, id in ipairs(st.order) do
    if present[id] then order[#order + 1] = id else st.col[id] = nil end
  end
  st.order = order
  for _, t in ipairs(ctx.targets) do
    local id = wid(t)
    if id and not st.col[id] then
      local n = { l = 0, c = 0, r = 0 }
      for _, c in pairs(st.col) do n[c] = n[c] + 1 end
      st.col[id] = (n.c == 0 and "c") or (n.l <= n.r and "l") or "r"
      st.order[#st.order + 1] = id
    end
  end
  return st, present
end

-- Stack targets top-to-bottom in `area` using only ctx:split.
local function stack(ctx, targets, area)
  for i, t in ipairs(targets) do
    local left = #targets - i + 1
    if left == 1 then
      t:place(area)
    else
      t:place(ctx:split(area, "top", 1 / left))
      area = ctx:split(area, "bottom", 1 - 1 / left)
    end
  end
end

hl.layout.register("gtile", {
  recalculate = function(ctx)
    if #ctx.targets == 0 then return end
    local st, present = gtile_state(ctx)
    local cols = { l = {}, c = {}, r = {} }
    for _, id in ipairs(st.order) do
      local list = cols[st.col[id]]
      list[#list + 1] = present[id]
    end
    -- Targets without a window (shouldn't happen) go left.
    for _, t in ipairs(ctx.targets) do
      if not wid(t) then cols.l[#cols.l + 1] = t end
    end

    local area = ctx.area
    if #cols.c > 0 then
      local w = centre_widths[st.width]
      local side = (1 - w) / 2
      local rest = ctx:split(area, "right", 1 - side)
      stack(ctx, cols.l, ctx:split(area, "left", side))
      stack(ctx, cols.c, ctx:split(rest, "left", w / (1 - side)))
      stack(ctx, cols.r, ctx:split(rest, "right", side / (1 - side)))
    elseif #cols.l > 0 and #cols.r > 0 then
      stack(ctx, cols.l, ctx:split(area, "left", 0.5))
      stack(ctx, cols.r, ctx:split(area, "right", 0.5))
    else
      stack(ctx, #cols.l > 0 and cols.l or cols.r, area)
    end
  end,

  layout_msg = function(ctx, msg)
    local dest = msg:match("^put ([lcr])$")
    if not dest then return "gtile: expected put l|c|r" end
    local st = gtile_state(ctx)
    local active
    for _, t in ipairs(ctx.targets) do
      if t.window and t.window.active then active = wid(t) end
    end
    if not active then return true end
    local from = st.col[active]

    if dest == "c" and from == "c" then
      st.width = st.width % #centre_widths + 1
    elseif dest == "c" then
      -- Swap with the current centre window(s), which take its old slot.
      for id, c in pairs(st.col) do
        if c == "c" then st.col[id] = from end
      end
      st.col[active] = "c"
      st.width = 1
    elseif from ~= dest then
      st.col[active] = dest
      -- Move to the bottom of the destination column.
      for i, id in ipairs(st.order) do
        if id == active then table.remove(st.order, i) break end
      end
      st.order[#st.order + 1] = active
    end
    return true
  end,
})

local function gtile_put(dest)
  return function()
    local ws, win = hl.get_active_workspace(), hl.get_active_window()
    if not ws or not win then return end
    local msg = hl.dsp.layout("put " .. dest)
    -- Re-tiling a floating window and switching layout both land on the next
    -- frame; layout messages sent before that are dropped, so defer them.
    local deferred = false
    if win.floating then
      hl.dispatch(hl.dsp.window.float({ action = "toggle" }))
      deferred = true
    end
    if ws.tiled_layout ~= "lua:gtile" then
      hl.workspace_rule({ workspace = tostring(ws.id), layout = "lua:gtile" })
      deferred = true
    end
    if deferred then
      hl.timer(function() hl.dispatch(msg) end, { timeout = 50, type = "oneshot" })
    else
      hl.dispatch(msg)
    end
  end
end

bind("ALT + code:10", gtile_put("c"), "gTile centre") -- code:10 = 1
bind("ALT + code:11", gtile_put("l"), "gTile left")
bind("ALT + code:12", gtile_put("r"), "gTile right")

-- Super+Alt+4: gTile's resize4 (8x6 grid, 3:1 6:4) — float the focused window
-- in the centre half, top two-thirds. A fixed, predictable size is handy for
-- screen sharing a single window. Super+Alt+1/2/3 re-tiles it.
-- Known ceiling: ignores rotated monitors; gap hardcoded to general.gaps_out.
bind("ALT + code:13", function()
  local win, m = hl.get_active_window(), hl.get_active_monitor()
  if not win or not m then return end
  if not win.floating then hl.dispatch(hl.dsp.window.float({ action = "toggle" })) end
  local gap, r = 10, m.reserved
  local w = m.size.width / m.scale - r.left - r.right - 2 * gap
  local h = m.size.height / m.scale - r.top - r.bottom - 2 * gap
  local x0, y0 = m.position.x + r.left + gap, m.position.y + r.top + gap
  -- A grouped window's tab bar is drawn *above* its geometry; keep the tabs
  -- inside the cell too (same formula as Hyprland's groupbar
  -- getPositioningInfo). Note window screen shares never include the tabs:
  -- they're compositor decorations, not part of the app's surface.
  local bar = 0
  if win.group then
    local function opt(k)
      local ok, v = pcall(hl.get_config, "group.groupbar." .. k)
      if type(v) == "boolean" then return v and 1 or 0 end
      return ok and tonumber(v) or 0
    end
    bar = opt("gaps_out") * (1 + opt("keep_upper_gap")) + opt("indicator_height") + opt("indicator_gap") + opt("height")
  end
  local cell_h = h * 4 / 6
  hl.dispatch(hl.dsp.window.resize({ x = math.floor(w * 4 / 8), y = math.floor(cell_h - bar), relative = false }))
  hl.dispatch(hl.dsp.window.move({ x = math.floor(x0 + w * 2 / 8), y = math.floor(y0 + bar), relative = false }))
end)
-- Super+Alt+L: toggle dwindle <-> scrolling ("carousel") on this workspace,
-- ported from omarchy-hyprland-workspace-layout-toggle (Omarchy's SUPER+L,
-- moved to SUPER+ALT+L in ~/.config/hypr/bindings.lua for HJKL).
bind("ALT + L", function()
  local ws = hl.get_active_workspace()
  if not ws then return end
  local layout = ws.tiled_layout == "dwindle" and "scrolling" or "dwindle"
  hl.workspace_rule({ workspace = tostring(ws.id), layout = layout })
end, "Toggle workspace layout")
-- Super+Alt+0: back to the default dwindle layout on this workspace. The
-- gtile columns are kept, so Super+Alt+1/2/3 later resumes the same columns.
bind("ALT + code:19", function()
  local ws = hl.get_active_workspace()
  if ws then hl.workspace_rule({ workspace = tostring(ws.id), layout = "dwindle" }) end
end, "Dwindle layout")

-- Our own scripts from ~/.local/bin (plain hyprctl + jq, no Omarchy deps)
bind("M", run(home .. "/.local/bin/,hyprland-toggle-center-master"), "Toggle centered master layout")
bind("ALT + M", run(home .. "/.local/bin/,hyprland-toggle-master-width"))
bind("ALT + P", run(home .. "/.local/bin/,hyprland-snap-pip"))

-- Media keys
local function media(key, cmd, opts) hl.bind(key, run(cmd), opts) end
media("XF86AudioRaiseVolume", "wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+", { locked = true, repeating = true })
media("XF86AudioLowerVolume", "wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-", { locked = true, repeating = true })
media("XF86AudioMute", "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle", { locked = true })
media("XF86AudioMicMute", "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle", { locked = true })

-- Lid open/close → toggle the laptop panel directly off the switch *event*,
-- not by re-running the startup rule. That rule polls
-- /proc/acpi/button/lid/*/state, which on this machine stays stuck at
-- "closed" after a missed ACPI open-event — so a `hyprctl reload` on lid-open
-- would re-read "closed" and disable eDP-1 again (the "black session"
-- lingering on the external monitor). The switch:on/off events carry the
-- transition itself, so they never consult that stale file.
--
-- switch:on = lid closed, switch:off = lid open. Close always records the lid
-- marker, but only kills the panel when docked (external DP/HDMI connected);
-- undocked, logind suspends anyway and we must not disable the only screen
-- (monitor.added above turns it off if you dock later). On open we always
-- bring it back. The disable condition is re-checked live at event time via a shell
-- guard, so unplugging the external while closed still does the right thing.
-- grep -x (whole line): plain `grep connected` also matches "disconnected",
-- which turned the panel off on every undocked lid close.
-- Known ceiling: panel name + DP/HDMI glob hardcoded, matching the startup rule.
hl.bind("switch:on:Lid Switch", hl.dsp.exec_cmd(
  "sh -c 'touch \"$XDG_RUNTIME_DIR/hypr-nix-lid-closed\"; "
  .. "grep -qx connected /sys/class/drm/card*-DP-*/status "
  .. "/sys/class/drm/card*-HDMI-*/status "
  .. "&& hyprctl eval \"hl.monitor({ output = \\\"eDP-1\\\", disabled = true })\"'"
), { locked = true })
hl.bind("switch:off:Lid Switch", hl.dsp.exec_cmd(
  "rm -f \"$XDG_RUNTIME_DIR/hypr-nix-lid-closed\"; hyprctl eval 'hl.monitor({ output = \"eDP-1\", mode = \"preferred\", "
  .. "position = \"auto\", scale = 1.5, disabled = false })'"
), { locked = true })

-- Tiling hints: hold SUPER and, after showDelay (TilingHints.qml), the overlay
-- draws the keys that act on each window around its frame (adapted from
-- github.com/AledLewis/omarchy-tiling-hints). It reads the described `bind`s
-- above from this file, rewritten on every config load. Non-consuming and
-- ignore_mods, so every SUPER chord and SUPER+drag keeps working.
-- `transparent` matters for the release bind: releasing H after SUPER+H makes
-- Hyprland (0.57 keybinds/Manager.cpp shadowBinds) mark every bind that still
-- matches a held key as shadowed, which included this Super_L release bind, so
-- the overlay stayed up after any chord. Transparent binds are never shadowed.
do
  local f = io.open((os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hypr-keybindings.txt", "w")
  if f then f:write(table.concat(keymap, "\n"), "\n") f:close() end
end
local hints = home .. "/.nix-profile/bin/qs -p " .. here .. "/quickshell/shell.qml ipc call tiling-hints "
hl.bind("SUPER + Super_L", hl.dsp.exec_cmd(hints .. "start"),
  { ignore_mods = true, non_consuming = true, transparent = true })
hl.bind("SUPER + Super_L", hl.dsp.exec_cmd(hints .. "stop"),
  { ignore_mods = true, non_consuming = true, transparent = true, release = true })
