# <img src="Terrazzo/Assets.xcassets/AppIcon.appiconset/icon_256.png" alt="" width="96" height="96" align="center"> Terrazzo

A tiling window manager for macOS. Windows take a place when they open, the rest fill the space when one closes, and extra windows stack in the tile you're using. There's a menu-bar panel and a Settings window, and everything is also a plain file in `~/.config/terrazzo/`.

**Website:** [terrazzo-mac.vercel.app](https://terrazzo-mac.vercel.app), with a live demo of how windows are arranged.

![Four windows tiled by Terrazzo on an ultrawide screen: two tall columns on the left and two stacked tiles on the right](Design/screenshot-tiled.png)

Its numbered workspaces and command line are inspired by [AeroSpace](https://github.com/nikitabobko/AeroSpace), but it is an independent project, not affiliated with it.

## Requirements

- macOS 15 or later
- Accessibility access, granted in System Settings → Privacy & Security → Accessibility
- Screen Recording access, optional: only the Overview's window pictures use it. Without it, the Overview shows each window's app icon and title
- Xcode, to build it

The app isn't sandboxed, because controlling other apps' windows doesn't work in the sandbox. Releases are notarized. It saves no window titles or pictures: with Screen Recording allowed, the Overview takes pictures of windows while it is open and keeps them in memory only until it closes. Its only network connection is to look for updates, which happens when you choose **Check for Updates…** or turn on automatic checks in Settings → About; automatic checks start off.

## Install

```sh
brew install --cask juancasanueva/tap/terrazzo
```

Or download the latest zip from [Releases](https://github.com/juancasanueva/SWIFTUI_Terrazzo/releases/latest). Releases are Apple silicon only. See [RELEASING.md](RELEASING.md) for how a version is published.

## Build and run

Open `Terrazzo.xcodeproj` in Xcode and run the `Terrazzo` scheme, or from a terminal:

```sh
xcodebuild build -scheme Terrazzo -configuration Release -destination 'platform=macOS' -derivedDataPath build/DerivedData
open build/DerivedData/Build/Products/Release/Terrazzo.app
```

The project is signed with its author's team. To build it yourself, set your own team under Signing & Capabilities, or change `DEVELOPMENT_TEAM` in `Terrazzo.xcodeproj/project.pbxproj`.

On first launch a short tour asks for Accessibility access. Nothing moves until its last step, **Tidy My Workspace**.

## Shortcuts

Every shortcut can be changed or turned off in Settings → Keyboard, or in `shortcuts.json`.

| Keys | Action |
| --- | --- |
| ⌃ ←→↑↓ | Focus the window in that direction, or the next monitor |
| ⌃⇧ ←→↑↓ | Swap with the neighbor, or move to the next monitor. In the Scrolling layout, ← → move the whole column |
| ⌃⌥ ←→↑↓ | Resize: move the window's edge that way. In the Scrolling layout, ← → move the window into the column on that side, below its windows, or out of its own column. In the Dwindle layout the edge moves the nearest split on that side |
| ⌃⌥0 | Reset sizes on this screen |
| ⌃ 1–9 | Switch to that workspace |
| ⌃⇧ 1–9 | Move the active window to that workspace, and follow it there |
| ⌃⌥S | Show or hide the scratchpad |
| ⌃⇧S | Move the active window to the scratchpad, or back to the workspace |
| ⌃N ⌃⇧N | Next / previous window in this stack |
| ⌃⇥ ⌃⇧⇥ | Tab View: every window, by screen. Hold ⌃, then release to switch |
| ⌃⌥O | Overview: every workspace of every screen, with its windows in place. Type to filter, arrows or ⇥ to pick, ↩ or click to go there, ⌘W to close the picked window, ⎋ to leave |
| ⌃⌥] ⌃⌥[ | Activate the next / previous window on this screen |
| ⌃⌥↩ | Make the active window primary |
| ⌃⌥T | Float the active window, or tile it again |
| ⌃⌥⇧F | Always float this app |
| ⌃⌥F | Focus mode: fill the screen, or put it back |
| ⌃⌥D | No peek mode: fade everything but the active window |
| ⌃⌥P | Clean Space: put the active window on a plain background |
| ⌃⌥R | Retile |
| ⌃⌥L | Switch this screen to the next layout: Grid, Columns, Rows, Side, Scrolling, Dwindle |
| ⌃⌥⌘1–5 | Number of windows on this screen |
| ⌃⌥W | Scrolling layout: change the column width: 1/3, 1/2, 2/3 |
| ⌃⌥M | Scrolling layout: make the column full width, or put it back |
| ⌃⌥J | Dwindle layout: turn the split holding the active window side by side, or one above the other |
| ⌃⌥X | Dwindle layout: swap the two sides of the split holding the active window |

The Scrolling and Dwindle layouts' keys are taken only while a workspace on screen uses that layout; the rest of the time they reach your apps.

Shortcuts follow a key's physical position, and they apply in every app while Terrazzo runs.

**Conflicts to expect:**

- macOS uses ⌃ + arrows for Mission Control and for switching Spaces, and takes them first. Turn those off in System Settings → Keyboard → Keyboard Shortcuts → Mission Control.
- ⌃⇥ is how browsers and many apps switch tabs.
- ⌃N moves the cursor down a line in shells and Mac text fields.

### Mouse

| Action | Result |
| --- | --- |
| ⌘-drag a window onto another | Swap them |
| ⌥⌘-drag a window onto a tile | Add it to that stack |
| Drag a window to another screen | Move it there, if there's room |
| Drag a shared edge | Resize both sides |
| Drag the white handle between two windows | Resize both sides. It stands out when the pointer is on it |
| Click a bar above a stacked window | Show that window |
| Rest the pointer on the bar | Open quick actions and window icons |

## How it works

- **Layouts:** Grid, Columns, Rows, Side, Scrolling and Dwindle, with variations for ultrawide and vertical monitors. Each screen keeps its own layout, window count and sizes.
- **Scrolling:** windows sit in columns on a strip that can be wider than the screen, with no window limit. A window alone on the workspace fills the screen; with more, each new window opens in a column after the one you're in, as wide as *Default scrolling column width*: half the screen, or set it to a third or two-thirds to fit more, or to the whole screen to see one window at a time. A workspace can choose its own with the 1/3, 1/2, 2/3 and 1 buttons that take the place of the window counts in its layout choices, in the menu bar panel and in Settings. ⌃⌥W and ⌃⌥M still change each column's width from there. Focusing a column off screen moves the view just enough to show it whole; columns that don't fit wait parked in a screen corner, like other workspaces' windows. A small bar at each side of the screen with columns waiting shows how many; click it to scroll one column that way. Set *Scrolling columns off screen* to *Peek at the edge* to see the edge of the nearest waiting column instead, in a strip at that side of the screen as wide as *Peek width*; click it to scroll there. A side that touches another monitor keeps the bar, so the column can't spill onto that monitor. Scrolling slides the windows to their new place, and columns coming in or going off slide across edges with no monitor beside them; turn this off with *Animate scrolling*, and it is off while macOS's Reduce Motion is on. A column can hold several windows one above the other. Which windows share a column, and column widths, aren't kept when Terrazzo restarts.
- **Dwindle:** each new window takes half of the active window's tile, side by side when the tile is wider than tall and one above the other otherwise, so windows spiral inward as they open, with no window limit. Closing a window gives its space to the window or windows it split from. Turn the split holding the active window the other way, or swap its two sides, with the Dwindle keys. Splits start even; drag the bar between two windows, or use the resize keys, to move the nearest split, and *Reset sizes* evens them again. Switching a screen to Dwindle lays its windows out as if they had opened in order. How windows split, and their sizes, aren't kept when Terrazzo restarts.
- **Overview:** ⌃⌥O covers each screen with its workspaces, top to bottom: the one showing and every one holding windows, each a small copy of the screen with its windows where the layout puts them. Columns of the Scrolling layout waiting off screen continue beside it. Minimized windows sit in a row under their workspace. Windows show live pictures when Terrazzo may record the screen, and their app icon and title otherwise; the first time it opens, macOS asks for Screen Recording. Typing dims the windows whose title and app don't match; arrows move to the nearest window, ⇥ and ⇧⇥ go through the matching ones in order. ↩ or a click goes to that workspace and focuses the window, ⌘W closes the picked window and keeps the Overview open, and ⎋, ⌃⌥O or a click on the background leaves it.
- **Stacks:** when a screen is full, a new window stacks on the tile you're working in. Focus a window first to choose which tile, or set "When a screen is full" to float new windows instead.
- **Minimum sizes:** an app that refuses to shrink has its minimum learned, and split lines move to make room. If it still doesn't fit, it stacks or floats. Settings → Apps lists these and can forget them.
- **Excluded apps:** untick the app's switch in the menu-bar panel to leave its windows where you put them.
- **Pointer:** the pointer follows focus to the window or monitor you moved to, unless it's already there. Both rules can be turned off.
- **Restarts:** restarting Terrazzo puts windows back in their tiles, stacks and workspaces. macOS gives a window a new number when it's reopened, so this doesn't cover quitting those apps or restarting the Mac.

### Workspaces

There are nine numbered workspaces, separate from macOS Spaces. Each monitor shows one, and the others keep their windows parked in a screen corner, where macOS leaves a small sliver visible. Parked windows come back when Terrazzo quits or is paused. A new window from the app you're using, like one opened with ⌘N, or from an app you just launched, from the Dock, Spotlight or a launcher, joins the workspace you're on, even when the app opens it on another monitor. Windows an app opens in the background stay where the app puts them. Floating windows and excluded apps stay visible on every workspace. Windows keep their workspace number when a monitor is unplugged: those on a workspace the remaining monitors aren't showing stay parked until you go to that number.

### Scratchpad

The scratchpad keeps a few windows, like a terminal or your notes, one key away from any workspace. ⌃⇧S sends the active window to it and leaves you where you are. ⌃⌥S shows it over the workspace on the screen you're using, with the rest blurred and its name below it, and hides it again, giving focus back to the window you were in.

- Tiled windows are tiled in it, with its own layout and window count: the layout, resize and focus keys work inside it. Floating windows, excluded apps and windows that can't be resized float in it, at their own size and where you leave them.
- Clicking or focusing a window outside it hides it, because macOS doesn't let an app keep other apps' windows on top. Dialogs of its own apps don't hide it.
- ⌃⇧S on one of its windows takes that window back to the workspace. Dragging a tiled one out does too.
- A window you open while in it joins it. Minimizing one of its windows, or hiding its app, while it shows takes the window out.
- Picking one of its windows with ⌘⇥, Tab View or the Overview shows it.
- There is one for all your screens. If you use several macOS Spaces, each keeps the windows sent to it from there.

## Configuration

Settings are plain JSON in `~/.config/terrazzo/`, or `$XDG_CONFIG_HOME/terrazzo/`. Edits apply within a moment, and keys you leave out take their default. If a file can't be parsed, Terrazzo keeps its last good values, tells you which file has the error, and won't overwrite it until you fix it.

| File | Holds |
| --- | --- |
| `settings.json` | Layout, spacing, appearance and behavior |
| `shortcuts.json` | The shortcuts you changed |
| `apps.json` | Apps that are never tiled, and learned minimum sizes |
| `screens.json` | Layout, window count, scrolling column width and sizes per screen and workspace. They survive unplugging and replugging a monitor |
| `layout.json` | Where windows are, written by the app. Window numbers and app identifiers |
| `run/state.json` | Workspaces for the command line, written by the app. Numbers, monitor positions and app names |

### `settings.json`

```json
{
  "layout": "side",
  "windowsPerScreen": 4,
  "mainSize": "twoThirds",
  "gap": 12,
  "resizeStep": 2,
  "whenFull": "floatInMiddle",
  "movingIntoFull": "stackOnTop",
  "highlight": { "style": "activeBorder", "color": "#FF9500", "width": 3, "cornerRadius": 16 },
  "stackBar": { "color": "#3B82F6", "hoverDelay": 2.5 },
  "movePointer": { "onWindowFocus": true, "onMonitorChange": true },
  "noPeek": { "dim": 50, "blur": true },
  "workspaceDisplays": { "1": "@builtin", "2": "LG", "7": ["Odyssey", "@external"] },
  "screenEdges": { "top": 50, "left": 0, "bottom": 0, "right": 0 },
  "automaticUpdateChecks": false,
  "onWorkspaceChange": ["/opt/homebrew/bin/sketchybar", "--trigger", "terrazzo_workspace_change", "FOCUSED_WORKSPACE={workspace}"]
}
```

| Key | Meaning |
| --- | --- |
| `layout` | Default layout for workspaces that haven't chosen one: `grid`, `columns`, `rows`, `side`, `scrolling` or `dwindle`. Unset means Grid, or Rows on vertical monitors. Choose a workspace's own layout in the menu-bar panel or in Settings → Layout → Workspaces |
| `windowsPerScreen` | Default number of tiles for workspaces that haven't chosen one, 1 to 5. Choose a workspace's own number in the menu-bar panel or in Settings → Layout → Workspaces |
| `mainSize` | `half`, `sixty` or `twoThirds` |
| `gap` | Space between windows, in points |
| `resizeStep` | Percent of the screen moved by one resize press, 0.5 to 25 |
| `whenFull` | `stack` or `floatInMiddle` |
| `movingIntoFull` | `swap` or `stackOnTop` |
| `scrollingColumnWidth` | How wide a new Scrolling-layout column starts: `third`, `half`, `twoThirds` or `full`. `half` by default |
| `columnsOffScreen` | How the Scrolling layout shows columns off screen: `markers`, a bar with how many wait at that side, or `peek`, the edge of the nearest one. Sides that touch another monitor always use the bar |
| `animateScrolling` | Scrolling-layout windows slide to their new place instead of jumping. On by default; off while Reduce Motion is on |
| `peekWidth` | How much of a waiting column shows at a peeking edge, in points, 8 to 200. 40 by default |
| `highlight.style` | `none`, `activeBorder`, `allBorders` or `glow` |
| `highlight.cornerRadius` | Corner radius of the windows being outlined. Standard windows measure about 16 |
| `stackBar.hoverDelay` | Seconds resting on a bar before the panel opens, 0 to 10 |
| `followMovedWindow` | Moving a window to another workspace also goes there, with that window focused. On by default |
| `workspaceDisplays` | Workspace number to the monitor it shows on: part of a monitor's name, `@builtin` for the Mac's own screen or `@external` for any other monitor. A list such as `["Odyssey", "@external"]` uses the first one that is connected, so the same file works with different monitors. With several external monitors, `@external` prefers one that no workspace names, then the leftmost. A workspace set to the built-in screen's full name is rewritten as `@builtin` when the file loads. Versions up to 1.0.13 can't read a list and keep their last good settings. Also in Settings → Displays |
| `screenEdges` | Space to keep clear on every screen, for bars from other apps. `screenEdgesByDisplay` does it for one display, by its UUID |
| `onWorkspaceChange` | A program and arguments to run when workspaces change. It runs without a shell, and `{workspace}` becomes the current number |

The rest of the settings are in `Terrazzo/Domain/AppSettings.swift`.

### `shortcuts.json`

Keys are `ctrl`, `opt`, `shift` and `cmd` joined with `+`, and `off` disables a shortcut. Action names are the cases of `ShortcutAction` in `Terrazzo/Domain/Shortcuts.swift`.

```json
{ "prefix": "ctrl+opt", "bindings": { "retile": "ctrl+opt+y", "noPeek": "off", "tabView": "cmd+e" } }
```

`prefix` applies to the shortcuts that start with ⌃⌥ in the table above, other than resizing, keeping their own Shift. It can be `ctrl+opt`, `opt+cmd` or `ctrl+shift`. Shortcuts you set yourself don't change with it.

## Command line

The app's binary answers questions and takes commands, so bars such as [SketchyBar](https://github.com/FelixKratz/SketchyBar) can show workspaces. Arguments match AeroSpace's where they overlap, so scripts written for it only need to call a different program.

```sh
TERRAZZO=build/DerivedData/Build/Products/Release/Terrazzo.app/Contents/MacOS/Terrazzo

$TERRAZZO list-workspaces --all
$TERRAZZO list-workspaces --focused
$TERRAZZO list-workspaces --monitor all --format '%{workspace} %{monitor-appkit-nsscreen-screens-id}'
$TERRAZZO list-windows --workspace 3 --format '%{app-name}'
$TERRAZZO workspace 3
$TERRAZZO --help
$TERRAZZO --version
```

Any other argument starting with `--` prints the usage and exits with status 2, without starting the app.

Monitors are numbered in Mission Control's order, the same as SketchyBar's `arrangement-id`, so `--monitor <n>` and `%{monitor-appkit-nsscreen-screens-id}` can go straight into `display=<n>`. Floating windows and excluded apps belong to no workspace, so they aren't listed. Combine this with `onWorkspaceChange` to refresh a bar when workspaces change.

### SketchyBar

The [Sketchybar](Sketchybar) folder is a complete [SketchyBar](https://github.com/FelixKratz/SketchyBar) setup built on these commands. Each workspace, 1 to 9, is a pill on the monitor that shows it, with the icons of its apps; the focused one is highlighted, a click goes there, and the pills move with their workspaces when a monitor is plugged in or out. The front app sits beside them, hidden while Terrazzo itself has focus on an empty workspace.

1. Install SketchyBar and the [sketchybar-app-font](https://github.com/kvndrsslr/sketchybar-app-font) the icons come from:

   ```sh
   brew install FelixKratz/formulae/sketchybar
   curl -L -o ~/Library/Fonts/sketchybar-app-font.ttf \
     https://github.com/kvndrsslr/sketchybar-app-font/releases/latest/download/sketchybar-app-font.ttf
   ```

2. Copy the folder, moving any SketchyBar setup you have aside first, then add the font's map of app names to icons:

   ```sh
   mv ~/.config/sketchybar ~/.config/sketchybar.backup 2>/dev/null
   cp -R Sketchybar ~/.config/sketchybar
   curl -L -o ~/.config/sketchybar/plugins/icon_map_upstream.sh \
     https://github.com/kvndrsslr/sketchybar-app-font/releases/latest/download/icon_map.sh
   ```

3. Have Terrazzo tell the bar when the workspace changes, in `~/.config/terrazzo/settings.json`:

   ```json
   "onWorkspaceChange": ["/opt/homebrew/bin/sketchybar", "--trigger", "terrazzo_workspace_change", "FOCUSED_WORKSPACE={workspace}"]
   ```

4. Start the bar with `brew services start sketchybar`. Set the macOS menu bar to hide automatically (search System Settings for "menu bar") so the two don't overlap, and keep windows clear of the bar with `"screenEdges": { "top": 50 }` in Terrazzo's settings, or Settings → Layout → Screen edges.

The scripts call Terrazzo at `/Applications/Terrazzo.app`; change `TERRAZZO` in `items/spaces.sh` and `plugins/space.sh` if it lives elsewhere. Colors are in `colors.sh`, and apps the font has no icon for can borrow one in `plugins/icon_map.sh`.

## Development

```sh
xcodebuild test -scheme Terrazzo -only-testing:TerrazzoTests -destination 'platform=macOS'
```

| Folder | Contents |
| --- | --- |
| `Terrazzo/Domain` | Layout, workspace state, shortcuts and config. Pure logic, covered by unit tests |
| `Terrazzo/Adapters` | Accessibility, displays and Spaces, global hotkeys, config file watching, window pictures |
| `Terrazzo/App` | The controller connecting the domain to the system, pointer tracking, the command line |
| `Terrazzo/UI` | Overlays, menu-bar panel, Settings, Tab View, Overview and tour |

`_AXUIElementGetWindow` and SkyLight's Space functions are private macOS API with no public equivalent, so a macOS update could affect them. If the SkyLight functions disappear, Spaces are treated as one Space.

## License

[MIT](LICENSE)
