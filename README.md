# PixelsMatters

A small menu bar app for the screen on Apple Silicon, in three parts:

- **Monitors**: brightness, resolution, color and main display, for each connected display.
- **Switch**: a window switcher. Where ⌘-Tab switches apps, it shows every window with its thumbnail and brings forward exactly the one you pick.
- **Capture**: screenshots. One shortcut, a few marks if you like, a drag over an area, and the image is both saved and on the clipboard.

Nothing else.

## Monitors

It exists because BetterDisplay does everything, and the four settings you actually touch end up buried in submenus. For each connected display:

- **Brightness**. Hardware when possible (built-in panel, DDC/CI on external monitors), over the display's whole range; software dimming otherwise, down to 30%. The keyboard brightness keys work on external monitors too: they adjust the display under the pointer.
- **Resolution**, one slider from 100% (Retina 1:1) to the panel's native resolution, linear and evenly stepped. Hover or drag to see the exact size and how it renders: sharp, softened (drawn larger, then scaled down) or blurry (drawn smaller, then scaled up). The dots on the slider mark the sharp ones. The mode is applied when you let go.
- **Color**: bit depth, encoding and range of the link, HDR, refresh rate, and the reference presets of XDR panels. The color chip turns orange when the link degrades the picture (chroma subsampling, limited range) and a better mode exists.
- **Main display**, in one click.

A new color mode reverts after 15 seconds unless you keep it, so a mode the monitor can't show never leaves you with a black screen; the menu bar icon shows a clock while it waits. A mode you keep is remembered and restored when the display reconnects on the same link (cable, port, resolution), where it is known to work.

## Switch

- Hold ⌥ and press Tab (the shortcut can be changed in the settings). Tab, ⇧-Tab, the arrow keys or the pointer pick a window; releasing ⌥ brings it forward. Escape cancels, a click picks, the close button on a tile closes that window.
- The last window you used comes first, however it got the focus (a click, ⌘-Tab, the Dock, Mission Control), so the first Tab lands on the previous one.
- It lists the windows on screen, on other Spaces, of hidden apps, and minimized ones you used since launch.
- While you choose, the selected window shows where it is, as if brought to the front.
- The power button in the card's corner quits every app shown, as ⌘Q would: an app with unsaved work asks first. The first click arms it (red), the second quits; it disarms after 3 seconds.
- It can replace ⌘-Tab, and be turned off in the settings.

It needs Screen Recording for the window titles and thumbnails, and Accessibility to bring the exact window forward. Thumbnails are taken when the switcher opens, and never leave the Mac.

## Capture

- Press ⇧⌘2 (the shortcut can be changed in the settings): the screen freezes, with a small toolbar under PixelsMatters' icon in the menu bar.
- Mark it up if you like: an arrow (A), a blur (B), some text (T) or a highlight (H). ⌘Z takes the last mark back.
- Then drag over the area with the selection tool (S), the one in hand at first: only then is it captured, without the toolbar. Or point at a window's edge, its title bar or another side: the window is outlined, and a click captures it, marks included; a drag from there is still a drag. Escape, a right click or the shortcut again cancels.
- The image is copied to the clipboard, ready to paste, and saved as a PNG in `~/Pictures/Captures`, or the folder chosen in the settings. Should one fail, the menu bar icon turns into a warning until the next one works.
- It keeps every pixel of the screen and its colors, and pastes at the size it had on screen.
- ⇧⌘4 stays macOS's. To use it here, first turn off macOS's own in System Settings › Keyboard › Keyboard Shortcuts › Screenshots.

Like Switch, it needs Screen Recording. The screen is read when you press the shortcut, and kept only until the capture is made or cancelled.

## Download

Needs an Apple Silicon Mac on macOS 26 or later.

Get the `.dmg` from the [latest release](../../releases/latest), open it, and drag PixelsMatters into Applications.

The app isn't notarized (that needs a paid Apple Developer account), so macOS blocks it on first launch. Clear the quarantine flag once and it opens normally from then on:

```sh
xattr -d com.apple.quarantine /Applications/PixelsMatters.app
```

To update, replace the app with the new one: every release is signed with the same certificate, so it keeps its permissions.

## Build from source

Needs Xcode as well.

```sh
make identity  # once per Mac: a local signing identity, so that macOS keeps the app's permissions across rebuilds
make install   # build, copy to /Applications, launch
```

`make run` builds and launches from `build/`, `make test` runs the tests, `make lint` runs SwiftLint, `make strings` gathers the app's strings into `Resources/Localizable.xcstrings` and lists those without French, `make dump` prints what the app sees for each display without changing anything. For the switcher, `make lab` opens it in an ordinary window with synthetic windows and an inspector, `make bench` times its hot paths, and `make test-allocations` checks they allocate nothing.

## Smooth resolutions

macOS offers only a handful of scaled modes per display. PixelsMatters can install its own list, one step every 1.5% from 100% to native, as a display override in `/Library/Displays`. It keeps the resolutions macOS ships for the display. Click **Install** under the display; the previous file is backed up to `~/Library/Application Support/PixelsMatters/Backups`.

macOS reads overrides when a display connects: reconnect the monitor, or restart for the built-in panel.

Each install asks for administrator approval, and the file stays root's. To undo it, copy a backup over the file, or delete it, with `sudo`; `/Applications/PixelsMatters.app/Contents/MacOS/PixelsMatters --dump` prints its path.

## Good to know

- PixelsMatters makes no network request: no telemetry, no update check.
- It speaks English or French, following the Mac's language.
- Switch and Capture need Screen Recording access. macOS hands it to the app only once it reopens: accept its offer to quit and reopen PixelsMatters, or use Reopen in the settings.
- The brightness keys need Accessibility access; the app asks for it only when an external monitor needs it. Built from source without `make identity`, the app is signed ad hoc and macOS forgets that access after each rebuild, while still showing it as granted: remove PixelsMatters from the Accessibility list (or `tccutil reset Accessibility com.evariops.pixelsmatters`), then allow it again.
- Some monitors rarely or never report their brightness over DDC (the LG UltraFine 6K answers now and then): PixelsMatters remembers the last level it set.
- In a mirror set, the mirroring display only offers its brightness: its picture is the main one's.
- Don't run BetterDisplay at the same time: both apps would fight over brightness, and BetterDisplay may rewrite the resolution overrides.
- The private APIs it relies on (SkyLight, DisplayServices, IOAVService, OSD) are loaded at runtime. If a macOS update removes one, only that feature goes away.
- The link mode calls and the brightness HUD pass raw structures, so they only run on the macOS version they were checked on (27). On another version, the color chip and the HUD stay hidden until `PrivateAPI.verifiedMajorVersions` is checked and bumped.
- macOS hands a Screen Recording permission only to a new process: once you allow it, it offers to quit and reopen PixelsMatters.
- Failures the menu can't show go to the system log: `log stream --predicate 'subsystem == "com.evariops.pixelsmatters"'`.

## License

MIT, see [LICENSE](LICENSE).
