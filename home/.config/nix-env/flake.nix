# Packages for the "Hyprland (Nix)" GDM session on non-NixOS machines
# (Ubuntu). Configs live in ~/.config/hypr-nix, not here.
#
#   nix profile install ~/.config/nix-env    # once
#   nix flake update                         # (in this dir) bump pins
#   nix profile upgrade '.*'                 # apply bumped pins
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nixgl.url = "github:nix-community/nixGL";
    nixgl.inputs.nixpkgs.follows = "nixpkgs";
    # Push-to-talk voice-to-text. Not in nixpkgs; upstream ships its own flake.
    # The `default` package is CPU/Whisper, wrapped so wtype/wl-clipboard/
    # libnotify are on the binary's PATH (no host installs needed). Builds from
    # source (Rust + whisper.cpp) on first install/upgrade.
    # Patched fork, branch transcript-hook: VOXTYPE_TRANSCRIPT for
    # post_output_command (+ keep typed partials on an empty Final; tests
    # skipped in the nix build). Work on it in a local clone, push, then
    # `nix flake update voxtype`. Revert to "github:peteonrails/voxtype" to go
    # back to upstream.
    voxtype.url = "github:PedDavid/voxtype/transcript-hook";
    voxtype.inputs.nixpkgs.follows = "nixpkgs";
    # Workspace tiles (sidebar / presenter regions). Source only: built by
    # ./hymission/hymission.nix against *this* nixpkgs' hyprland — a plugin must
    # match the running Hyprland's ABI, and upstream's own flake pins its own.
    # Local patches applied on top live in ./hymission/. Bump: change the tag
    # (upstream tags as v<plugin>-v<hyprland>), `nix flake update hymission`,
    # and check the patches still apply.
    hymission.url = "github:gfhdhytghd/hymission/v0.13.0-v0.57.2";
    hymission.flake = false;
  };

  outputs = { nixpkgs, nixgl, voxtype, hymission, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      # nixpkgs' libpolkit-agent hardcodes the NixOS setuid wrapper
      # (/run/wrappers/bin/polkit-agent-helper-1), absent on Ubuntu, so any
      # agent built on it (Quickshell's Polkit service, used by
      # hypr-nix/polkit/shell.qml) can't check passwords. Point it at the host's
      # setuid helper instead. hyprpolkitagent doesn't need this: it probes paths.
      # Cost: polkit + quickshell build from source (no binary cache hit).
      polkitHost = pkgs.polkit.overrideAttrs (old: {
        postPatch = old.postPatch + ''
          substituteInPlace src/polkitagent/polkitagentsession.c \
            --replace-fail '"/run/wrappers/bin/' '"/usr/lib/polkit-1/'
        '';
      });
      quickshell = pkgs.quickshell.override { polkit = polkitHost; };
      hymissionPlugin = import ./hymission/hymission.nix { inherit pkgs; src = hymission; };
      env = pkgs.buildEnv {
        name = "hyprland-env";
        paths = with pkgs; [
          hyprland
          # Wallpaper daemon; reads ~/.config/hypr-nix/hyprpaper.conf and is
          # autostarted from hyprland.lua's hyprland.start handler.
          hyprpaper
          xdg-desktop-portal-hyprland
          # xdph always reads ~/.config/hypr/xdph.conf (Omarchy's), which sets
          # this as custom_picker_binary; without it every screencast is denied.
          hyprland-preview-share-picker
          slurp # the picker's "Region" button runs it to draw the area
          quickshell
          # App enumeration + launching for the Quickshell command menu
          # (SUPER+SPACE, see hypr-nix/quickshell/shell.qml): the shell drives
          # j4 as its .desktop engine — `--dmenu 'cat >&3'` to list app names,
          # `--dmenu 'printf %s <name>'` to launch one — so QML never parses
          # .desktop files itself.
          j4-dmenu-desktop
          # Icon glyphs for the quickshell bar (VPN indicator etc.); provides
          # the "Symbols Nerd Font" family. Symbols-only keeps it to the icon
          # PUA ranges rather than patching a whole typeface.
          nerd-fonts.symbols-only
          # Full JetBrainsMono Nerd Font: the voxtype quickshell OSD hardcodes
          # font.family "JetBrainsMono Nerd Font" for its state icons (see
          # voxtype-osd/quickshell/*.qml). Kept as its own family alongside
          # symbols-only (which the bar references by name) rather than swapping,
          # so neither consumer's font.family breaks. Adding the font upstream
          # avoids editing the vendored OSD QML — nothing to reapply on resync.
          nerd-fonts.jetbrains-mono
          hyprpolkitagent # Ubuntu ships no polkit agent outside GNOME
          # Host-built apps (Ubuntu's alacritty) break under nixGL's
          # LD_LIBRARY_PATH, which Hyprland's children inherit; use Nix-built.
          # kitty (over foot) for its `kitty @ get-text` control socket, used
          # to detect when a kiro-cli agent is blocked waiting for input.
          kitty
          # Editor for the daily-note scratchpad (SUPER+SHIFT+N, see
          # ~/Documents/personal/hypr-daily-note); config via VIMINIT.
          neovim
          # Nix-built GL apps can't load the host's Mesa drivers on non-NixOS;
          # nixGLIntel wraps Hyprland so they can (Intel/Mesa only, no --impure).
          nixgl.packages.${system}.nixGLIntel
          # Voice-to-text daemon. Bound to SUPER+CTRL+X (toggle) in
          # hypr-nix/hyprland.lua; autostarted from its hyprland.start handler.
          # Runs as a plain process, not the systemd unit (that unit hardcodes
          # /usr/bin paths — see upstream flake's postInstall note).
          #
          # `onnx` variant (not `default`/whisper): CPU whisper.cpp here runs
          # ~15x realtime (42s for a 3s clip) — the bundled whisper.cpp build
          # isn't SIMD-accelerated. The ONNX engines (parakeet/cohere) are what
          # voxtype tunes for fast CPU inference. Adds onnxruntime (~264M store,
          # from cache — no compile) and a larger model (parakeet int8 ~0.6G),
          # so higher RAM at runtime than whisper base.en. Engine + model picked
          # in ~/.config/voxtype/config.toml.
          voxtype.packages.${system}.onnx
          # voxtype captures via ALSA, but links Nix's alsa-lib, which looks for
          # its PCM plugins in the Nix store — not the host's /usr/lib. Without
          # the PipeWire ALSA plugin on a Nix path, opening the "default" device
          # fails ("Cannot open libasound_module_pcm_pipewire.so" → snd_pcm_open
          # error 6). Pulling pipewire into the profile puts that plugin at
          # ~/.nix-profile/lib/alsa-lib/, which ALSA_PLUGIN_DIR points at (set in
          # hypr-nix/hyprland.lua). Not the host daemon — just the plugin .so.
          pipewire
          # Screen recorder used by shot-ui's record button (~/src/shot-ui);
          # `shot` stops it on the next Print press.
          wf-recorder
          # Hyprland plugin → ~/.nix-profile/lib/libhymission.so, which
          # hypr-nix/hyprland.lua loads with hl.plugin.load at login.
          hymissionPlugin
        ];
      };
    in {
      packages.${system} = {
        default = env;
        hymission = hymissionPlugin; # nix build .#hymission
      };
    };
}
