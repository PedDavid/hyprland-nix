# Third-party notices

This repo's own code is MIT-licensed (see `LICENSE`). Some files are copied
or adapted from other projects. Their licenses and notices follow.

## Omarchy (MIT)

<https://github.com/basecamp/omarchy>

- `home/.config/hypr-nix/polkit/shell.qml`: a trimmed copy of Omarchy 4's
  `shell/plugins/polkit/PolkitAgent.qml` (v4.0.0).
- `home/.config/hypr-nix/hyprland.lua`: look-and-feel and keybindings ported
  from Omarchy's `default/hypr/looknfeel.lua`, `bindings/tiling-v2.lua`,
  `utilities.lua` and `omarchy-hyprland-workspace-layout-toggle`.

```
Copyright (c) David Heinemeier Hansson

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## voxtype (MIT)

<https://github.com/peteonrails/voxtype>

- `home/.config/hypr-nix/voxtype-osd/quickshell/`: voxtype's Quickshell OSD,
  vendored.

```
MIT License

Copyright (c) 2025 Peter Jackson

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## omarchy-tiling-hints (MIT)

<https://github.com/AledLewis/omarchy-tiling-hints>

- `home/.config/hypr-nix/quickshell/TilingHintsModel.js`: copied (unchanged
  apart from its header).
- `home/.config/hypr-nix/quickshell/TilingHints.qml`: adapted from
  `Service.qml` @ d95018c.

```
MIT License

Copyright (c) 2026 AledLewis

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Hymission (GPL-3.0-only)

<https://github.com/gfhdhytghd/hymission>

- `home/.config/nix-env/hymission/*.patch`: changes to Hymission's source,
  so they're under Hymission's license (GPL-3.0-only), not MIT. The plugin
  itself is fetched and built from upstream at install time, not stored here.
  Full text: <https://www.gnu.org/licenses/gpl-3.0.txt>.

## Brand logos (not included)

The bar shows the Claude, Kiro and Google Chat logos for those apps' windows.
None of them are in this repo. `install.sh` downloads them to
`~/.local/share/hyprland-nix/icons/`: Claude and Google Chat from
[Simple Icons](https://simpleicons.org) (CC0), Kiro from kiro.dev.
Claude is a trademark of Anthropic, Google Chat of Google, and Kiro of
Amazon. They're used only to label those apps' windows.
