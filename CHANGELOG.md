# Changelog

## 0.1.1 (2026-12-29)

- Every message, administrator prompt and permission note uses the app's own name.
- Quick Look previews say which settings page to open when their settings can't be read.

## 0.1.0 (2026-12-29)

The first release: one menu bar app with eleven tools, each switched on and off on its own.

- **Window Zones**: zone layouts per display (templates or your own, drawn on screen) with ⇧-drag to drop windows in
  and ⌘ to span zones; snapping at screen edges and corners; a palette of places on the green button; custom window
  actions and chains; hold ⌃⌘ and drag to move a window, right-drag to resize; a live pinned copy of a window on top.
- **Workspaces**: capture the open apps and their windows and launch the whole set in one step, with a layout for each
  display setup; windows go back where they were after display changes, wake, unlock and app launches; profiles,
  hourly automatic backups and your own scripts when a display setup becomes active.
- **File Tools**: batch rename with a live preview, many modes, presets and Undo; resize, crop, convert, adjust
  colours and edit metadata of pictures, with presets, drop zones and watched folders; New File Here from templates;
  checksums with 24 algorithms and checksum files. All in Finder's right-click menu and Services.
- **Previews**: Quick Look previews for code in 121 languages, Markdown (tables, maths, alerts, footnotes and Mermaid
  diagrams of every common kind), CSV/TSV, JSON, XML, property lists, SVG, QOI, STL/OBJ and G-code, plus thumbnails;
  fonts, schemes and your own CSS; nothing in a file runs and nothing is fetched.
- **File Search**: instant search by name from an index that stays current, with a full query language (content of
  PDF and Office documents, sizes, dates, picture and music details), bookmarks, filters, file lists, a change journal
  with put back, and file operations with Undo.
- **Disk Space**: a folder tree with treemap, sunburst or bubble map; hidden space explained; duplicates and similar
  photos with safe selection rules; a Cleaner with the reason for each item and an Overall Check; an Uninstaller that
  shows every file an app left; everything moves to the Trash with Undo.
- **System Diagnostics**: processes with an inspector, What's Using This? for files and disks that won't eject,
  connections, launch items with signatures and an optional VirusTotal check, a task editor, drive health with the
  NVMe health log, system information, USB devices and a menu bar monitor with alerts.
- **Network Tools**: a safe hosts editor with profiles and remote lists, a network scanner with services, makers and
  open ports, traffic per app with alerts, and a DNS switcher with a speed test.
- **Keep Awake**: stay awake indefinitely, for a time, until a date or while an app, process or download runs, or by
  rules (displays, power, battery, devices, network, sound, a schedule); its own menu bar icon with the time left.
- **Pointer Tools**: find the pointer with a double ⌃ or a shake, click circles, spotlight, crosshairs, Pointer Jump
  across displays, Pointer Wrap and a gliding cursor.
- **Presenter Tools**: a keystroke display that never shows passwords, drawing on the screen, zoom, copy or save a
  dragged area, and a break timer.
- **The app**: one Settings window with search and a Keyboard page with every shortcut and its conflicts; a welcome
  window and Permissions card that say what each permission is for; backup and restore of every setting; light and
  dark themes; a log and bug reports you send yourself; a command line (`grabwell-toolbox`) and `grabwell-toolbox://`
  links for scripts and Shortcuts; optional update checks from GitHub releases.

### Fixed before release (testing on a real Mac)

- After Zoom In, a press that drags draws at once; a plain click still only starts drawing (BUG 55).
- System Information names everything in words, shows each fact once and indents rows under their group (BUG 56).
- Tool windows keep the size you give them instead of growing with their content (BUG 59).
- Spotlight is listed once in the menu, and Esc ends it (BUG 60).
- Resizing a tool window with a long drag no longer quits the app; Window Zones leaves presses on the app's own windows
  alone (BUG 63).
- System Information rows sit under their item, and the last system names read as words: "OS loader", "BSD name",
  "AC charger", "Receptacle 1", Yes/No for TRUE/FALSE, Battery and Power settings (BUG 61, BUG 62, BUG 64).
- System Information shows readable names ("Metal 4", "Apple", "Audio device") instead of the system's internal keys
  (BUG 56).
- The "Drag to zones" line in Settings says what a drag does with the current key setting (BUG 57).
- "When an app opens" puts an app's windows back where they were when it quit, even when it quit right after a move;
  before, a closed app's place was forgotten within half a minute (BUG 52).
- A window drag that finds no window now says why in the log, instead of always "didn't answer in time" (BUG 42).
- File Search opened from the menu bar no longer lands behind the app in front: windows ask to come to the front
  again once the menu has closed and the Dock icon has appeared (BUG 40).
- Grant… for Input Monitoring and Screen Recording now puts the app in that list in Privacy & Security, so
  you only have to switch it on; before, the list didn't show the app (BUG 41).
- After Grant…, a permission that is still not granted says how to add the app with + when macOS doesn't list it
  (BUG 41, Input Monitoring).
- Window Zones: dragging Finder windows (and other slow-to-answer apps) shows zones every time (BUG 42); the
  "pinned now" line updates as soon as you pin or unpin (BUG 43).
- Presenter zoom: ⌘S brings the save step in front of the zoom (BUG 44); your own Settings window shows in the zoom
  picture (BUG 46); the view holds still while you drag the area for ⇧⌘C / ⇧⌘S (BUG 47).
- Pointer Jump: the screen pictures no longer show the jump panel itself (BUG 45).
- Window Zones: dragging windows of slow-to-answer apps (Finder above all) shows zones and snaps reliably; the
  window's details are read once per drag, away from the mouse watch (BUG 42). Zoned windows are put back only when
  the displays really change, and a window you moved some other way since is left where it is (BUG 49).
- Workspaces: deleting a workspace says "Deleted “…”." instead of keeping "Saved …" (BUG 48); "1 window put back".
- Windows opened from the menu bar ask again to come to the front for about a second if macOS drops the request
  (BUG 40).
- Window Zones: quick drags and busy apps (Finder right after its own drag) land in the zone instead of being dropped
  silently (BUG 42).
- Workspaces: Capture asks slow apps again and names any that still don't answer, instead of recording no windows
  (BUG 50).
- Messages use the singular for one: "Renamed 1 item.", "1 file", "1 window" (BUG 51).
- The app log notes the app's memory peak each time it grows by another 256 MB, with what ran just before.
- On a busy Mac, Window Zones finds the window you drag through its app (with time to answer) and Workspaces' Capture
  names any app it couldn't read instead of coming back empty (BUG 42, BUG 50).
- Launch Items no longer climbs to gigabytes of memory while it checks programs; hashing big files lets go of each
  piece as it goes (BUG 53).
- Workspaces: an app's windows go back when it opens even if its first window appeared before the app noticed the
  launch; a window already in place is reported as such, not as "put back" (BUG 52). "Put them back" shows its
  choices whole (BUG 54).
Fixes from the fifth test on a real Mac.

- The app gives memory back when you close its windows: closed windows (Settings above all) are no longer kept in
  memory.
- Check Again under Settings › General › Permissions also re-reads the Finder and Quick Look extension lines.
- Full Disk Access is checked once per launch, when you press Check Again and when you come back after granting it,
  instead of on every page change.
- Pointer Tools says it is waiting for Input Monitoring (with a Grant… button) instead of "watching" when the
  permission is missing, and starts watching keys by itself once you allow it.
- File Search says "Loading the index…" while it opens instead of showing "0 items".

Fixes from the fourth test on a real Mac.

- `run search rescan` refuses a path that doesn't exist, a file, a folder you can't open, or another disk that
  File Search doesn't index, with a clear message and an error exit code.
- Settings › General shows the real state of the Finder and Quick Look extensions for the copy of the app you are
  running, and updates as soon as it has been read.
- Disk Space: the free-space line under each disk is no longer cut off; the purgeable part moves to its own line when
  the window is narrow.

Fixes from the third test on a real Mac.

- File Search uses far less memory with a window open on a whole disk: sorting a million results no longer takes
  hundreds of megabytes, and the memory goes back to macOS after each sort and refresh.
- The command line shows what the app answered to `run` commands, and exits with an error code when the app
  refused (for example `run search rescan` on a folder outside the indexed places).
- The command line no longer sets up a full app, so macOS no longer checks Input Monitoring for it.
- System Information lists sensors in natural order ("CPU die 2" before "CPU die 10").

Fixes from the first test on a real Mac.

- The app now sits near 0 % CPU when idle. File Search keeps its index up to date from launch only once the index
  has been built (open a search window once). Pointer Tools draws only while something is on screen. Window Zones and
  Workspaces no longer poll for Accessibility; they check again when you come back to the app. The settings pages
  stopped re-checking every second or two.
- macOS no longer shows "Data Access Blocked": the Full Disk Access check doesn't touch other apps' data, and File
  Search leaves private data out unless you include it in its settings (other apps' containers and macOS's own data
  such as Mail, Messages, Safari and the Photos library). A folder macOS refuses is not asked for again on its own;
  press Rescan after granting Full Disk Access. An index saved by an earlier version drops those folders when it loads.
- File Search leaves other people's home folders out by default (Settings › File Search › Left out of the index).
- File Search uses far less memory at rest: the index is loaded when you open a search window and saved and released
  5 minutes after the last one closes, then caught up from macOS's change history the next time. "Keep the index in
  memory between searches" keeps it ready at all times instead. Saving the index no longer needs a second copy of it
  in memory.
- File Search: a search window listing a very large number of files no longer freezes; sorting by name is much faster
  and orders numbers naturally ("file 9" before "file 10"), and big result lists refresh at a calm pace while files
  change.
- Network Scanner: a device counts as alive only when its own ping reply comes back (before, one reply could mark
  the addresses scanned at the same moment alive too). MAC addresses and makers are filled in from this Mac's
  address table, including this Mac's own address; a device that answers only to the local address lookup shows
  "Found by ARP". The Open With menu shows ⌘1-⌘9 in its shortcut column.
- Quick access: clicking a tool opens it on the first click.
- Keep Awake offers to turn closed-lid mode back off only when it turned it on itself.
- Quick access closes with Esc; a right-click on the menu bar icon closes it and opens the menu.
- The menu bar icon keeps its place when you switch it to the Dock and back.
- Permissions show the same symbol and text everywhere.
- Settings: the sidebar scrolls, so every tool can be reached at any window size; the Home list has its missing
  divider; the "Pause all tools" switch sits at the right; each "Show the icon in" choice has its own note; the
  menu bar options are greyed out when there is no menu bar icon.
- A File menu with Export… (⇧⌘E) and Close (⌘W) for tool windows.
- Processes: "All processes" lists every user's processes without administrator rights; a note says which figures
  need "Read as Administrator…".
- Command line: relative paths work (`run filetools rename rename/*.txt` from the folder they are in), and
  `run disk open <folder>` opens the folder instead of saying "arg00=… doesn't exist".
- Batch Rename: "Undo Last Rename" is in the window's footer right after a rename, and the list follows the files
  back after an undo, ready to rename again.
- New file from a template keeps the template's extension when the name you type has none.
- Quick Look: Rust, Go, TypeScript, Kotlin, Lua and other code files get our coloured preview even when another app
  has given them its own file type. On macOS 26 and later Apple's built-in previews show CSV, TSV, SVG, STL and OBJ
  files before any app's; `run previews check` and the Previews page now say so instead of promising ours.
- Each extension has its own name in System Settings (Markdown previews, Code and data previews, Picture previews,
  3D model and printing previews, Thumbnails, Finder menu).
- File Search: files in shared folders such as /Users/Shared are found again after a folder was refused once;
  "Read from Disk Again" and `run search rescan <folder>` read the folder and everything in it; a path outside the
  indexed places says so. The Date Modified column shows the whole date. The menu bar menu says "No index yet"
  instead of "Starting…" when File Search hasn't been opened.
- Drive Health: Apple SSDs with a full spare pool show Good, not Caution; "1 drive" in the footer.
- Launch Items: a Stop pressed right as a scan starts no longer stops it.
- Tooltips no longer stick at a corner of the screen (Disk Space map, menu bar icon).
- Sensors have readable names ("CPU die 3", "Battery 2"); a display without a name is "Display 1"; each permission
  card explains why that tool needs it; the sunburst's centre name wraps instead of being cut.
