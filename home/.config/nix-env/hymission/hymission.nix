# Hymission Hyprland plugin, built against the given pkgs' hyprland (via
# mkHyprlandPlugin) so its ABI matches the Hyprland in the same profile.
# `src` is the pristine upstream tree (the flake's `hymission` input).
{ pkgs, src }:
pkgs.hyprlandPlugins.mkHyprlandPlugin {
  pluginName = "hymission";
  version = "0.13.0";
  inherit src;
  # Local patches, both upstream PR candidates:
  #  0001: tile_add({ side = "left" }) — the sidebar tile opens left of focus.
  #  0002: plugin:hymission:tile_divider_modifier = 1 — divider drag needs
  #        SUPER (left or right button), with a column-resize cursor.
  patches = [
    ./0001-tiles-tile_add-side-left-right.patch
    ./0002-tiles-optional-SUPER-gated-divider-drag-column-resiz.patch
  ];
  nativeBuildInputs = with pkgs; [ cmake pkg-config python3 ];
  buildInputs = with pkgs; [ lua glib gtk4 libadwaita gtk4-layer-shell wayland ];
  cmakeFlags = [ "-DBUILD_TESTING=OFF" ];
  doCheck = false;
  meta = { description = "Hymission"; license = pkgs.lib.licenses.gpl3Only; };
}
