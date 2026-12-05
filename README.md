# PixelsMatters

A small menu bar app to control your displays on Apple Silicon: brightness, resolution, color, main display. Nothing else.

It exists because BetterDisplay does everything, and the four settings you actually touch end up buried in submenus.

## What it does

For each connected display:

- **Brightness**. Hardware when possible (built-in panel, DDC/CI on external monitors), over the display's whole range; software dimming otherwise, down to 30%. The keyboard brightness keys work on external monitors too: they adjust the display under the pointer.
- **Resolution**, one slider from 100% (Retina 1:1) to the panel's native resolution, linear and evenly stepped. Hover or drag to see the exact size and how it renders: sharp, softened (drawn larger, then scaled down) or blurry (drawn smaller, then scaled up). The dots on the slider mark the sharp ones. The mode is applied when you let go.
- **Color**: bit depth, encoding and range of the link, HDR, refresh rate, and the reference presets of XDR panels. The color chip turns orange when the link degrades the picture (chroma subsampling, limited range) and a better mode exists.
- **Main display**, in one click.

A new color mode reverts after 15 seconds unless you keep it, so a mode the monitor can't show never leaves you with a black screen; the menu bar icon shows a clock while it waits. A mode you keep is remembered and restored when the display reconnects on the same link (cable, port, resolution), where it is known to work.

## Install

Needs an Apple Silicon Mac on macOS 26 or later, and Xcode.

```sh
make identity  # once per Mac: a local signing identity, so that macOS keeps the app's permissions across rebuilds
make install   # build, copy to /Applications, launch
```

`make run` builds and launches from `build/`, `make test` runs the tests, `make dump` prints what the app sees for each display without changing anything.

## Smooth resolutions

macOS offers only a handful of scaled modes per display. PixelsMatters can install its own list, one step every 1.5% from 100% to native, as a display override in `/Library/Displays`. It keeps the resolutions macOS ships for the display. Click **Install** under the display; the previous file is backed up to `~/Library/Application Support/PixelsMatters/Backups`.

macOS reads overrides when a display connects: reconnect the monitor, or restart for the built-in panel.

Each install asks for administrator approval, and the file stays root's. To undo it, copy a backup over the file, or delete it, with `sudo`; `make dump` prints its path.

## Good to know

- The brightness keys need Accessibility access; the app asks for it only when an external monitor needs it. Without `make identity`, the app is signed ad hoc and macOS forgets that access after each rebuild, while still showing it as granted: remove PixelsMatters from the Accessibility list (or `tccutil reset Accessibility com.evariops.pixelsmatters`), then allow it again.
- Some monitors rarely or never report their brightness over DDC (the LG UltraFine 6K answers now and then): PixelsMatters remembers the last level it set.
- In a mirror set, the mirroring display only offers its brightness: its picture is the main one's.
- Don't run BetterDisplay at the same time: both apps would fight over brightness, and BetterDisplay may rewrite the resolution overrides.
- The private APIs it relies on (SkyLight, DisplayServices, IOAVService, OSD) are loaded at runtime. If a macOS update removes one, only that feature goes away.
- The link mode calls and the brightness HUD pass raw structures, so they only run on the macOS version they were checked on (27). On another version, the color chip and the HUD stay hidden until `PrivateAPI.verifiedMajorVersions` is checked and bumped.
- Failures the menu can't show go to the system log: `log stream --predicate 'subsystem == "com.evariops.pixelsmatters"'`.

## License

MIT, see [LICENSE](LICENSE).
