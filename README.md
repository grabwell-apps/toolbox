# PowerToys for Mac

**Eleven everyday Mac tools in one free menu bar app.** Snap windows into zones, bring back whole sets of apps in one
step, rename and convert files in batches, preview code and Markdown with a press of Space, find any file the moment
you type, see what fills your disk, keep an eye on your Mac and your network, and present with keystrokes, drawing
and zoom on screen.

Turn on only the tools you want. Each one has its own settings page, keyboard shortcuts, menu bar items and
command-line actions, and nothing runs until you switch it on or open its window.

**Looking for PowerToys on your Mac?** PowerToys for Mac brings the same kinds of everyday tools to macOS, built
from scratch for the Mac.

Free and open source (MIT). macOS 14 Sonoma or later on Apple silicon.

## The tools

| Tool | What it does for you |
| --- | --- |
| **Window Zones** | Lay out zones on each display and drop windows into them with ⇧ held. Snap to halves and corners, move and resize any window by holding ⌃⌘ and dragging, pin a live copy of a window on top. |
| **Workspaces** | Save the apps you work with and where their windows go, then open the whole set in one step. Your windows go back where they belong when you plug in a display, wake the Mac or open an app. |
| **File Tools** | Rename hundreds of files with a live preview and Undo. Resize, crop, convert and recolour pictures, edit their tags, create new files from your templates and check checksums, right from Finder's menu. |
| **Previews** | Press Space in Finder to see code in colour (121 languages), Markdown as a page with tables, maths and Mermaid diagrams, CSV tables, JSON trees, SVG, 3D models and G-code. Nothing in a file runs and nothing loads from the web. |
| **File Search** | Find any file by name as you type, from an index that stays current. Search inside documents and PDFs, filter by size, date or picture size, bookmark searches, and rename, move or open results in place. |
| **Disk Space** | See what takes up space as a tree next to a treemap, sunburst or bubble map. Find duplicates and similar photos, clean caches and junk with the reason for each item, and uninstall apps with every file they left. |
| **System Diagnostics** | A process viewer with an inspector, what's holding a file or a disk that won't eject, network connections, login items and launch agents, drive health, system information, USB devices and a menu bar monitor. |
| **Network Tools** | Edit the hosts file safely with profiles, scan your network for devices and open ports, see traffic per app with alerts, and switch DNS servers with a speed test. |
| **Keep Awake** | Keep the Mac awake for a while, until a time, while an app or download runs, or by rules such as a display, power or a schedule, with its own menu bar icon. |
| **Pointer Tools** | Find the pointer with a double ⌃ or a shake, show clicks, add a spotlight or crosshairs, jump between displays and wrap the pointer around screen edges. |
| **Presenter Tools** | Show the keys you press in on-screen bubbles, draw on the screen, zoom in on part of it, and run a break timer during talks and recordings. |

Also included: one Settings window with search, a Keyboard page listing every shortcut and its conflicts, backup and
restore of every setting in one file, light and dark themes, and a command line (`grabwell-toolbox`) and
`grabwell-toolbox://` links for scripts and the Shortcuts app.

## Install

1. Download `PowerToys-for-Mac-<version>.dmg` from the Releases page, open it and drag **PowerToys for Mac** to
   Applications.
2. The app is free and isn't signed with a paid Apple Developer ID, so the first time macOS says it can't check it.
   Open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**. Or, in Terminal:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/PowerToys for Mac.app"
   ```

3. The welcome window walks you through choosing tools, opening at login and the permissions those tools need.
4. For the Finder right-click menu and the Quick Look previews, switch on the PowerToys for Mac extensions in
   **System Settings › General › Login Items & Extensions**. Settings › General in the app shows their state.

`INSTALL.txt` in the disk image has the same steps, plus notes for standard (non-admin) accounts. `SHA256SUMS.txt`
next to each release lets you check the download.

To uninstall, quit the app and drag it to the Bin. **Settings › General › Remove All My Data** first also deletes its
settings and saved layouts.

## Permissions, and why

The app asks for a permission only when you switch on a tool that needs it, and the Permissions card in Settings says
which tool uses which, with a button to the right System Settings page.

| Permission | Used by | Why |
| --- | --- | --- |
| Accessibility | Window Zones, Workspaces, Pointer Tools | To move and resize other apps' windows. |
| Input Monitoring | Pointer Tools, Presenter Tools | To notice the keys and clicks you use as triggers, and to show keystrokes. Password fields are never shown, and keys are never stored or sent. |
| Screen Recording | Window Zones, Presenter Tools | For pinned live copies of windows and for zooming in on the screen. Nothing is recorded to disk unless you save a picture. |
| Full Disk Access | File Search, Disk Space, System Diagnostics | To read names and sizes in protected folders. You can pick folders instead. |
| Local Network | Network Tools | For the network scanner. |
| Location | Network Tools | Only so macOS lets the network meter show your Wi-Fi name. Your location is never read. |
| Notifications | Several tools | For finished jobs and the alerts you set up. |

Some actions, such as editing the hosts file or keeping a MacBook awake with the lid closed, ask for an administrator
password each time.

## Privacy

Everything stays on your Mac: no accounts, no analytics, no error reports sent. Bug reports are a zip file you look at
and send yourself.

The app only goes online for features you turn on or ask for:

- **VirusTotal**: looking up an app or file by its fingerprint, with your own API key or in your browser, after you
  agree. Off by default.
- **Public address**: showing your public IP address and country in the network popup. Off by default.
- **Maker list** and **hosts lists**: downloading the network maker list when you press the button, and hosts lists
  from an address you type.
- **Update checks**: asking GitHub for the list of releases. You can turn them off in Settings.

## Licence

MIT, © 2026 Grabwell Utilities. See [LICENSE](LICENSE). The changes in each version are in
[CHANGELOG.md](CHANGELOG.md).

PowerToys for Mac is an independent project by Grabwell Utilities and is not affiliated with Microsoft; PowerToys is a trademark of Microsoft Corporation, used here only to say what kind of tools this app offers.
