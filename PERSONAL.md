# Personal customizations

This documents what's different on the `personal` branch versus upstream `main`.
Unlike `CHANGELOG.md` (upstream release notes), this file tracks personal-only
features and fixes so they don't get lost across rebases.

## Terminal ↔ Waydir directory sync (`wd` / `wcd`)

A file-per-terminal signal bridge lets any shell and a Waydir pane hand each
other their current directory, in either direction.

- **`wd [path]`** (shell → Waydir): run it in a terminal and the pane that
  owns that terminal opens a tab on the shell's current directory, or on
  `path` when given (relative paths resolve against the shell). A file path
  opens its folder with the cursor on the file, without marking it
  (`TerminalCwdSignal` reports `(dir, cursor)`; `NavigationStore`'s
  `initialCursor` places the cursor like `initialSelect` but leaves the marks
  alone).
- **`wcd`** (Waydir → shell): run it in a terminal and the shell `cd`s into
  whatever directory the associated Waydir pane is currently showing.

Each terminal Waydir spawns gets `WAYDIR_TERMINAL_ID` and `WAYDIR_CWD_DIR` in
its environment automatically. A shell opened *outside* Waydir has neither, so
`wd`/`wcd` fall back to the currently active pane (terminal id `0`, origin
pane `active`) — this works out of the box because `WAYDIR_CWD_DIR` and
`WAYDIR_PANE_DIR_ROOT` are also persisted: as user environment variables in
the registry on Windows (`WindowsEnvVars`), or via a sourced script wired
into `~/.bashrc` / `~/.zshrc` / `~/.bash_profile` / `~/.zprofile` /
`~/.profile` on Linux/macOS (`UnixEnvVars`). Either way, only shells opened
*after* Waydir has run at least once pick it up.

One-time shell setup — the `wd`/`wcd` functions themselves still need adding
once per shell (Waydir only persists the env vars they read, not the
functions):

**PowerShell**
```powershell
function wd { param([string]$Path = '.') $id = if ($env:WAYDIR_TERMINAL_ID) { $env:WAYDIR_TERMINAL_ID } else { 0 }; (Resolve-Path -LiteralPath $Path).ProviderPath | Set-Content -NoNewline -Encoding UTF8 "$env:WAYDIR_CWD_DIR\$id.txt" }
function wcd { $pane = if ($env:WAYDIR_ORIGIN_PANE) { $env:WAYDIR_ORIGIN_PANE } else { 'active' }; Set-Location -LiteralPath (Get-Content -Encoding UTF8 "$env:WAYDIR_PANE_DIR_ROOT\$pane.txt") }
```

**bash/zsh (Git Bash, Cygwin, WSL and Unix)**
```bash
wd() { printf '%s\n%s' "$PWD" "$1" > "$WAYDIR_CWD_DIR/${WAYDIR_TERMINAL_ID:-0}.txt"; }
wcd() { cd "$(cat "$WAYDIR_PANE_DIR_ROOT/${WAYDIR_ORIGIN_PANE:-active}.txt")"; }
```
The signal file holds the shell's `$PWD` on the first line and the
argument (default `.`) on the second. Waydir resolves the argument against
`$PWD`, normalizes `.`/`..` (so `wd .` no longer opens a tab named `.`),
and converts `/c/...`, `/cygdrive/c/...` and `/mnt/c/...` to `C:\...`
itself (`TerminalPaths.toNative` / `resolve`). Git Bash therefore needs no
`cygpath`, which matters because spawning any process from Git Bash takes
0.4–3 s on some machines. Other POSIX paths (`/tmp`, `/tmp/hoge`, `/usr`,
`/etc/...`) are mapped through the shell installation's mount table
(`MsysMounts`): the install root comes from the terminal's shell program
(`…\usr\bin\bash.exe` or `…\bin\bash.exe` → `…`), or from `bash` on
`PATH` for external shells and for a POSIX shell started inside a
PowerShell terminal. Its `etc/fstab` is read once: a `usertemp` mount
(Git for Windows' and MSYS2's default for `/tmp`) maps to `%TEMP%`,
explicit `X:/dir /point` mounts are honoured, and anything else lands
under the install root. This applies to `$PWD` as well, so `wd` run from
inside `/tmp/hoge` works too. WSL terminals are left alone. The older one-line
form (a single absolute path, e.g. from `cygpath -wa` or `realpath`) still
works.

The PowerShell snippets read and write the signal and pane files as
UTF-8: Windows PowerShell 5.1 defaults to the ANSI code page, which garbles
non-ASCII paths. The BOM it writes is stripped by Waydir's `trim()`.

Relevant commits: `431feaa`, `8b04b4f`, `220d2a9`, `6d01eda`, `588be16`,
`28804b8` (path argument), `b72c19d` (path resolution), `5b6a4ce` (UTF-8).

### Signal directory under the temp dir

The signal directory (`WAYDIR_CWD_DIR`) moved out of the app support
directory, so that a sandboxed agent can write to it:

- Linux: `/tmp/waydir-<uid>/signals`. Codex CLI's `workspace-write`
  sandbox allows `/tmp` (checked on a real host: a file written inside
  Codex is visible outside), so no `writable_roots` entry is needed. `/tmp`
  is shared by all users, so `/tmp/waydir-<uid>` is only used when it is a
  real directory (not a symlink) owned by this uid (`stat -c '%u %f'`); it
  is then set to `0700`. Otherwise Waydir falls back to the old
  `~/.config/waydir/cwd_signals`.
- Windows: `%TEMP%\waydir\signals`, which Git Bash sees as
  `/tmp/waydir/signals`.
- macOS: unchanged.

A temp directory can be cleaned up while Waydir runs (systemd-tmpfiles
removes idle `/tmp` entries after 10 days by default), so the watcher
recreates it: on Linux the watch stream ends when the directory is
deleted; on Windows it doesn't, so the directory is also checked every
30 s. `pane_dirs` (read by `wcd`) stays in the support directory.

Shells opened before the new build first ran still have the old
`WAYDIR_CWD_DIR`; `wd` there writes to a directory nobody watches until
the shell is reopened.

Relevant commit: `0e8c910`.

### Pane directories in other apps' file dialogs

The same `pane_dirs` files also feed a fixed entry that other apps' file
dialogs can open, so the folder a pane shows is one click away when saving
or opening from another program. It is bookmarked once, and Waydir keeps
retargeting it as the pane moves. A path that isn't a local or network
folder (`sftp://`) leaves the entry where it was.

- Linux and macOS: a symlink `pane_dirs/<key>` (`0`, `1`, `active`) next to
  each `<key>.txt`, replaced through a temporary link and a rename. It is
  bookmarked once in GTK (`~/.config/gtk-3.0/bookmarks`, also used by SWT
  apps) or in Qt's own dialog (`shortcuts=` in `~/.config/QtProject.conf`).
- Windows: three folder shortcuts under "This PC", `Waydir (active pane)`,
  `Waydir (pane 1)` and `Waydir (pane 2)`, in
  `%APPDATA%\Microsoft\Windows\Network Shortcuts`. Every Open/Save dialog
  lists them in its navigation pane with no pinning, and they reach mapped
  drives and UNC paths. Each is a read-only folder whose `desktop.ini` says
  `CLSID2={0AFACED1-E828-11D1-9187-B532F1E9575D}` and whose `target.lnk`
  is rewritten (`IShellLink`) off the UI thread whenever the pane moves;
  rapid moves only write the last one. Symlinks from earlier builds in
  `pane_dirs` are removed.

Why not a link on Windows (tested on Windows 11):

- Dart's `Link` makes a true symbolic link, which needs administrator rights
  or developer mode, and Explorer's "Pin to Quick Access" resolves it and
  pins the target folder, so the pin doesn't follow.
- A junction needs no privilege, and a pin on it does follow when it is
  recreated, but it only points at local volumes: a mapped drive or a UNC
  path is refused.
- A folder shortcut reaches network folders and is followed by open
  dialogs without restarting them, but pinning resolves it like a symlink,
  hence the "This PC" placement. `CLSIDFolder=` in `desktop.ini` is
  ignored; only `CLSID2=` works.

### `waydir-show` agent skill

The same signal lets a coding agent show the user a file:
`docs/examples/agent-skills/waydir-show/SKILL.md` is a Claude Code skill
that writes the absolute path to `$WAYDIR_CWD_DIR\0.txt`, so the active pane
opens the folder with the cursor on the file, when asked to show something
"in Waydir". It needs no shell function. Install it by copying the folder
into `~/.claude/skills/` (see that folder's README).

- It tells whether Waydir is running by whether the signal file is gone a
  second later (Waydir deletes it on read), not by looking for the
  process: inside a sandbox such as Codex CLI's (own PID namespace)
  `pgrep`/`/proc` can't see Waydir. A file that wasn't taken is removed so
  no stale request is left, and the agent asks the user to start Waydir;
  it never launches it.
- For Codex CLI, `docs/examples/agent-skills/install-codex.sh` copies the
  skill to `~/.codex/skills`. When the signal directory isn't under `/tmp`
  (macOS, or an older build), it also adds it to
  `[sandbox_workspace_write] writable_roots` in `~/.codex/config.toml`,
  since the `workspace-write` sandbox otherwise sees it as read-only.
- The skill looks for `/tmp/waydir-<uid>/signals` before `WAYDIR_CWD_DIR`,
  which may still name the old directory.

Relevant commits: `0112b69`, `69fdd77` (Codex installer), `5536be1`
(consumed check).

## Quick Look

- Draggable and resizable — always centered on screen (previously anchored
  over the inactive pane in dual-pane mode; that rule was dropped since it
  fought with the wider window a compare-mode diff needs), and can be moved
  and resized like a floating panel.
- `PageUp`/`PageDown` scroll the preview (previously they paged left/right
  between files); this also works for the unfocused text preview.
- In compare mode, Quick Look on a file that exists on both sides attempts a
  side-by-side text diff (via an external `diff -y`-style command,
  config-driven like preview generators — see below) instead of the normal
  single-file preview, opening wider to fit two columns. The pair is found
  automatically by relative path — nothing needs to be marked — and follows
  the cursor, so arrowing to another file inside Quick Look diffs that file
  against its counterpart. Marking exactly one file in each pane still
  overrides the automatic pair (to diff two differently named files). Pairs
  where either side is on sftp get the normal preview, since the external
  command can't read `sftp://` paths. Before running the diff command the
  two files are compared byte for byte (the same native check compare uses,
  skipped when sizes differ, stopping at the first difference); a
  byte-identical pair gets the normal preview instead, titled
  `name (identical)`, with editing and playback available as usual. The
  verdict is cached per pair while Quick Look stays open. Cloud-only
  (OneDrive placeholder) files aren't read, so they go straight to the diff.
  Falls back to the normal single-file preview whenever the diff command is
  unset, missing, errors or times out.
  Added/removed/changed lines are tinted using the same colors as compare
  mode's own row decorations.
- Fixed: the scroll controller wasn't attached at all on Windows, so scrolling
  silently did nothing there.
- Fixed: stepping the cursor with the arrow keys right after Quick Look opened
  on a file selected some other way (not through cursor navigation) jumped to
  the start/end of the file list instead of stepping from the file on screen.
- Fixed: stepping to another file with the arrow keys could leave the header
  showing the new file's name while the body kept showing the previous
  file's content, until something else forced a rebuild. The async preview
  loader kept rendering the old cache entry for the frames between the
  cache key changing and the new file's load finishing, and previews that
  key a fresh child widget off the file path (e.g. the text editor) baked
  that stale content in as their initial value, permanently.

### Compare diff command

The command Quick Look runs for the compare-mode diff preview is configurable,
the same way preview generators are: drop a `compare_diff.json` in Waydir's
application support directory (next to `generators/`, e.g.
`%APPDATA%\dev.waydir\Waydir\compare_diff.json` on Windows) with `cmd`, `args`
(`%LEFT%`/`%RIGHT%`/`%WIDTH%` placeholders) and an optional `timeoutSeconds`.
Falls back to plain `diff -y --strip-trailing-cr` on `PATH` when the file is
missing — `--strip-trailing-cr` matters whenever either file has Windows CRLF
line endings, which `diff` otherwise treats as part of each line's content
rather than a terminator, corrupting every line's right-hand column. `%WIDTH%`
is a fixed generous constant, not the live pane width, since `-y` truncates
(rather than wraps) lines past it and Quick Look lays the two columns out
itself — re-running the command on every resize to keep it in sync isn't
worth the flicker. Runs with the user's full privileges; only point this at a
command you trust, same as generators.

Its output is decoded as UTF-8 (matching Quick Look's normal text preview),
not the OS's legacy codepage — decoding as the latter garbled any non-ASCII
content on non-English Windows installs, since `diff` just echoes the source
files' own UTF-8 bytes back verbatim.

Relevant commits: `9e82bb3`, `03bbfc7`, `070098a`, `a2aee71`, `cc1bdfd`,
`6513cb6`, `8f36b93`, `f93b97d`, `1882923`.

## Quick Look preview generators

Config-driven preview generators let Quick Look show a raster preview for
file types Waydir has no built-in renderer for, by delegating the conversion
to an external command instead of writing a native renderer. Full details,
config schema and the trust model are in [`docs/generators.md`](docs/generators.md).

- One `.json` file per generator in the `generators` support directory maps
  a set of extensions to a command template (`%INPUT%`/`%OUTPUT%`/`%CACHE%`
  placeholders), e.g. extracting a video thumbnail via `ffmpeg`.
- A configured generator always takes priority over Waydir's built-in image/
  PDF/Markdown previews for the extensions it claims, so a `pdf` generator
  replaces the native pdfium-backed preview and thumbnail. (The native one
  used to show nothing on Windows; see "PDF preview and thumbnails through
  pdfium" below.) Each use (Quick Look, thumbnail, Markdown) can be turned
  off per generator; see "Per-use generator toggles" below.
- Results are cached by a hash of the file's path/size/mtime plus the
  generator's own command, so edits and command changes both invalidate the
  cache automatically. Failures (bad exit code, timeout, missing binary)
  always fall back to the default file icon.
- Two paging modes, both driven by `probeCmd`: `"time"` samples a fixed
  `pageCount` of evenly-spaced points across a timed source's duration (e.g.
  10 video frames every 10% of its length, 0% up to but excluding 100%);
  `"discrete"` probes the file's own real page/unit count instead (e.g. a
  PDF's actual page count via `mutool info`), since that varies per file.
  Quick Look shows prev/next controls and a page indicator either way, and
  `PageUp`/`PageDown` page through it too when a paged generator is active
  (otherwise they scroll content as usual).
- Intentionally stops at paging through still frames — a scrubber or video
  playback controls are a job for an embedded video player, not Quick Look.
  Audio playback is the one exception; see "Quick Look audio playback" below.
- Generator configs themselves aren't committed — generator config is
  local/personal by design, same trust model as Lua plugins (see
  `docs/generators.md`). Every generator this fork uses is a
  copy-and-adjust example under `docs/examples/generators/` (Windows and,
  where the approach actually differs, Linux/macOS too): `video-thumbnail`,
  `audio-waveform`, `pdf-page`, `svg-preview`, `3d-model` /
  `3d-model-step` / `3d-model-iges` (STEP/IGES get their own file because
  f3d needs `--force-reader` for them), `comsol-mph`, `office-thumbnail`,
  `ico-preview`, `font-preview` (Windows only), `dxf-preview`, `graphviz`,
  `mermaid`, `archive-list` and `tar-list`. See "Worked Examples" in
  `docs/generators.md` for the full index and which pairs split by OS.
- The last two need no extra tools on Windows: COMSOL `.mph`, Office
  (pptx/docx/xlsx) and OpenDocument files are zips that can carry a preview
  image, and a PowerShell one-liner using .NET's `ZipFile` pulls out just
  that entry (reading the zip's central directory, not the whole file). On
  Linux/macOS, both use `unzip -p` instead (same one-entry read, via the
  near-universally-installed `unzip`) — `office-thumbnail` tries each
  candidate entry name in turn via a small `sh -c` loop and stops at the
  first that exists, since which one is present depends on which app wrote
  the file. `.mph` has `modelimage_large.png` (1024x768) / `modelimage.png`
  — always present in COMSOL's Application Library samples, usually absent
  from users' own models unless a thumbnail was set. pptx has
  `docProps/thumbnail.jpeg` by default but only ~256x192 (blurry in Quick
  Look); docx/xlsx only when "save thumbnail" was on; OpenDocument always
  has `Thumbnails/thumbnail.png`.
- Both Linux/macOS scripts pass `%INPUT%`/`%OUTPUT%` as `$1`/`$2` (argv
  entries after a `sh` placeholder for `$0`) rather than substituting them
  into the script text, so a single quote in the path can't break the
  script's own quoting — verified via Git Bash's `sh` on Windows, including
  a path with both a single quote and spaces (`it's here\my deck.pptx`
  streams the right entry out byte for byte). An earlier test of that case
  failed with `unzip` seeing the path cut at the first space, and was put
  down to an MSYS argv re-encoding quirk; it was actually the test harness.
  Windows PowerShell 5.1 drops embedded `"` from arguments it passes to a
  native command, so the script string `unzip -p "$1" ...` reached `sh` as
  `unzip -p $1 ...` and word-split the path (`echo "$1"` looked right only
  because `echo` rejoins its arguments with spaces). Escaping the quotes
  as `\"` when calling from PowerShell 5.1 makes the same command succeed.
  Waydir itself starts generators without a shell and passes each argument
  intact, so it isn't affected. Still not run against a real Linux/macOS
  `unzip`.
- Opening Quick Look on a paged file (mp4/pdf-style) now generates every
  remaining page in the background, one at a time, so paging forward is
  usually instant instead of waiting per page — stops if you close Quick
  Look or move to a different file first.
- **Preferences → Quick Look → Preview generators**: list/add/edit/delete
  generators without leaving the app, plus a "Reload" button and a clickable
  path to the generators folder (opens it as a new tab) and a link to the
  full `docs/generators.md` guide. The add/edit form only covers the simple
  scalar fields (`id`/`extensions`/`cmd`/`timeoutSeconds`/`outputExt`) —
  `args`/paging/probe fields stay hand-edited via an "Edit JSON" button that
  opens the file in the OS default editor, and are preserved untouched
  across a form-based edit of the basic fields. A generator created through
  the form gets `_help`/`_help_*` string fields (JSON has no comment syntax;
  Waydir ignores any key starting with `_`) explaining each field.
- **The file grid also shows a generator's output as a thumbnail** (always
  on, no separate setting — reuses the same cache Quick Look does), first
  page/frame only. A ~200ms per-tile settle delay avoids generating for
  tiles only ever flashed past while scrolling, and an app-wide concurrency
  gate (`Platform.numberOfProcessors.clamp(2, 4)`) caps how many
  generator/probe processes run at once so scrolling a folder full of
  matching files doesn't spawn a burst of them. A genuinely failed
  page/probe (bad command, no output) is remembered so it isn't retried
  every time its tile scrolls back into view; a *timeout* deliberately isn't
  remembered the same way, since under concurrent load it can be transient
  rather than a real, permanent failure.
- Fixed while building grid thumbnails: the temp file each generation wrote
  to before renaming into the cache was named from a wall-clock timestamp —
  fine when at most one generation ever ran at a time (Quick Look previews
  one file, and its own page-prefetch is sequential), but once the grid
  could request thumbnails for many *different* files concurrently, two
  generations landing on the same low-resolution timestamp could race to
  rename each other's rendered output onto the wrong file's cache path —
  a real, persistent (survives restarts) cross-file mixup, not just a
  transient display glitch. Fixed by naming the temp file after the same
  cache key used for the final path (unique per in-flight generation by
  construction, since in-flight requests are already deduped by that key).
- Fixed while building grid thumbnails: `_GridTile`'s items in the
  `GridView.builder` have no per-file `Key`, so Flutter can reuse a
  thumbnail widget's State (including an already-resolved generator preview
  path) for a different file entirely when the grid's list changes
  underneath it (sort, refresh, filter) — the new tile then kept showing
  the old file's image until something else forced a full remount. Fixed by
  detecting the entry's identity changing in `didUpdateWidget` and resetting
  the resolved path there, the same pattern `AsyncRetain` already uses
  elsewhere in Quick Look.

Relevant commits: `0907d8a`, `0522087`, `1208ae9`, `19485b1`, `68397a5`,
`32b9119`, `7abfac6`, `8a0c945`, `7fb56ac`, `2337131`.

### Fixed paging and `%ANGLE%` (turntable previews)

A third paging mode next to `time` and `discrete`: `"paging": "fixed"`
with a `pageCount` (> 1) and no probe, for previews that are just N views
of the same file. The new `%ANGLE%` placeholder is
`360 × position ÷ pageCount` degrees (`0, 36 … 324` for 10 pages, up to
three decimals when it doesn't divide evenly). The F3D generators here use
it to turn 3D models around their Z axis, 10 pages paged with
PageUp/PageDown like a video:

```json
"args": ["%INPUT%", "--output=%OUTPUT%", "--resolution=640,480",
         "--no-config", "--up=+Z", "--camera-azimuth-angle=%ANGLE%",
         "--camera-elevation-angle=25"],
"paging": "fixed",
"pageCount": 10
```

`--up=+Z` makes Z the up axis (CAD convention), so Y-up formats such as
glTF lie on their side; grid thumbnails use page 1 (0°). Each page is a
separate F3D run, cached like any other page. Changing a generator's args
doesn't invalidate cached images — use Reload in Preferences → Quick Look,
which clears the cache. Documented in `docs/generators.md`.

Relevant commits: `463660d`.

## Custom launchers

Opening a file only ever looked at its type, so "this app, with these
arguments, for these extensions" (f3d needs `--force-reader=STEP` for STEP
files, just like the generator) couldn't be expressed — and reading every
OS's and desktop environment's association rules to get there doesn't
scale. Launchers are user-defined commands, one JSON file each in
`<support dir>/launchers/` (`%APPDATA%\dev.waydir\Waydir\launchers` on
Windows), in the same spirit as preview generators:

```json
{
  "id": "f3d-step",
  "name": "View in f3d (STEP)",
  "extensions": ["step", "stp"],
  "cmd": "f3d",
  "args": ["--force-reader=STEP", "%FILE%"],
  "default": true
}
```

- `context`: `"open"` (default) or `"compare"`. `extensions` is required
  for open launchers and optional for compare launchers (empty = every
  file). Keys starting with `_` are ignored.
- Placeholders: `%FILE%` runs one process per file, `%FILES%` (as its own
  argument) passes every selected file to one process, `%DIR%` the
  folder, `%LEFT%`/`%RIGHT%` the compare pair. No shell is involved.
- `"default": true` makes Enter/double-click on those extensions run the
  launcher instead of the OS association. Without a default, nothing
  changes.
- Compare mode: Enter on a file that exists on both sides runs the
  matching compare launcher with the left/right files (paired by relative
  path, or one marked file per pane) — e.g. WinXMerge,
  `"args": ["%LEFT%", "%RIGHT%"]`. With no compare launcher, Enter opens
  normally.
- Matching launchers are listed at the top of the file context menu (compare
  launchers only when the file has a pair). Files inside archives and
  ghost rows are never handed to a launcher. `sftp://`/`smb://` files are:
  the launcher gets the URI as-is and decides whether it can take it
  (`3aad745`). With no launcher the URI goes to the OS opener as before,
  so on Windows an unregistered `sftp:` protocol still ends in the Store
  prompt — the shell picks the handler by scheme, never by extension. A
  command that can't start shows a toast.
- Preferences → **Launchers** lists them (invalid files with the parse
  error), with add/edit (a form for id, menu name, open/compare, extensions,
  command, one argument per line, default), edit JSON, delete, open the
  folder, and Reload — saves and Reload apply without restarting Waydir.

Launcher configs aren't committed either (same trust model as preview
generators). Copy-and-adjust examples live under
`docs/examples/launchers/`: `f3d-step`/`f3d-iges` (open STEP/IGES in f3d),
`quick-look-window` (`%WAYDIR%`, below), `winxmerge-compare`/
`winxmerge-files` (a personal cargo-built, cross-platform WinXMerge) and
`ico-view` (pipes the .ico's largest size through netpng's `ico2png` into
`pngview`; Linux/macOS only, needs netpng on PATH). `f3d-*`,
`quick-look-window` and the `.linux-macos.json` `winxmerge` pair work
as-is on the OSes they target (no path anywhere: `f3d`/`winxmerge` are on
PATH, `%WAYDIR%` resolves the running executable), the `.windows.json`
`winxmerge` pair needs its real path swapped in for the `<WINXMERGE_PATH>`
placeholder, and `ico-view` needs `<LAUNCHERS_DIR>` pointed at its own
folder.

Relevant commits: `9c2313d`, `5e07164` (Linux/macOS WinXMerge examples).

### Compare-mode Enter falls back for pairs a diff tool can't take

Enter in compare mode used to hand every two-sided file to the compare
launcher. It now only does so when both sides can be launched locally (not
sftp, not inside an archive, not a ghost) and both look like text
(`isLikelyTextFile`: binary extensions are rejected, otherwise the first
8000 bytes go through Quick Look's UTF-16-aware binary heuristic). Anything
else opens the normal way — the default launcher or the OS association.
The context menu's compare-launcher entries keep only the "launchable"
check, so choosing WinXMerge explicitly still works for binaries.

Relevant commits: `becc05b`.

### Every-file launchers, file-count limits, opening marked files together

- `"extensions": ["*"]` matches every file, including files with no
  extension (for compare launchers it means the same as leaving
  `extensions` out). An open launcher with `"*"` cannot be `default`: it
  would silently replace the OS association for every file that has no
  launcher of its own, so it is context-menu only. Such a file is shown as
  invalid in Preferences, and the form replaces the default toggle with a
  note while `*` is in the extensions.
- When several compare launchers match, Enter in compare mode prefers a
  default for that extension, then a default for every file, then a
  non-default for that extension, then one for every file.
- `"minFiles"` / `"maxFiles"` (default 1 / unlimited) limit how many marked
  files a launcher appears for; the Launchers list shows them as a badge
  (`2–3 files`). Enter only ever uses launchers that accept one file.
- Marking two or more files (no folders) adds **Open N Items** to the
  context menu (previously there was no Open entry at all for a multi
  selection). Each file opens as Enter would: files sharing a default
  launcher are passed to it in one go (one process with `%FILES%`), the
  rest go to the OS association. Open With stays single-file only, since
  the Windows chooser takes one file.
- WinXMerge does a 2-way compare with two paths and a 3-way merge with
  three (base, left, right), so one launcher covers both:

  ```json
  {
    "id": "winxmerge-files",
    "name": "Compare in WinXMerge",
    "extensions": ["*"],
    "cmd": "winxmerge",
    "args": ["%FILES%"],
    "minFiles": 2,
    "maxFiles": 3
  }
  ```

  Files are passed in list order, not in the order they were marked.

Relevant commits: `2dde497`.

### Opening the Quick Look file in an application

- **Enter** in Quick Look opens the file being shown exactly like Enter in
  the file list — a default launcher, the compare launcher (WinXMerge) when
  the file has a pair in compare mode (including while Quick Look shows
  the diff), otherwise the OS association; a ghost row opens the real
  file on the other side — and closes Quick Look. While editing text,
  Enter still inserts a newline.
- **Shift+Enter** opens a menu at the top-left of the Quick Look window
  with the matching launchers and the Open With entries; picking one
  closes Quick Look and runs it. The header also has an Open button, and
  the shortcut bar shows `Enter Open with application` /
  `Shift Enter Choose application` next to `Space Close`.
- **Ctrl+Enter** opens the shown file in a standalone Quick Look window
  (`waydir --quick-look <file>`, see "Standalone Quick Look window" below)
  and leaves Quick Look open, so several files can be popped out while
  browsing; the shortcut bar shows `Ctrl Enter Open in Quick Look window`.
  The bottom-pane Quick Look does the same from the file list: there
  Ctrl+Enter / Ctrl+Shift+Enter had nowhere to insert paths (the Quick
  Look tab holds the terminal slot), so they pop out the cursor's file
  instead of a "Quick Look tab is active" toast. Elsewhere Ctrl+Enter still
  inserts paths into the terminal. Local files only (a ghost row pops out
  its real file); a folder, an archive member or an SFTP file gets a toast.
- That menu takes keyboard focus: ↑/↓ move (skipping dividers and disabled
  items), Enter/Space choose, →/← open/close a submenu, Esc closes and
  hands focus back to Quick Look; hovering moves the highlight too. This is
  opt-in (`showContextMenu(keyboard: true)`) — other context menus are
  unchanged, since grabbing focus everywhere would need each caller to get
  focus back reliably.

Relevant commits: `0b725c5`.

## Plugins

Waydir also loads user plugins: small Lua folders that add workflow
actions — context menu items, toolbar buttons, menubar entries, shortcuts
and status bars — with no build step. Copy a folder (`manifest.json` plus
`init.lua`, optionally an icon) into the plugins support directory
(`~/.config/waydir/plugins/` on Linux), then **Reload plugins** in
Preferences → Plugins, which also has **Open plugins folder**,
enable/disable and per-plugin Configure. On reload, each `init.lua` runs
once in a sandbox and contributes actions via `waydir.register` (with
`when` filters on the selection, `icon`, `group`, `settings`) and status
bars via `waydir.register_bar`; invoking an action starts a fresh VM that
calls `run(ctx)`, where `ctx` carries `paths`/`dir`/`count`/`settings`/
`form`, and the action works with `waydir.exec` (fire-and-forget command),
`waydir.run_task` (long job in the Operations queue with progress),
`waydir.copy`/`move`/`trash` (queued file ops) and `waydir.dialog` (modal
form; the submitted values come back as `ctx.form` on the same action's
second invocation). Full guide in `docs/plugins.md`.

Bundled examples under `docs/examples/plugins/`: `backup-copy` — context item **Create .bak
copy**, `cp -n` per selected file, no overwrite; `selection-count` —
context item that toasts the selected count; `sevenzip` — a **Compress
with 7-Zip** context submenu (quick `.zip`/`.tar.gz`, plus **Add to
archive…** with a name/format/level modal) run through `waydir.run_task`
so they queue in Operations, and **Extract here with 7-Zip** for a
selected archive; `templates` — the v2 API tour, one "new file from
boilerplate" action surfaced four ways (toolbar button, background
right-click, Plugins menubar, `Ctrl+Alt+N`) with a template-choice dialog
and an author setting; `open-vscode` — a toolbar **Open in VS Code**
button plus a right-click twin for a folder, whose editor command
(default `code`) is an ordinary plugin setting under Configure; and
`new-folder-from-marks` (below).

### New folder from marks, and the plugin API gaps it exposed

`new-folder-from-marks` creates a folder in the active pane and moves the
targets (marks, else the cursor item) into it in one step: Plugins
menubar (so Ctrl+P) and the selection context menu, hidden inside
archives. The dialog's default is the first target's name without its
extension, pre-selected. Bad names (empty, separators, `.`/`..`,
Windows-invalid characters, trailing space or dot, reserved names, a
name equal to a moved item, an existing file) re-open the dialog with an
error line. An existing folder of that name asks whether to add the
items to it (checkbox, on by default; case-insensitive on Windows).
Afterwards the cursor lands on the folder. Local folders only.

Writing it showed what the API was missing; these are now in the host:

- One operation per destination: consecutive `waydir.copy`/`move` calls
  with the same destination in one run are merged into one task, like a
  multi-item drag and drop, so the global move/copy confirmation appears
  once (with Always) and one notification follows. Order is kept;
  delete and trash stay per path. Plugins cannot bypass the confirmation.
  The plugin's later effects wait for that confirmation to close, so a
  following `focus` no longer steals keyboard focus from it.
- `ctx.marked` (marks only), `ctx.cursor` (the cursor item) and
  `ctx.location` (`{ scheme, is_local, archive, inner }`, `scheme` one of
  `file`/`archive`/`sftp`/`smb`/`trash`/`tag`; `is_local` because `local`
  is a Lua keyword), also on `ctx.other_pane`/`ctx.panes`. `ctx.paths`
  keeps the one target rule.
- Dialog text fields take `select = "all" | "stem" | "start"`; the first
  such field gets the focus.
- `waydir.focus(path)` (refresh, cursor on `path`, marks untouched) and
  `waydir.navigate(dir)`.
- `waydir.mkdir` on `sftp://`/`smb://` paths is run by the host after the
  action returns and before later copies/moves (local paths are still
  created on the spot); `smb://` copy/move destinations are resolved to
  the physical path. `exists`/`list`/`read_text`/`write_text` stay local.
- `pcall` around a failing native call (`waydir.list`, `mkdir`, ...)
  aborted the whole process on Windows: the release profile used
  `panic = "abort"`, and MSVC's `longjmp`, which Lua's error raise uses,
  unwinds through the Rust callback frames, which that setting forbids. It
  is now `panic = "unwind"` (the DLL grows from 5.2 to 6.8 MB). A Rust
  panic crossing `extern "C"` still aborts, so FFI safety is unchanged.
  Rebuild the native core to pick this up; the DLL is not vendored.
- Not added: reporting move/copy results back to the plugin (each run is
  a fresh VM, so it would need a callback mechanism). Failures show in
  Operations.

Relevant commits: `d507f9f`, `d198d47`, `c87e7e2`, `47e6aa1`, `c066d23`,
`5e61596`.

## Personal build version in About

About now shows a **Personal build** row — `git describe --tags --always
--dirty`, branch and build date, e.g. `v0.23.0-test4-25-g00fcbdd
(personal, 2026-10-11)`, with a link to the commit on GitHub — and a
**Personal fork** row for `tsnomura/Waydir`, next to the upstream version
and repository. The values are baked in at build time through
`--dart-define`, so build with `scripts/build_personal.ps1` (Windows) or
`scripts/build_personal.sh` (Linux/macOS), which compute them and pass any
extra arguments on to `flutter build`. A plain `flutter build` shows "not
recorded".

Both scripts first rebuild the native `waydir_core` library when it is
missing, or when a file under `rust/waydir_core` or `pubspec.yaml` is newer
than the vendored copy. The vendored Pdfium library is kept if there is one;
to update it, run `build_waydir_core_windows.ps1` without `-KeepPdfium`, or
`build_waydir_core.sh` without `--keep-pdfium`.

Release builds from CI carry the same information: `release.yml` writes a
`personal_defines.json` (tag, `release`, commit, date) and passes it to
`flutter build --dart-define-from-file` (fastforge 0.6.12 has no such flag,
so it gets each entry as `--build-dart-define=KEY=VALUE`). About then shows
e.g. `v0.23.0-test7 (release, 2026-10-21)`, and the artifacts are named
after the tag (`waydir-0.23.0-test7-windows-setup.exe` / `-windows.zip` /
`-linux-x64.tar.gz`) instead of the pubspec version, which stays as is for
update checks against upstream. fastforge now runs with `--skip-clean`; its
`flutter clean` had been wiping the `docs/generators.md` copied into the
build output, so the zip lacked it.

Relevant commits: `adda063`, `0433234`, `a023f13`.

Fork releases are tagged `v<upstream version>-tn.<N>` (`v0.23.0-tn.1`,
then `tn.2`, …, restarting at `tn.1` on a new upstream base), and trial
builds add `-test<N>` (`v0.23.0-tn.2-test1`). Only tags containing `test`
are published as pre-releases. The pubspec version stays at upstream's: the
update check compares it against upstream's releases, and a semver
pre-release there would rank below upstream's own `0.23.0`.

The status bar shows it too: `Waydir v0.23.0 · 14d881c`, the short commit
with a `+` when the build was dirty (`AppInfo.personalShortLabel`), and a
tooltip with describe · branch · date (`personalDetails`). A plain build
without the defines shows only the upstream version. Commit: `7d48104`.

### Linux builds

- `scripts/build_and_install_linux.sh` uses the `flutter` on `PATH` (no
  hardcoded `~/development/flutter`), builds through `build_personal.sh` so
  About shows the personal version, and falls back to `cp` without `rsync`.
  It also installs `~/.local/share/applications/waydir.desktop`
  (`StartupWMClass=dev.waydir.app`).
- The vendored cargokit scripts are committed executable, so a Linux build
  no longer leaves `run_build_tool.sh` modified in the working tree.
- `release.yml` has a `build-linux` job producing
  `waydir-<tag>-linux-x64.tar.gz` (with `docs/generators.md`); deb/rpm/
  AppImage are left out.
- `my_application.cc` sets the window icon from the bundled
  `assets/app_icon.png`, so a dev build without a `.desktop` file still gets
  a proper taskbar/alt-tab icon.

Relevant commits: `6e394a6`, `fb688fb`.

## LaTeX math in the Markdown preview

`$...$` (inline) and `$$...$$` (block, one line or multi-line) render as
real typeset math via `flutter_math_fork` — a pure Flutter/Dart renderer
(KaTeX-compatible subset, no WebView), reusing `flutter_svg` which was
already a dependency.

- Custom `InlineSyntax`/`BlockSyntax` registered into the `markdown`
  package parser `flutter_markdown_plus` uses under the hood, plus a
  `MarkdownElementBuilder` that turns the matched TeX source into a
  `Math.tex(...)` widget styled with the current theme's text color.
- The inline delimiter regex requires content to start/end on a
  non-whitespace, non-`$` character (Pandoc's `tex_math_dollars` rule), so
  ordinary prose mentioning two dollar amounts (`$5 and $10`) is never
  misread as one equation.
- Found while building it: a custom element builder must override
  `visitElementAfter`, not `visitText` — overriding `visitText` silently
  left the `$`-delimited span rendered as plain text (dollar signs
  stripped, content untouched) instead of typeset math.

Relevant commit: `4076f76`.

### LaTeX-style delimiters, operator names, pipes in tables

Documents written for MathJax (and most LLM output) use `\( … \)` and
`\[ … \]` instead of dollars, and real derivations hit two renderer gaps.

- `\( … \)` renders as inline math and `\[ … \]` as display math, one-line
  or spanning lines (content may sit on the delimiter lines too). In
  CommonMark `\(` / `\[` are escapes for literal brackets, so a block is only
  taken when its closing delimiter actually follows and an inline span only
  when `\)` closes it — `\[1\] reference` and `f\(x)` stay text. The same
  closing check now also applies to `$$`, so an unterminated `$$` no longer
  turns the rest of the document into math. Writing `$` / `$$` stays the
  portable choice; the backslash forms are for reading such documents.
- `flutter_math_fork` takes the group after `\operatorname{name}` as its
  argument and fails when that is `\left`, `\big`, an accent (`\widetilde`,
  `\hat`, `\vec`), `\sqrt`, a spacing command, … (`\operatorname{diag}\left(`
  → "Got function '\left' with no arguments"); KaTeX and LaTeX accept these.
  A formula that fails to parse is retried with an empty group after each
  such operator name. Only failing formulas are retried, since the extra
  group changes spacing before a binary operator like `\cdot`.
- GFM splits table rows at every `|` before inline math is recognised, so
  `\(|t_i|\to1\)` in a cell was cut apart. In table rows, `|` / `\|` inside
  inline math become `\vert` / `\Vert` before parsing; code spans are left
  alone.

Relevant commits: `31f19bc`, `963937b`, `ed2b754`, `d4dee2f`.

## Window state persistence

Window size and maximized/restored state are remembered across restarts
instead of always reopening at the default size.

Relevant commit: `6ee9177`.

## Pane navigation & layout

- Double-click the pane divider to swap the two panes' *active* tabs (only
  triggers when the divider itself is actually hovered) — see "Move/swap
  tabs between panes" below.
- The divider's full hit width is clickable/draggable, not just the thin
  visible line.
- `Ctrl` + double-click a folder (or `Ctrl`+click a sidebar item) opens it in
  a new tab in the *same* pane; `Shift` + double-click (or `Shift`+click in
  the sidebar) opens it in a new tab in the *other* pane, and switches
  keyboard/toolbar focus there too so the new tab is immediately visible.
  `Ctrl` held together with `Shift` doesn't change the meaning — `Shift`
  alone already means "other pane". Deliberately mirrors the browser
  convention (`Ctrl`+click a link = new tab, `Shift`+click = new window)
  with "pane" standing in for "window", rather than an invented scheme.
  There's deliberately no way to make the double-click/sidebar-click reuse
  an *existing* tab in the other pane — before tabs existed, the only way to
  drill sideways into a subfolder (à la AmigaOS Directory Opus) was to
  overwrite the other pane's view, but now that tabs exist, always opening a
  fresh one is strictly better (nothing is lost, and back-navigation still
  works) — so that "reuse" concept was designed out entirely rather than
  kept as a third option.
- The active pane's toolbar (back/forward/up + address bar) shows a thin
  accent-colored underline instead of the neutral divider color, so it's
  obvious which pane is active without relying on the more subtle overlay
  the two panes already had (a light dark tint over whichever pane is
  *inactive* — unchanged, this is additive to that).
- Window/pane resize edge hit areas were widened so they're easier to grab
  (later reshaped where that widening swallowed adjacent scrollbars — see
  "Resize edges no longer swallow scrollbars" below).
- `F8` compare now toasts an explanation when it can't start (not in dual-pane
  mode, or one side isn't a local folder) instead of silently doing nothing.

Relevant commits: `4bc5295`, `cf9dbdd`, `540a503`, `2504f49`, `63ba23b`,
`194a146`, `bf84058`, `e3b8a68`, `c680443`.

## Move/swap tabs between panes

A tab can move to the other pane on its own, keeping its navigation
history, selection and scroll position (the tab's `NavigationStore` moves
with it, rather than reopening the same path fresh in a new tab).

- `Ctrl+Shift+M` moves the active pane's active tab to the other pane, and
  follows it with keyboard focus. Auto-enters dual-pane mode if needed.
- Right-click a tab for a "Move Tab to Other Pane" context menu item, same
  behavior as the shortcut.
- A pane always keeps at least one tab — moving away a pane's only tab is
  refused, the same rule tab-closing already follows.
- Double-clicking the pane divider swaps the two panes' *active* tabs in
  place (each pane's other tabs are untouched) instead of swapping the
  panes' entire tab sets, using the same underlying tab-move machinery.

Found and fixed two real bugs building this:
- Tab ids were only unique *within* one pane (a per-`TabsStore` counter),
  so two independently-created panes could mint the same id — moving a tab
  across panes could then produce two tabs sharing one id (and therefore
  one `ValueKey`) in the same pane, corrupting which widget/state Flutter
  associated with which tab. Ids are now a single counter shared across
  every pane.
- The pane-swap helper could enter dual-pane mode (replacing the whole
  pane list) *after* the tab list to move from had already been read,
  leaving a stale, discarded `PaneStore` reference on a from-single-pane
  first invocation.

Relevant commits: `1f867f5`, `1690f4e`, `6b90f5d` (temporary diagnostic,
removed), `c25fbca`, `7212432`.

### Tab strip: wheel scrolling, overflow arrows, drag to the other pane

- Once tabs overflowed the strip there was no way to reach them. The mouse
  wheel (vertical or horizontal delta) now scrolls the strip, and left/right
  arrow buttons appear only on the side that actually overflows.
- A tab can be dragged onto the other pane's strip to move it there, with
  the same last-tab guard as the shortcut. The first version used a long
  press to stay out of `ReorderableListView`'s reorder gesture, which nobody
  would discover; the strip is now a plain horizontal scroll view where each
  tab is a `Draggable` inside its own `DragTarget`, so one ordinary drag
  reorders when released on a tab of the same pane and moves when released
  on the other pane's strip. Reordering commits on drop — the live "other
  tabs slide aside" animation `ReorderableListView` gave is gone.
- The drag is locked to the horizontal axis and the feedback tracks the
  grabbed point; a tab's own slot accepts it (instead of falling through to
  append-at-end), and the reorder index accounts for the dragged tab being
  removed first.

Relevant commits: `be7ad1d`, `6bbe0d3`, `d1e9e1e`, `1d3e343`, `56e62c4`.

## Compare directories on network drives and sftp

`F8` compare now works against mapped/UNC network drives, not just local
disks — the restriction only ever needed to exclude Waydir's own virtual
`smb://`/`sftp://` filesystems, not real (if slow) OS-level network paths.
`sftp://` itself is now allowed too (Waydir's own `smb://` gvfs-mount alias
still isn't — see below).

- Comparing a network path (UNC/mapped drive, or now `sftp://`) defaults
  `Recursive` to off on activation, since a full recursive walk over a slow
  connection can take a long time — the user opts in explicitly rather
  than triggering it by accident. Recursive listing over sftp always uses
  the plain per-directory fallback walk (one round trip per directory) —
  there's no native fast-walker for a virtual filesystem, just the same
  dispatch every other sftp file op already goes through.
- While a comparison is running, a dedicated Cancel control (with the `Esc`
  shortcut shown) sits next to the "Comparing…" label, and the close button's
  tooltip/color reflect that it cancels an in-progress scan rather than just
  closing a finished one.
- `smb://` stays unsupported — on Linux it's a gvfs mount alias resolved to
  a real local path before any FS op touches it, not a cross-platform
  backend compare can talk to directly. Irrelevant on Windows (network
  shares are already plain UNC paths, already handled).
- Found while adding sftp support: `package:path`'s `relative()`/
  `normalize()` assume a real OS path, and on Windows in particular misparse
  the `:` in `sftp://host:port/...` as a drive-letter separator — the
  relative-path math compare uses to key its diff now branches to
  scheme-aware segment splitting (matching how `PlatformPaths.join`/
  `parentOf`/`segments` already had to, for the same reason) whenever
  either root is a `smb://`/`sftp://` URI.
- **Also found while adding sftp support — this one's an upstream bug, not
  a personal one** (present in `main` since compare was first added,
  `c09bbe7`): recursive compare's "fast path" called
  `WaydirCoreLoader.enumerate` (the native `waydir_enumerate`), which is
  actually built for delete pre-scans and always reports every entry's
  size/mtime as `0` — every file that exists on both sides was silently
  reported `identical` no matter how different its real content was,
  since `0 == 0` and `|0 - 0|` is always within tolerance. Only
  unique-to-one-side detection (which doesn't depend on metadata) ever
  worked correctly under recursive compare. It also isn't scheme-aware, so
  for an sftp root it "succeeded" with zero entries instead of ever
  reaching the sftp-capable fallback walk. Recursive compare switched to
  the plain per-directory walk (already correct, already scheme-aware) —
  slower on huge local trees, but the native path was never something
  merely slow, it was actively wrong. Caught by a real-disk integration
  test that fails against the old code with "Expected: older, Actual:
  identical".
- Later, once `waydir_enumerate` gained `with_stat` for copy pre-scans
  (see "Directory copy" below), local recursive compare went back to the
  native parallel walk — now with real size/mtime — run in an
  `FsWorkerPool` isolate (a new `walk` op next to `list`) so it doesn't
  block the UI. `sftp://` roots still use the per-directory walk. The same
  integration test guards it: flipping `withStat` back off reproduces
  "Expected: older, Actual: identical". Differences from the Dart walk:
  the native walk can't be interrupted (Cancel clears the UI immediately,
  but the scan finishes in the background and is discarded), unreadable
  subfolders are skipped instead of failing the whole compare, and
  symlink cycles terminate (cycles are tracked by file id).

Relevant commits: `dec6776`, `bb6ef7f`, `a348b95`, `251abb3`, `660e3fd`.

## Compare: status column, content check, ghost rows, linked panes

### Status: color for the state, glyph for the direction

The old rendering mixed both into one faint cue — an 18% background tint
plus a 9px glyph on the file icon's corner — and gave newer/older their own
colors, so a file whose content had changed but whose mtime differed showed
as "newer"/"older" and never as "different". In practice `≠` almost never
fired: it required a size difference with mtimes within the 2s tolerance.

- Each state has its own glyph and its own color: green `+` only on this
  side, yellow `↑` newer (`palette.warning`), blue `↓` older (the theme's
  ANSI blue — the palette has no blue), red `≠` same timestamp but
  different content (`palette.danger`); identical rows stay plain. (The
  first version colored newer/older/≠ all orange under one "Different"
  swatch; that umbrella was dropped, since `≠` already is the "different"
  state.) The legend, row chips and the sync dialog use the same colors,
  and the counts read "N newer on left · N newer on right · N same time".
- List view gets a dedicated status column left of the icon: a solid,
  icon-sized chip with the glyph in bold. It stays visible on the cursor,
  hovered and marked rows (the old tint vanished on all three). The column
  appears in both panes as soon as compare starts (empty until results
  arrive) and stays for the whole session, even when every row is
  identical; the header's leading slot widens with it so the columns stay
  aligned. Compare rows no longer get the background tint; tag tints are
  unchanged.
- Grid view shows the same chip at the thumbnail's top-left corner.

### Progressive results

- On start, rows already on screen in both panes (expanded tree rows
  included) get a muted `?` pending badge. After listing, everything
  decidable from size/mtime gets its final badge at once; same-size,
  different-mtime files stay `?` while their contents are compared and are
  published in batches (throttled to ~150 ms). A folder stays `?` while any
  descendant is pending.
- Re-running on the same pane pair keeps the previous badges until the new
  listing is ready. The mode bar shows a `? Pending` legend entry and
  `Comparing… N left`, and Sync is ignored while a run is in progress so no
  undecided entry is skipped silently.

Relevant commits: `a4ac604`, `f8f545f`.

### Content check for same-size, different-mtime pairs

A size difference already proves the content differs, and same size plus
mtimes within tolerance is treated as identical. The one case metadata can't
decide — same size, different mtime (typically a copy that didn't preserve
timestamps) — is now settled by reading the files, when both roots are local
drives: identical content → `identical`, otherwise `↑`/`↓`.

- Compared in the native core (`waydir_files_equal`, ABI 18) byte by byte in
  1 MiB chunks, stopping at the first difference, called in batches of 32
  from an `FsWorkerPool` isolate so the UI never blocks and Cancel takes
  effect between batches.
- Skipped (treated as different, as before) when either root is a network
  path or sftp, and for cloud-only files — OneDrive placeholders with the
  `OFFLINE`/`RECALL_ON_OPEN`/`RECALL_ON_DATA_ACCESS` attributes — since
  reading them would trigger a download. A `subst` drive counts as local
  when its target is (`GetDriveType` already reports the target's type).
- On Linux, network detection is still only `/gvfs/`, so NFS/CIFS mounts
  would still be read.

### Ghost rows

A file that exists on one side only shows up in the other pane as a ghost
row: same name, greyed out and struck through, in the position it would
sort into (size/dates borrowed from the real file, so with the same sort
both panes list the same names in the same order). Ghosts are generated for
whichever folder each pane is showing.

- The cursor can land on a ghost. Quick Look there previews the real file
  on the other side; Sync with the cursor on a ghost in the active pane and
  nothing marked copies just that item.
- Ghosts never act like files: they can't be marked (excluded from
  `selectedEntries`, and any mark that reaches one is stripped
  immediately), opened, renamed, dragged, dropped onto or context-menued,
  and they're excluded from copy/move-to-other-pane's cursor fallback,
  thumbnails, folder-size scans, the terminal path insert and the command
  palette's file list.
- In tree view, recursive compare also shows ghosts inside expanded
  folders: the controller groups one-sided results by parent folder into
  `NavigationStore.ghostTreeChildren`, and `treeRows` merges them into
  each expanded folder's children (sorted with them). Before, ghosts
  appeared at the top level only.
- A folder that exists on one side only can be expanded in tree view as a
  ghost: its contents show as ghost rows from the comparison results, and
  nothing is read from disk for it (`toggleTreeFolder` and the tree load
  effect skip ghosts). It still can't be entered in list/grid view.
- Fixed while testing: a directory-watcher refresh re-derived the cursor
  index from the raw listing, which has no ghosts, so on a busy folder
  (OneDrive under a `subst` drive here) the cursor jumped back by the
  number of ghosts above it. Cursor and anchor are now re-found by path in
  the list that's actually displayed.

### Linked panes

While compare is active the panes move together:

- Sort: the right pane uses the left pane's sort. Changing the sort from
  either pane changes the left one; the right folder's remembered sort is
  never overwritten, and the right pane goes back to its own sort when
  compare ends.
- Scroll (both ways): scrolling either pane moves the other to the same
  offset. Offsets the view applies because of the link aren't reported
  back, so the two can't fight.
- Cursor (both ways): moving the cursor moves the other pane's cursor to the
  row with the same relative path (ghosts included), without touching
  marks — only while both panes show the same relative folder. It used to
  match by name, so in tree view a file inside a one-sided folder pulled
  the other cursor onto an unrelated file with the same name elsewhere.
- Folders (both ways): entering or leaving a subfolder takes the other pane
  to the same relative path, if it exists there.
- Tree expansion (both ways): expanding or collapsing a folder in tree view
  does the same for the matching relative path on the other side, at any
  depth, in top-level and recursive compare alike. Only the paths added or
  removed since the last change are propagated, so the sides can't
  ping-pong; folders that exist on the leading side only are propagated
  too and expand as ghosts on the other side. On start, the right pane's expansion inside the
  compare root is aligned to the left's (`ab19424`).
- The link is set up as soon as compare starts, not when the first result
  is published, so cursor, scroll, folder and tree follow already work
  while both sides are still being listed ("Comparing…", long for
  recursive or network compares). Until results exist, folder follow checks
  the follower pane's own listing and tree children for the target folder.
  Sync stays disabled until the run finishes (`d863fb6`).
- Limits: scroll follows by pixel offset, so rows can drift if only one
  pane has a search filter or hidden files differ. Compare still re-runs
  after a completed operation using the panes' current folders as the new
  roots, so syncing from inside a subfolder makes it the new compare root.

### Quick Look diff pairing

Covered under Quick Look above: the pair is found by relative path from the
cursor, with one marked file per pane as an explicit override.

### Sync summary instead of per-file conflict prompts

Sync used to enqueue plain copies, so the copy worker asked about every file
that already existed at the destination — even though the comparison had
already decided what to overwrite. Sync now builds a `CompareSyncPlan` (new
items, newer files and same-time-different files to overwrite, older files
skipped, with counts, sizes and destination groups) and shows it in a
dialog first: source → destination, per-category rows with status chips, a
scrollable item list and a total; Enter syncs, Esc cancels. The copies then
run with those overwrites pre-approved (`OperationStore.enqueueCopy`'s
`overwrite` set, `confirm: false` since the summary replaces the generic
confirmation). A conflict that wasn't in the plan — a file that appeared
after comparing — still prompts as usual.

Relevant commits: `aaa0ea5`.

Relevant commits: `1882923`, `d63eb9d`.

## Compare keys: F8 top level, Shift+F8 recursive

`F8` and `Shift+F8` each own one compare mode, instead of compare starting
recursive by default with the mode only reachable from the bar's **Recursive**
button:

- `F8` starts (or stops) compare at the top level only.
- `Shift+F8` starts (or stops) compare recursing into subfolders.
- Pressing either while compare is active just exits compare; the mode is
  chosen at start. The **Recursive** button in the compare bar still toggles
  the mode live on an active comparison.
- The activation-time force-off for network roots (UNC/mapped/sftp) is gone:
  the mode now always follows the key, so an explicit `Shift+F8` on a slow
  share really does walk it — the running Cancel control / `Esc` is the
  escape hatch, same as opting in via the button.
- The command palette's Compare entry is unchanged (no mode argument, keeps
  the last-used mode).

New reassignable shortcut `compare_recursive` (default `Shift+F8`) in the
Panes group.

Relevant commits: `ab5204a`.

## Windows Terminal integration

- The terminal shell picker offers installed Windows Terminal profiles
  directly, not just raw shell executables.
- Fixed: `%VAR%` references inside a Windows Terminal profile's commandline
  weren't expanded before launch.

Relevant commits: `20f44fd`, `4cdab3a`.

## SFTP reliability fixes

- Reconnect and re-prompt for credentials when an SFTP session drops instead
  of leaving the pane stuck.
- Reconnect works even from a fully-evicted session, and retries on app
  resume.
- Concurrent reconnect attempts for the same root are coalesced instead of
  racing.
- Symlinked directories now resolve correctly when listing over SFTP.

Relevant commits: `550baa7`, `b273adc`, `e92c5b5`, `c5ec4d4`.

## Other fixes

- Changing the sort key now preserves the prior sort order as a tiebreak
  instead of resetting it.
- Fixed: permanently deleting a directory that's actually a reparse point
  (e.g. a cloud-sync client's placeholder folder — OneDrive-style Cloud
  Files API, `IO_REPARSE_TAG_CLOUD*`) could fail. `Link.delete()` assumes
  symlink semantics that don't apply to these; it now falls back to
  `Directory.delete(recursive: false)`, which is safe for a genuine
  symlink/junction too — Windows never deletes a reparse point's target
  through that call, only the reparse point itself.
- Right-clicking the "Date modified"/"Date created"/"Date added" column
  header now offers a "Recent dates relative" toggle directly, instead of
  only being reachable through Preferences → Appearance.
- Reload (Ctrl+R, toolbar button, context menu, command palette) during a
  recursive or content search reruns the search, so files added or removed
  since show up; previously only the folder listing was reloaded and the
  results stayed as they were. Ctrl+R also works while the search box has
  focus. Refreshes Waydir does by itself after a copy/move still only
  update the results in place, without restarting the search.

Relevant commits: `3b121a8`, `77554de`, `c9d8882`, `ebded6d` (reload during
search).

## Directory copy: native scan, deep-copy through reparse points

Copy's pre-scan (building the file list, totals and conflict list before any
bytes move) now goes through `waydir_core`'s parallel Rust walker instead of
a sequential Dart `listSync`/`statSync` recursion — `waydir_enumerate` gained
a `with_stat` parameter that fills in real size/mtime (free on Windows,
where `FindNextFileW` already returns it during enumeration; one extra stat
per entry elsewhere), reusing the same metadata-fill code the directory
lister already had. Bumped the native ABI to 17 since the FFI signature
changed. When the destination doesn't exist yet, conflict detection is
skipped entirely — nothing there could conflict.

Symlinks, junctions and cloud-sync placeholder folders (e.g. OneDrive-style
Cloud Files API reparse points) encountered while copying are now resolved
through and deep-copied — the real content underneath, not a recreated
link — matching how the pre-scan itself now walks (`follow_links(true)` on
the native side, which correctly stops infinite loops via `walkdir`'s
file-id cycle tracking). Fixed a bug this surfaced: `File.copy()` (Dart's
async copy path) doesn't follow reparse points and throws
`PathNotFoundException` even though the source genuinely resolves — copying
a reparse point now always forces the synchronous read/write path, which
handles it correctly.

Measured no improvement scanning a directory on a cloud-sync-backed drive
mounted as a local drive letter — the bottleneck there is the sync client's
own network latency per item, not scan-side CPU/algorithm cost, so no
client-side scan optimization helps. For that case the plan is a separate
feature: launching `robocopy` (Windows) / `rsync` (Unix) in the built-in
terminal instead of using Waydir's own copy engine — see below.

Relevant commits: `8404fee`, `f9c874f`.

## Bulk copy via the built-in terminal (robocopy/rsync/scp)

For copies where Waydir's own engine isn't the right tool — chiefly SFTP and
cloud-sync-backed drives, where the bottleneck is per-item network latency no
client-side algorithm can fix — a context menu item builds and inserts a
`robocopy`/`rsync`/`scp` command line into the built-in terminal instead,
after an options dialog to pick flags and confirm the destination. The
command is inserted but *not* run (no auto-`Enter`) so the user can review or
edit it first.

- Tool choice: `scp` whenever either side is an `sftp://` location, otherwise
  the platform default (`robocopy` on Windows, `rsync` elsewhere) — neither
  robocopy nor rsync understands Waydir's own URI scheme.
- Multi-selection is supported: rsync/scp take multiple source arguments in
  one call; robocopy (one source directory per invocation) becomes multiple
  `&&`-chained calls, one per selected folder plus one per group of selected
  files sharing a parent directory.
- robocopy specifically forces `cmd.exe` as the terminal shell regardless of
  the user's configured default profile — its `/E`-style flags get mangled
  as Unix paths under Git Bash/MSYS syntax.
- `LocationUri.path` strips the URI's leading `/`, so building an
  `user@host:/remotePath` scp spec has to re-add it manually, or scp treats
  the remote path as relative to the login's home directory instead of
  absolute.
- The context menu's tool label and the dialog's chosen tool both derive
  from one shared "what's the effective destination" helper, so an
  upload-to-sftp case can't show a stale "robocopy" label while actually
  running `scp` underneath.

Relevant commits: `bb770dc`.

### Moved into a plugin: `send-to-terminal`

The built-in version above was removed (`bulk_copy_command.dart`, its
dialog and strings) and replaced by a plugin API plus an example plugin, so
the command lines are user-defined instead of a fixed robocopy/rsync/scp
choice.

- API: `waydir.terminal({ input, cwd, shell, run })` (Rust `plugin.rs`
  emits a `terminal` effect; `_runPluginTerminal` in `menus.dart` opens a
  terminal tab in the active pane's slot and types `input`, pressing Enter
  only with `run = true`). `cwd = "~"` is the home folder, which scp needs
  when the pane itself is on sftp (Lua has no `os.getenv`).
- Plugin: `docs/examples/plugins/send-to-terminal/`. One JSON file per
  template next to `init.lua` (id = file name, sorted by it;
  `manifest.json` is skipped); each becomes an
  entry in a "Send to terminal" context submenu. A template is a `command`
  string with `{paths}` / `{dest}` / `{dir}` placeholders (per item with
  `each`: `{path}` / `{name}` / `{parent}`), or names a `builder` for what
  a string can't express: `robocopy` (folders vs. loose files, `cmd.exe`)
  and `scp` (`user@host:/path`, `-P` for a non-22 port), both in Lua with
  `flags` from the JSON. `{dest}` is the other pane's folder. Fields are in
  the plugin's `README.md`.
- Where templates live went through three steps: a Lua table in
  `init.lua` (editing code, and copying the example over drops your edits),
  then one JSON list (still one shared file), then one file per template,
  which is what stayed: adding or removing a template is adding or
  deleting a file, and updating the plugin replaces only the shipped files.
  Preferences was not used because a list editor would need new settings
  UI.
- Loading the files at registration needed two more API members:
  `waydir.plugin_dir` (also at load time, when there is no `ctx`) and
  `waydir.json_decode` (the sandbox has no JSON). A broken or incomplete
  file is skipped with a log line instead of failing the whole plugin.
- Quoting follows the machine: cmd style when any path involved is a
  Windows path, POSIX otherwise. The OS is guessed from paths because a
  plugin can't ask for it, so `os = "windows"` / `"unix"` templates refuse
  to run (toast) on the other kind; the example still lists all four.
- No options dialog any more: the flags are in the template, and the
  command is typed without Enter, so the terminal is where it gets edited.
- The old command-builder tests became
  `test/integration/plugins/send_to_terminal_test.dart`, which runs the
  plugin through the real Lua runtime.

Relevant commit: `2491f3a`.

## Drive-type icons on pane tabs

A pane tab's icon reflects what kind of location it's currently showing,
instead of always being a plain folder: `usb` for a removable drive,
`treeStructure` for a network drive/UNC/mapped share, `desktopTower` for an
`sftp://` connection, and `folder` (unchanged) for a regular local folder.
On Windows, a small muted drive-letter badge (e.g. `C`) sits next to the
icon too, since the icon alone doesn't say *which* local/removable/network
drive a tab is on.

Classification reuses the same drive list (`DriveStore`, already computed
for the sidebar) rather than re-deriving removable/network detection, so it
stays correct without new native calls per tab.

Relevant commits: `28cf621`.

Tabs browsing an archive (the archive itself or any folder inside it) show
`fileArchive` (a file with a zipper) instead. It's checked after `sftp://`
and `smb://` URIs but before network paths and drives, so an archive on a
network drive shows the archive icon, with the drive-letter badge still
saying which drive. Detection reuses `ArchivePath.resolve`, which only
stats path segments whose name looks like an archive, so a folder named
`foo.zip` stays a plain folder. `fileArchive` was added to
`WaydirIconsRegular`; the bundled Phosphor font already had the glyph.

Relevant commits: `ad8bdfc`, `281f8c1`.

## Drive space as numbers in the sidebar

Each drive under Devices shows `used / total` (e.g. `350.6 GB / 952.8 GB`)
in a muted caption line between its name and the usage bar, so the numbers
are visible without hovering for the tooltip. The row is 48 px tall instead
of 40 to fit it. `formatBytes` now switches to TB from 1024 GB, so large
disks read `5.4 TB / 7.3 TB` rather than `5537.5 GB / 7452.0 GB` (this
applies everywhere sizes are shown).

## Embedded terminal reliability fixes

- Fixed: a terminal tab stayed open even after its shell process had
  already exited (e.g. typing `exit` in `cmd.exe`). The native pty session
  only tracked liveness via the reader thread hitting EOF, which on
  Windows never happens just because the child process exited — ConPTY
  doesn't close the master's read side on its own. Liveness now also polls
  the child process's own exit status directly.
- Fixed: a bare `Ctrl+A` inside the terminal was always hijacked into
  "select all terminal text" (for copy), silently eating the keystroke
  shells almost universally bind to "move to start of line"
  (readline/emacs convention) — a real fix, not a niche one, since this
  fires by default on Windows/Linux (`terminalCopyPasteMode` defaults to
  the mode where Ctrl+C/V/A all use the bare modifier there). Select-all
  now always requires the shift-augmented combo (`Ctrl+Shift+A` /
  `Cmd+Shift+A`) regardless of that setting, matching how copy/paste
  already degrade gracefully instead of unconditionally claiming the key.
- Fixed: `Ctrl+[`, `Ctrl+\` and `Ctrl+]` produced no input at all — the
  terminal's `CtrlInputHandler` only translated `Ctrl+A`..`Z`. They now send
  ESC, FS and GS.

Relevant commits: `23459d7`, `b1928f2`.

## Fixed: archive browsing and copying on Windows

How archives work, for reference: browsing never extracts anything — each
listing reads the archive's index in an `FsWorkerPool` isolate and builds
virtual entries (tar.gz/bz2/xz are decompressed in memory each time).
Extraction to `%TEMP%` happens only when real files are needed: opening an
entry extracts just that file to `waydir-archive\`, copying/moving out
stages the selection under `waydir-archive-stage\<timestamp>\` and then runs
a normal copy, and editing inside an archive (rename/delete/add) extracts
the whole thing, changes it and repacks. Formats: zip family (zip, jar,
war, apk, xpi, whl, crx, epub), tar, tar.gz/tgz, tar.bz2/tbz, tar.xz/txz.

Three Windows-only bugs, all separator or handle related:

- Folders from the second level down listed as empty (e.g.
  `mergers-windows-x86_64.zip\share\icons`): the path inside the archive is
  built with `\`, while archive entries always use `/`, so the level filter
  never matched once the inner path had a separator. The listing now
  normalizes the inner path first.
- F5 (and any copy/move out of an archive) failed: the staged source path
  was built with `/` (`…\waydir-archive-stage\123/b`), and the copy engine
  took everything after the last `\` — `123/b` — as the item name. Folders
  landed inside an extra timestamp-named folder level; files failed. Staged
  paths are now built with `package:path`.
- The archive file stayed open: zip/tar were decoded from an
  `InputFileStream` that was never closed, so Waydir kept the archive
  locked (can't be deleted or overwritten elsewhere) and leaked a handle per
  listing/extraction. Every read now closes its stream when done.

Relevant commits: `2841b3f`.

### Archive temp cleanup

Staged copies and opened entries used to stay in `%TEMP%` forever (about
400 MB had piled up here). Each Waydir process now keeps them under its own
PID subfolder — `waydir-archive-stage\<pid>\` and `waydir-archive\<pid>\` —
and holds an exclusive lock on `waydir-archive-stage\<pid>\.session.lock`
while it runs.

- On exit (a normal window close, via `AppLifecycleListener.onExitRequested`)
  the process deletes its own two folders. An entry still open in another
  app may fail to delete; it's picked up by the next startup.
- On startup, folders whose lock is no longer held (a crash, a killed
  process, or the pre-PID layout) are deleted; folders of other instances
  still running are left alone, so two Waydir windows can't delete each
  other's in-flight staging.
- A file opened from an archive is a temporary copy: edits to it were never
  written back into the archive, and closing Waydir now deletes it.

### Immediate notice when copying out of an archive

Copy/move/duplicate sources inside an archive are extracted before the real
task is queued, which on a large archive took long enough that F5 looked
ignored. The operations panel now shows an "Extracting N items from
archive" row (with a start notification) as soon as the command is issued;
it's replaced by the normal copy/move task once staging finishes, or marked
failed with the error. Cancelling it abandons the transfer — extraction
runs in a worker and can't be interrupted, but nothing gets copied.

Relevant commits: `35c52f9`.

### Password-protected zips

Browsing an encrypted zip always worked (its file list isn't encrypted), but
copying, extracting or opening anything inside one failed with "Filter error,
bad data" because no password was ever passed to the decoder.

- Whenever an operation needs the contents — copy/move out (F5, F6, paste,
  drag), Extract, opening an entry with Enter — each zip involved is checked
  for the encryption flag, and a password dialog appears once per zip per
  operation (copying ten files out of one zip asks once). The password is
  checked before anything runs by decrypting the smallest encrypted entry
  and comparing its CRC; a wrong one asks again, Cancel abandons the
  operation. Passwords aren't kept after the operation.
- ZipCrypto and AES both work (`archive` 4.x decodes them). 7z/rar aren't
  supported by Waydir at all; Quick Look and editing inside an encrypted
  zip (rename/delete/add) don't take a password yet.
- Encrypted zips are visible as such. A local zip whose central directory
  has any encrypted entry gets a small lock badge on its icon in list, tree
  and grid (`FileEntryIcon`, checked in the worker pool, cached by
  `path:modifiedMs`). Inside an archive, each encrypted entry shows a lock
  icon instead of its extension icon — `ArchiveReader` now reads the zip
  central directory itself (`_listZipEntries`) because package:archive
  doesn't expose the per-entry flag (general purpose bit 0), so mixed zips
  show correctly. Listing still needs no password.
- Compress can create password-protected zips: the Compress dialog shows an
  optional password field for ZIP only, passed to `ZipEncoder(password:)`,
  which encrypts every entry with AES-256. 7-Zip reads these; Info-ZIP
  `unzip` doesn't. A password with a tar format is rejected before staging
  (`archivePasswordUnsupported`).

Relevant commits: `c5c9ae5`, `5f011f9`, `2209c4d`, `0d4eccb`.

### Extract to the other pane

In dual-pane mode the Extract submenu adds "Extract to Other Pane" and
"Extract to `<name>/` in Other Pane" ("…Each to Its Own Folder in Other
Pane" with several archives selected), extracting into the folder the
other pane is showing.

### Dropping from 7-Zip

Dragging files out of 7-Zip File Manager into Waydir produced an empty
`7zE…` folder instead of the files (and never asked for a password).
7-Zip hands out a path inside a fresh temp folder during the drag and only
extracts into it — prompting for a password if needed — when the drop
target reads the data *after* the drop; once the drag ends it deletes the
folder again. Two problems on Waydir's side:

- `super_native_extensions` (the native half of `super_drag_and_drop`)
  reads the dropped file list once on drag-enter and caches it in its
  Windows data reader, so the drop reused the empty placeholder and 7-Zip
  never extracted. It's now vendored in `third_party/super_native_extensions`
  (via `dependency_overrides` in `pubspec.yaml`) with one change:
  `PlatformDataReader::reset_cache()` (`rust/src/win32/reader.rs`) called
  from `on_drop` (`rust/src/win32/drop.rs`), so the file list is read
  fresh at drop time. The Dart half had the same problem: `DataReader`
  (`lib/src/reader.dart`) caches its item list from drag-enter, and 7-Zip
  lists only one item until the drop, so a multi-file drop gave readers to
  the first item only and only one file was copied. `DropEventImpl`
  (`lib/src/native/drop.dart`) now calls the new
  `DataReader.refreshItems()` when the event carries more items than the
  cached list. Re-apply both changes when upgrading the package.
- Waydir only queued the copy during the drop, and by the time it ran
  7-Zip had deleted its temp folder. External drops whose paths are inside
  the system temp folder are now copied into Waydir's own staging folder
  (`waydir-archive-stage\<pid>\drop-…`) before the drop returns, and the
  normal copy runs from there.

Because the vendored crate no longer matches the upstream hash, cargokit
can't use its precompiled binaries and builds it from source, which
requires **rustup** (a bare `cargo` isn't enough).

Relevant commits: `e850120`, `fd80553`.

## Fixed: renaming a file could select an unrelated file and scroll to it

Waydir remembers each folder's selection/cursor across visits
(`rememberFolderState`, on by default) and restores it whenever a folder is
loaded — but it was restoring on *every* load, including a plain same-folder
refresh, not just a genuine fresh navigation into the folder. Renaming a
file in a folder you'd visited before (with something else selected there
previously) raced the rename's own correct new-selection against that stale,
unrelated remembered one — and the stale one could win, taking the cursor
(and the list's scroll position) with it.

Fixed by only restoring a remembered folder selection when the current view
genuinely has nothing selected yet (empty selection, no cursor) — which is
true for a fresh navigation (the feature's actual intended case) but not for
a refresh of a folder you're already actively working in.

Relevant commits: `00ac0de`.

## Fixed: "delete permanently" keybind, and a stale Preferences hint

`delete_permanent` was bound to `Ctrl+Delete`, not the real Windows standard
(`Shift+Delete`) — and the Preferences hint text for the separate (and, it
turns out, non-functional) `deleteKeyBehavior` setting already claimed
*"Shift+Delete always deletes permanently"*, a promise the actual binding
didn't keep. Rebound `delete_permanent` to `Shift+Delete` to match both the
real Windows convention and that existing hint text.

Also found along the way: `deleteKeyBehavior` (Preferences → General →
"Delete key behavior", a "Move to Trash" / "Delete Permanently" choice) is
persisted but never actually read by the delete dispatch — bare `Delete`
always moves to Trash regardless of this setting. Not wiring it up for real
this round (kept as future scope); just reworded the hint text to stop
over-promising, since it previously described `deleteKeyBehavior` as
controlling the bare Delete key's default action.

Relevant commits: `d3ca1be`.

## Keyboard-oriented cleanup: Escape/Enter across everyday-workflow dialogs

Waydir bills itself as keyboard-driven, but several dialogs used during
ordinary, frequent file-management work (compress, checksum, multi-rename,
select-by-pattern, open-with, bulk-copy) were built with a raw `showDialog`
instead of the shared `showCustomDialog` machinery, and so silently lacked
its `Escape`-to-cancel / `Enter`-to-confirm handling — a `Tab` off the
autofocused text field (e.g. onto a checkbox or dropdown) left you with no
keyboard way to close the dialog at all. Deliberately scoped to the dialogs
that come up during everyday work, not settings/help dialogs — those are
rare enough that requiring the mouse there is an acceptable tradeoff, per
the actual design goal (efficient common operations, not "every widget must
be keyboard-reachable").

Extracted the key handling `showCustomDialog` already had into a reusable
`DialogKeyBindings` widget (`lib/ui/dialogs/dialog.dart`) — wraps a dialog's
content and calls `onConfirm`/`onCancel` for `Enter`/`Escape` regardless of
which control inside currently has focus — and refactored
`showCustomDialog` itself to use it too, instead of duplicating the logic.
Applied it to the six dialogs above (two of which had grown their own
ad-hoc, Escape-only version of the same thing independently).

Relevant commits: `0cbb0c5`.

## File selection: anchor-free cursor/mark model, dired commands

Reworked the file list's selection system from scratch around a private draft
spec (`selection-spec.md`, not committed — personal design notes). Core idea:
state is only ever **cursor** (a position) and **mark** (a path-keyed set) —
no invisible "anchor" the old Shift+click/Shift+arrow range logic depended on.
Every operation's result is derivable from what's currently on screen (the
existing marks, the current cursor) plus the key/click just made, never from
unseen history.

- **Keyboard**: arrows/Home/End/PgUp/PgDn move the cursor only, never
  touching marks. `Shift`+move **paints** the range between the old and new
  cursor position, excluding the destination cell (which the cursor's own
  highlight already indicates) — so one press changes exactly one item.
  "Paint" rather than toggle: the mode (mark vs. unmark) is decided once,
  from whichever cell the cursor was on when the `Shift`+move session began,
  and stays locked until a plain (unmodified) move ends the session — so a
  session paints a uniform run even if it sweeps back over a cell whose mark
  state doesn't match, rather than punching a hole in it. Tried a pure
  per-cell toggle first; it technically matched the "no anchor" philosophy
  (fully derivable from the current cursor+marks, no session state) but felt
  wrong in practice — sweeping back over ground you'd already marked could
  unmark it, and reversing direction produced results that needed real
  thought to predict. `Ctrl` always means "bigger step" (page-sized,
  mirroring text editors' `Ctrl`+arrow = word) rather than changing what the
  paint does — so `Ctrl+Shift`+move is the same paint, just over a
  page-sized range. Painting still fires (on the current cell) even when the
  cursor can't actually move because it's already at the top/bottom of the
  list; holding the key down doesn't keep re-applying it once stuck (only a
  fresh, non-repeat press does, and it's a no-op anyway since the mode is
  already locked).
- **Mouse** (superseded — see "Mouse click model" below for the current
  behavior): click originally toggled the clicked item in place (`Ctrl`+click
  a deliberate alias); `Shift`+click toggled the *inclusive* range between
  the cursor and the click. Right-click always moves the cursor to the
  target (previously did nothing when the target was already marked) —
  this part is unchanged.
- **Rubber-band**: `Shift`+drag only (can start even on top of an item — the
  row's own drag-and-drop recognizer backs off via a `HardwareKeyboard`
  Shift-check so it doesn't compete for the gesture). Also paints rather
  than toggles: the mode is decided once, from whichever item (if any) was
  under the pointer when the drag started, and every frame recomputes
  `snapshot ∪ (paths currently in the rectangle)` (mark mode) or
  `snapshot − (paths currently in the rectangle)` (unmark mode) fresh from
  the drag-start snapshot — so shrinking the rectangle back always restores
  whatever was marked before the drag, same reversibility the earlier
  toggle/XOR version had, just without toggling individual cells. Starting
  on empty space always means mark mode (there's no origin cell to read a
  mode from). `Ctrl`+drag isn't used for selection at all (reserved for the
  OS's usual "copy" D&D connotation).
- **Visual**: the cursor's row/tile gets its own highlight (a background tint
  plus an outline, reusing `AppColors.accent`/`bgHoverStrong`) independent of
  the mark's highlight, so cursor-only, mark-only, and both-at-once are all
  visually distinguishable — previously only marks were painted, so arrow-key
  navigation with nothing marked was invisible.
- **dired-style single-letter commands** (`m`/`u`/`t`/`Shift+u`/`Shift+c`/
  `Shift+r`/`Shift+d`): mark/unmark-and-advance, invert selection, deselect
  all, copy/move to the other pane (same as `F5`/`F6`), delete. These
  repurpose the existing "Type-ahead jump" setting (Preferences → General) as
  a mode switch rather than adding a new one: **on** (the original default)
  keeps today's first-letter-jump-to-file behavior for every letter; **off**
  disables that jump entirely and turns on these seven commands instead —
  avoids the two features permanently fighting over the same keys.
  `Shift+r` specifically checks the mark count: exactly one (or none) does an
  in-place rename (same as `F2`), two or more does the `F6` move-to-other-pane
  — a single rename target doesn't have an "other pane" destination that
  makes sense.
- Fixed along the way: the copy/move confirmation dialog said "Move
  \"x\" *here*?" with no indication of where "here" was — fine for a
  drag-and-drop drop (you can see the drop point) but meaningless for a
  keyboard-triggered `F5`/`F6`/dired transfer. Now shows the actual
  destination path. Also fixed: `deselectAll()` (bound to `Esc` and
  `Shift+u`) and `closeSearch()` both reset the cursor position to "none" as
  a side effect, even though neither actually changes what's in the list —
  the next arrow press after either would jump to the very start/end of the
  list instead of stepping from wherever the cursor visibly was.

Relevant commits: `64a9187`, `efa780a`.

## Runtime-switchable keyboard/mouse selection scheme

Preferences → General → "Keyboard & Mouse" → "Keyboard & mouse selection
scheme" switches the file list between the personal redesign above and a
faithful reproduction of `origin/main`'s original anchor-based model —
useful for comparing the two, or just falling back if the redesign ever
gets in the way. Takes effect after restarting Waydir (changing it shows a
toast saying so); a live switch would need every relevant method threaded
with a scheme check, which is a real ongoing maintenance cost for no benefit
over "pick a mode and restart."

- `SelectionController` is now an abstract base with two concrete
  implementations, `PersonalSelectionController` and
  `UpstreamSelectionController`, chosen once when `NavigationStore`
  constructs its controller. `UpstreamSelectionController` is ported
  near-verbatim from `git show origin/main:lib/features/navigation/selection_controller.dart`,
  including its quirks — e.g. `_applyCursorMove` reads `HardwareKeyboard`
  directly instead of the app's own `AppShortcuts` modifier helpers (an
  existing upstream inconsistency, not "fixed" here since the whole point
  is fidelity), and a Shift+move that extends the selection from an
  *unmarked* cursor cell can grow the mark set without actually moving the
  cursor (upstream returns from inside a `batch()` before reaching the
  `cursorIndex.value = next` line in that specific case).
- The `anchorIndex` signal the original redesign removed is back on
  `NavigationStore`/`SearchController`, unconditionally maintained
  alongside `cursorIndex` everywhere it used to be — harmless under the
  personal scheme (nothing reads it), required under upstream's. The one
  exception is `closeSearch()`: upstream resets the cursor to "none" there,
  but the personal scheme deliberately doesn't (a fixed bug, see above), so
  that one specific reset stays scheme-gated instead of unconditional.
- `RubberBandLayer` also branches per-scheme (checked once at build, not
  read live): upstream's drag can't start on top of a row and has no
  Shift requirement at all, reading Ctrl at fire-time for additive-vs-replace
  against the live rectangle; the personal scheme keeps its Shift-gated,
  snapshot-based paint model.
- dired commands (`m`/`u`/`t`/etc.) and the type-ahead-setting gating that
  gives them a keyboard slot are unaffected by this toggle — they work the
  same regardless of which arrow-key scheme is active.

Relevant commit: `281790b`.

## Quick Look: cursor vs. marked targeting, tree view arrow-key expand/collapse

Quick Look used to decide what to show from an inconsistent mix of the
marked selection and the cursor position (marks took priority for "2+
marked" and "1 marked folder", silently falling back to the cursor
otherwise) — confusing under the anchor-free cursor/mark model above, where
the cursor and the marks can legitimately point at different rows.

- **Space** always previews whatever the cursor is on, regardless of marks.
- **Shift+Space** previews the marked selection instead (one marked file
  shows that file; 2+ shows the multi-file properties view); a no-op with
  nothing marked.
- Either key also closes Quick Look while it's already open (previously
  only plain Space did).
- Right-click "Properties" goes through an explicit `useMarkedSelection`
  flag on `showQuickLook` instead of relying on the same implicit priority
  Space/Shift+Space used to share. It now follows the general target rule
  (the marks, else the cursor item — see "One target rule" below), so with
  nothing marked it shows the cursor item rather than the current folder.

Tree view (`fileViewMode: 'tree'`) also gained the standard VSCode/Explorer
arrow convention, alongside the existing `Ctrl+Enter` toggle
(`toggleTreeCursorFolder`): **Right** expands a collapsed folder at the
cursor, or — if already expanded — moves the cursor down into its first
child; **Left** collapses an expanded folder, or — if already collapsed, or
the cursor is on a file — moves the cursor up to its parent folder.

Found and fixed while testing the above: `NavigationStore.cursorEntry` read
the flat, non-tree `visibleFiles` list directly instead of the tree-aware
`_selectionFiles` getter every other cursor-consuming path already used
(the tree's own visual highlight, `SelectionController`). Harmless while
Quick Look mostly targeted marks, but once Space always targets the
cursor, opening Quick Look in tree view with any folder expanded could show
a completely unrelated file — `cursorIndex` was being read against two
different lists (the flat top-level list vs. the tree's flattened rows)
depending on which code path touched it.

Relevant commit: `94334d0`.

### Expand one more level, collapse all

Two tree-view commands, in the View menu, the command palette and
Keybindings (`tree_expand_level`, `tree_collapse_all`). They are off in list
and grid view.

- **Expand one more level** (Ctrl+Shift+→) expands every collapsed folder at
  the shallowest depth that still has one. Pressing it again goes one level
  deeper. A tree with some folders already open is first evened out at that
  depth.
- **Collapse all** (Ctrl+Shift+←) closes every folder. A cursor inside a
  folder moves to the top-level folder that contained it.
- In a linked compare both commands carry over to the other pane.
- Holding the key down does not repeat, so a long press can't run away into
  a deep tree.

Children of many folders are now listed together and shown in batches every
100 ms. Before, each finished folder rebuilt and re-sorted the whole tree.
The tag lookup is split into chunks, because SQLite limits the number of
variables in one query.

## Mouse click model: click moves the cursor, Ctrl+click marks

Plain click no longer toggles a mark at all — it's now the mouse equivalent
of an arrow key, moving only the cursor and leaving every mark untouched.
Ctrl+click takes over the old plain-click behavior (toggle the clicked
item's mark in place).

This was a deliberate follow-up after living with the original click-toggles
model: a first click most often means "look at this," not "mark this," and
having it move the cursor only — consistent with every keyboard cursor
move — turned out to feel more natural than the original toggle. Right-click
and dired commands (`m`/`u`/`t`/etc.) are unaffected.

**Shift+click: anchored range end.** Shift+click was first made a no-op (the
zero-drag case of Shift+drag's rubber band), which turned out unintuitive —
it should mean "end of a range". It now works like Explorer's, but in the
same paint style as Shift+arrow and Shift+drag:

- The first Shift+click of a session fixes the origin at the cursor and
  snapshots the marks; mark vs. unmark is decided once, from the origin
  cell. The range is inclusive of both ends, and the cursor moves to the
  clicked item.
- Each further Shift+click recomputes `snapshot ∪ [origin..click]` (or `−`
  when unmarking) from that snapshot, so overshooting and then Shift+clicking
  back toward the origin shrinks the range and restores what was outside it.
- The session ends on anything else that changes the cursor or the marks (a
  plain click, an arrow key, ...) — detected by checking the marks and cursor
  are still exactly what the last Shift+click left, rather than hooking every
  method — so the next Shift+click starts from wherever the cursor is.
- Shift+drag's rubber band is unchanged: a drag never fires the row's tap.

**Hover highlight yields to the keyboard.** In the list, grid and tree views,
the mouse-hover highlight looked too much like the keyboard cursor, especially
when the list scrolls under a stationary pointer. Any non-modifier key now
hides it, and real pointer movement brings it back (`PointerHoverStore`,
listening globally via `HardwareKeyboard` and a pointer-router global route).
Modifier keys don't count, so holding Shift for a Shift+click keeps the
highlight.

Also fixed: tree view's Left (ascend to the parent folder) went through
`jumpToIndex`, which in the personal scheme replaces the marks with the
target — so it wiped your marks. It now only moves the cursor.

Relevant commits: `5ec5722`, `3637e0b`.

## Grid view: marked vs. cursor tiles

In grid view a marked tile and the cursor tile were hard to tell apart:
both got a slightly different background plus a faint accent border, and
in most built-in themes `bgSelectedMuted` (marked) and `bgHoverStrong`
(cursor) are nearly the same color. They now use separate cues, mirroring
list view (left accent bar = mark, outline = cursor):

- Marked: an accent-tinted background plus a check badge in the tile's
  top-left corner (the whole tile — thumbnail, name and caption — not the
  thumbnail). The compare status chip sits on the thumbnail's own corner,
  so the two don't overlap at the default size.
- Cursor: a 2px accent outline, drawn as a foreground decoration so it
  doesn't shift the tile's layout.
- Both: tint + check + outline.

Relevant commits: `63e4640`, `8b890f1`.

## Grid thumbnails preserve aspect ratio

Both image thumbnails and generator-produced thumbnails in the file grid
used `BoxFit.cover` inside a fixed square tile, center-cropping anything
that wasn't already square. Switched to `BoxFit.contain` — but that alone
wasn't enough: `cacheWidth`/`cacheHeight` were both set to the same square
value, which forces `Image`'s decoder to squish the source to that exact
(non-aspect-preserving) pixel size *before* `fit` ever gets a chance to lay
it out, so the image would still look distorted despite `contain`. Fixed by
dropping `cacheHeight` and keeping only `cacheWidth` as a decode-size cap —
letting the decoder scale the other axis proportionally, preserving the
source's real aspect ratio all the way through.

Relevant commit: `e9af4e5`.

## Resize edges no longer swallow scrollbars

The widened resize hit areas (`bf84058`, above) overlapped the vertical
scrollbars sitting flush against the same edges, so grabbing a scrollbar
near a boundary often started a resize instead. Three separate edges, three
different fixes:

- **Dual-pane divider** (`PaneDivider`): its 18px hit area was centered on
  the boundary, reaching 9px into the left pane — fully covering that
  pane's 6px scrollbar gutter, and since the divider is the topmost `Stack`
  child with an opaque hit-test, the scrollbar underneath never saw the
  pointer. The reach is now asymmetric: 0px into the left pane, all 18px
  into the right pane (which has no scrollbar near its left edge), so the
  total grab width is unchanged.
- **Sidebar resize handle**: its whole hit area sits on the sidebar's own
  side, right over the sidebar's scrollbar, and it lives in a local `Stack`
  inside the `Row`'s sidebar slot, so it can't reach into the pane area the
  way the divider does without lifting its drag state up a level. Narrowed
  from 16px to 4px instead.
- **Window's left/right outer edges**: these are resolved natively
  (`WM_NCHITTEST` in `windows/runner/window/window.cpp`) before Flutter
  ever sees the click, so no Flutter-side change can let a scrollbar win.
  Rather than narrowing the margin's width (a compromise that still
  partially overlaps), the left/right straight edges now only resize when
  the cursor is level with the fixed-height, scrollbar-free chrome: the top
  100px (title bar 32 + tab strip 30 + location bar 38) or the bottom 22px
  (status bar). In between — the file list body, where scrollbars live —
  the click falls through to Flutter. Corners and top/bottom edges are
  unchanged. Those heights are hardcoded in the C++ to mirror the Dart
  widgets, so they need updating if those bars' heights ever change.
- Found while doing this: the native file must stay pure ASCII — an em dash
  in a comment tripped MSVC's C4819 (code page 932) warning, which this
  build treats as an error.

Relevant commit: `aac3153`.

## Right pane survives toggling dual-pane mode

Turning dual-pane mode off (`F9`) used to dispose the right pane outright,
and turning it back on created a fresh one at the left pane's current path —
losing its tabs, history, selection and scroll position every time. The
right `PaneStore` is now parked instead of disposed and reused on the next
`enterDual()`, so it comes back exactly as it was. This also applies when
dual-pane mode is entered implicitly (opening in, or moving a tab to, the
other pane): the new tab joins the right pane's existing tabs.

The parked pane is also included in session persistence, so restarting
while in single-pane mode keeps the right pane's tabs too (paths only, like
every restored tab — not history or selection). On restore, saved right-pane
tabs with dual-pane mode off are parked rather than loaded into the visible
pane list. A parked pane keeps watching its folders, same as when it's
visible.

Relevant commit: `9d35bd0`.

## Grid thumbnails in SFTP folders (per-tab toggle)

Remote folders never showed grid thumbnails (each one costs network
traffic). They can now be turned on per tab, on demand: **View → Remote
Thumbnails (This Tab)**, the command palette, or the tab's own right-click
menu (only shown on `sftp://` tabs, and toggles that tab even if it isn't
active). It's a `remoteThumbnails` signal on the tab's `NavigationStore` —
not persisted, so new tabs and restarts start with it off.

- **Images**: downloaded by a new `RemoteThumbnailCache` into the
  generator cache folder (so they survive across tabs and restarts, and
  are wiped by the generators "Reload" button like the rest of that
  cache). Up to 20 MB per file, at most 2 at a time.
- **Generators**: get the `sftp://user@host:port/...` URI as `%INPUT%`,
  exactly as Quick Look already did. Found while doing this: Quick Look's
  video previews over SFTP were already working — scoop's ffmpeg is built
  with libssh, reads `sftp://` URLs itself (authenticating with its own
  keys/agent, not Waydir's session) and fetches only the byte ranges it
  needs. Tools without sftp support (mutool, resvg, f3d, PowerShell)
  fall back to the icon.
- SFTP reads are synchronous FFI calls (`block_on` in Rust), so calling
  them on the UI isolate would freeze the UI once per image. The download
  runs in a background isolate instead, and in 1 MB range reads: the Rust
  side holds the session lock for the whole of each read, so one big read
  would make the UI's own SFTP listing calls wait behind it.
- `_GeneratorThumbnail` became a generic `_ResolvedThumbnail` (settle
  delay, `didUpdateWidget` identity reset) fed by either resolver, and the
  generator runner's process gate moved to `lib/utils/concurrency_gate.dart`
  so the downloads can reuse it.

Relevant commit: `e392516`.

## Quick Look audio playback

Revised the "no playback, ever" stance from preview generators (above): Quick
Look still won't draw a video's picture, but audio has no picture to draw in
the first place, so it's in scope. A `"time"`-paging generator's file now
auto-plays through an external command while browsing, muted videos excepted.

- Opt-in, like the diff command: add `player.json` to the same application
  support directory as `generators/` and `compare_diff.json`. No file, no
  playback — there's no sensible universal default the way `diff -y` was for
  the diff command. `cmd`/`args` with `%INPUT%`/`%START%` placeholders
  (absolute `HH:MM:SS.mmm` seek position, the same format `%SEEK%` already
  uses for generator pages), e.g. `ffplay -nodisp -vn -autoexit -nostats
  -loglevel quiet -volume 50 -ss %START% %INPUT%`.
- Eligibility: the cursor's file needs a matching generator paging by
  `"time"` (so PDF-style `"discrete"` paging never plays anything) *and* an
  actual audio stream — a quick dedicated `ffprobe` check, cached per file,
  keeps a muted video silent instead of spawning a player that has nothing to
  play.
- Autoplay while browsing, no pause state: moving the cursor restarts
  playback after a 250ms dwell (prevents chopped audio while flicking through
  files with the key held down); moving to anything non-playable — or a
  compare-mode diff appearing — kills the old process immediately, no wait.
  `PageUp`/`PageDown` re-seeks after a 100ms debounce, from either the
  keyboard handler or the on-screen page buttons (`GeneratorPageController`
  gained an `onManualChange` hook so both go through the same path). Playing
  through to the last page stops rather than looping.
- The shown page advances on its own from elapsed wall-clock time
  (`Timer.periodic`, 300ms) without restarting the player process — just
  swaps which cached frame `GeneratorPreview` displays, same as a user
  flipping pages manually.
- Stops the moment Waydir loses focus or is minimized
  (`WidgetsBindingObserver.didChangeAppLifecycleState`) and never
  auto-resumes on its own — regaining focus needs an actual cursor/page move,
  same as any other restart. Decided this way on the reasoning that anything
  meant to keep playing in the background belongs in a real media player, not
  Quick Look's browse-with-sound preview. Since changed to pause with a
  click to resume (see "Pause on focus loss, click to toggle" below).
- No extra work needed for SFTP: `entry.realPath` for a remote file is
  already an `sftp://...` URI (see the grid-thumbnails entry above) and
  ffplay is the same libssh-enabled ffmpeg build already reading those for
  video thumbnails, so it should read them the same way.
- `player.json` itself isn't committed, same reasoning as generator config
  (local/personal, full-privileges trust model).
- Playback stops and the file is released as soon as a file operation that
  touches it is queued, so a move/overwrite/delete doesn't race the player's
  open handle. A `PlaybackRegistry` singleton tracks live playback
  controllers so `OperationStore._enqueue` (the funnel every file task goes
  through) can find them without the two features importing each other;
  `stopShown()` kills the player synchronously before the worker isolate
  starts. Checked paths: move sources and overwrite targets, copy overwrite
  targets only (a copy source keeps playing), delete/trash sources, and the
  real data path (plus original path on restore) of trash-bin tasks.
  Compared normalized and case-insensitively on Windows (`ea60613`).
- Fixed: once videos played in-app, moving a video shown in Quick Look
  (any surface, including the bottom and side panes) failed with "in use by
  another process". `InAppVideoPlayer.stop()` disposes its controller about
  a second later (so the texture unmounts first), so the handle outlived
  `stopShown()` and the worker's rename hit it. `stopShown()` and
  `PlaybackRegistry.stopForPaths` now return a future that completes when
  the file is really closed (`InAppVideoPlayer.released()`: in-flight loads
  plus pending delayed disposes), and `OperationStore._processQueue` waits
  for it, up to 5 s, before starting the task. The wait happens while the
  task is still queued, so cancelling it then works as usual. Moving a
  previewed video therefore starts about a second later.

## Quick Look in-app video playback

Extended the audio design to picture: local video files now play *inside*
Quick Look — picture and sound from one engine — instead of the
`video-thumbnail` generator's still frames with ffplay as a side-car for the
audio.

- Engine: `fvp` 0.40.0 (FFmpeg/libmdk backend, texture rendering) registered
  over the official `video_player` API (`fvp.registerWith()` right after
  `WidgetsFlutterBinding.ensureInitialized()` in `main.dart`, before the
  standalone-window early returns). The official plugin has no desktop
  implementation; fvp supplies Linux/Windows/macOS and bundles its native
  libs (~10 MB per arch, pulled by the plugin system like any other plugin).
  Registered with `fastSeek: true` — page seeks jump to keyframes instead of
  decoding to the exact position, which keeps `seekTo` cheap — and, on Linux
  only, `audio.renderer: ALSA`: libmdk's default PulseAudio backend deadlocks
  its own lock after an underflow, and the next `dispose`/volume call then
  blocks the UI thread for tens of seconds (wang-bin/fvp#244). This VM's only
  Pulse sink is a null sink and there's no ALSA card, so ALSA means "silent
  but responsive" here, while a machine with a real card still gets sound.
- Eligibility, mirroring the audio rules: the extension is in
  `mediaVideoExts`, the path is local (remote `sftp://`/`smb://` files have
  no local path the decoder could open, so they keep the thumbnail +
  ffplay-audio fallback), and **no generator is configured for the
  extension** — a configured generator still wins, same as an explicit
  `compare_diff.json` beats the default diff. `InAppVideoPlayer.canPreview`
  holds the whole rule; the content dispatch checks it after the generator
  branch and before the binary fallback (mp4/mkv/etc. sit in
  `binaryExts`).
- No opt-in: unlike audio's `player.json` gate, in-app video plays by
  default. The decoder is in-process and stops on every exit, so there's no
  "leaves something running" concern the external player had.
- The playback rules live in `QuickLookPlaybackController` as before; it
  routes to the in-app player for eligible videos and to ffplay for
  everything else. The in-app branch deliberately runs *before* the
  `PlayerRegistry` `player.json` check, so video plays even when no external
  player is configured. Same dwell (250 ms), same 100 ms page-change
  debounce, same 300 ms elapsed-time auto-advance, same stop-on-close /
  file-change / diff-view / file-operation behavior. Focus loss pauses
  instead of stopping (next section).
- `InAppVideoPlayer` is a `QuickLookPlayer` per Quick Look surface
  (dialog, bottom panel, standalone window — each owns its own instance and
  decoder), not a singleton: one `VideoPlayerController` at a time, reused
  across page seeks (`seekTo` + `play`, no restart). Stop drops the preview
  immediately but disposes the controller ~1 s later, once the `VideoPlayer`
  texture widget has unmounted — disposing first deregisters the engine
  texture while it's still on screen, which makes the raster thread keep
  drawing a dead texture (engine warnings plus a software-GL render spin)
  until the rebuild lands.
  `VideoPreview` renders the texture plus the shared `GeneratorPageBar`
  (extracted from `GeneratorPreview` so both preview styles overlay the same
  prev / `n / 10` / next row). Ten time pages, matching the
  video-thumbnail generator's `pageCount: 10`.
- Fails closed: an unopenable file or unsupported codec logs a warning and
  shows "Could not play video" instead of spinning forever.
- Known edge, documented not fixed: two surfaces open on *different* local
  videos at once decode both (one decoder per surface), and whichever
  called `play` last owns the sound; per-surface decoding means the
  textures themselves don't fight.

### Pause on focus loss, click to toggle, and never pausing the engine

Replaces the audio section's "stops on focus loss, a cursor move restarts
it" for both audio and in-app video, on every surface (dialog, bottom pane,
standalone window):

- Opening auto-plays as before. Focus loss or minimize pauses and shows a
  pause badge over the preview; focus coming back leaves it paused. Only a
  click on the preview (frame, video, or waveform) resumes, from where it
  stopped; a click while playing pauses. Focus lost during the 250 ms dwell
  or while loading starts the file out paused. `PageUp`/`PageDown` while
  paused only moves the resume point. Playing through to the end pauses with
  the resume point back at 0. State is a `PlaybackState {idle, playing,
  paused}` signal on `QuickLookPlaybackController`; `PlaybackSurface` wraps
  the preview with the click target and the badge.
- An in-app video is **never paused in its engine**. A pause releases the
  `VideoPlayerController` (the same release every file change already does)
  and cues a fresh one at the paused position — `initialize` plus `seekTo`,
  never `play` — so the paused frame stays on screen under the badge.
  Resuming plays that cued controller. The engine only ever sees load, seek,
  play, and stop/dispose.
- Why: on Windows, Quick Look froze for good on close after pausing and
  resuming a video. A full dump (cdb `.dump /ma`) showed the UI thread —
  merged with the platform thread on Windows, so the whole app — stuck in
  fvp `Player.disposeAsync` → `state = stopped` (synchronous FFI) →
  `mdk::abi::Player::set` → `AudioRenderer::flush`, waiting on a condition
  that never fires. Same shape as the Linux PulseAudio deadlock
  (wang-bin/fvp#244), here with the default XAudio2 backend. A standalone
  repro app hit it once in about 70 runs (pause → resume → dispose), never
  in 20 runs each of play → dispose or pause → resume alone, so pause →
  resume is implicated but not proven.
- Stale loads are dropped: `InAppVideoPlayer.stop` bumps an epoch, and a
  load that lands after it disposes its controller instead of showing it,
  so a cue still in flight when the file changes (or a file operation
  releases it) never resurrects the old file's player or handle.
- Residual risk: dispose still runs `state = stopped` synchronously on the
  UI thread on every file change and close, so the deadlock can't be ruled
  out, only made rarer. If it recurs, the fix is to stop the low-level mdk
  player off the UI thread with a timeout. One unrelated-looking crash seen
  while testing (access violation inside the Intel D3D11 driver,
  `igd10umt64xe.DLL`, grid view with no video opened yet) didn't reproduce
  under cdb.

## Quick Look in the terminal area (bottom pane)

OneCommander/Directory-Opus-style Quick Look: the preview shows in the
pane's terminal strip instead of a floating panel. It's implemented as a
terminal tab occupying the active terminal slot — the terminal tab bar gains
an eye-icon "Quick Look" chip and the preview replaces the terminal content
in the same area (header stays lit, terminal tabs remain clickable).

- `Ctrl`+`Space` toggles it (rebindable, command palette entry "Toggle Quick
  Look (bottom pane)"). The floating Quick Look's `Space`/`Shift`+`Space`
  are untouched — the two coexist deliberately, since the floating panel
  remains the wide-surface option. While the terminal has keyboard focus the
  chord is matched by the terminal's own key handler (a literal key check,
  because the terminal consumes the event before shell-level `AppShortcuts`
  matching runs); once the preview is on screen the shell-level handler
  takes over instead.
- The preview shows the cursor's file in the active pane and follows the
  cursor: the terminal widget leaves the tree, focus falls back to the file
  list, and arrow keys step the cursor and swap the preview.
  `PageUp`/`PageDown` keep their file-list meaning (page the cursor) —
  scrolling the preview from the pane is a v1 non-goal.
- Reuses the floating Quick Look's preview stack, extracted out of
  `quick_look.dart` into `quick_look_content.dart` (header + body + all
  renderers: image, text editor, Markdown, code, archive, generator pages,
  audio playback) so both surfaces share one implementation.
- Text files open in the same editor; closing while it has unsaved changes
  asks Save / Discard / Cancel through a close-guard the panel registers
  with the shell (Cancel keeps the pane open). Close paths: the header's
  close button, `Ctrl`+`Space` again, or clicking a real terminal tab.
- State lives in `ShellStore.quickLookActive`, one bool per slot. Activating
  a terminal tab clears it; closing the last terminal in a slot clears it;
  going back to single-pane merges the two slots (active if either was).
  Dragging paths onto the terminal is refused with a toast while the Quick
  Look tab is active, since there's no terminal to write to.
- v1 limits: single cursor file only (no marked/multi-file view), no preview
  paging, state not persisted across restarts, and the unsaved-changes guard
  is not yet hooked into *window* close (quitting the app with a dirty
  editor in the pane just exits, same as the floating panel).
- The View menu has a **Quick Look Pane** check item (also in the macOS
  menu bar): checked while the active pane's slot shows the Quick Look tab
  and the strip is visible; selecting it toggles the pane like `Ctrl`+`Space`.
- Opening the floating Quick Look pauses whatever the bottom or side panel
  is playing, so the two never play at once. While it's open, moving the
  cursor to another file leaves the panel paused on that file. Closing it
  doesn't resume the panel: like a pause on lost focus, a click does. The
  panel starts playing on its own again at the next cursor move.
  `PlaybackRegistry` counts open dialogs and suspends the controllers
  registered with `panel: true`.

Relevant commits: `d0c1157`, `6b6f41b` (View menu item).

## Side panel: a bottom pane on the right

A second panel like the bottom pane — terminal tabs plus the Quick Look tab
— docked to the right of the panes, outside them, so it's there in single
and dual mode alike.

- `Ctrl`+`Alt`+`B` toggles it (rebindable, View menu **Side Panel**, command
  palette "Toggle side panel"). The terminal's own key handler also matches
  it, so it works while a terminal has focus. Opening it with no terminal
  in it shows the Quick Look tab.
- Whenever the panel appears or disappears, the window grows or shrinks
  to the right by the panel's width, so the panes keep their width and the
  window's left edge stays put (`AppWindow.growWidthInPlace`, which skips
  the re-centring that `size =` does). An effect on the panel's shown
  state drives it, so `Ctrl`+`Alt`+`B`, the header's close button,
  closing its last terminal (tab ×, `Ctrl`+`Shift`+`W`, the shell
  exiting) and closing its Quick Look with no terminal all resize. A maximized window can't grow, so there the panes give
  up the room instead. The window isn't kept on screen: opening near the
  right edge of the monitor pushes part of it off-screen. The Windows
  runner's `waydir_window_get_size`/`set_size` now round instead of
  truncate the DPI conversion, which made each open/close cycle lose
  1 px.
- Its Quick Look follows the cursor of whichever pane is active, so moving
  in either pane updates it. `Ctrl`+`Space` toggles the side panel's Quick
  Look while the side panel is open, otherwise the bottom pane's as before.
- Its terminals start in the active pane's folder and get
  `WAYDIR_ORIGIN_PANE=active`, so `wcd` follows the active pane; `wd`
  opens in the active pane too.
- Implemented as a third terminal slot (`ShellStore.sideSlot` = 2):
  side terminals have `originPane` 2 and keep their own slot in single
  mode (`TerminalLayout.slotFor`), and going single/dual leaves slot 2
  alone. The bottom pane's `_TerminalPanel` became the public
  `TerminalPanel` with `side: true` for a width-resizable layout (drag
  the left edge; width is capped at 60% of the window).
- Width and visibility persist (`app_settings.side_panel_width` /
  `side_panel_visible`, schema v50). Terminal sessions don't survive a
  restart, so a panel restored as visible shows Quick Look.
- Quick Look's info section moves below the preview when the area is
  taller than wide and under 900 px wide (`stacksInfoBelow`), which is the
  usual side-panel shape. This also applies to the floating and bottom
  Quick Look in that shape.
- Inserting paths (`Ctrl`+`Enter`) goes to the bottom terminal if it's
  showing a terminal, otherwise to the side panel's.

## Standalone Quick Look window (`--quick-look`)

`waydir --quick-look <file>` (or `--quick-look=<file>`) starts Waydir as a
single Quick Look window for that one file, so several files can be opened
side by side as separate processes — e.g. comparing Markdown notes —
without Waydir having to manage extra windows itself. Motivation: existing
Markdown viewers didn't hold up (marky's math is unimplemented in practice,
MarkText was in a poor state on Linux), while Quick Look already renders
Markdown with math, a rendered/source toggle and an editor.

- Same exe, same display stack: the window hosts the shared
  `QuickLookHeader`/`QuickLookBody` from `quick_look_content.dart`, like the
  bottom pane does, but without a file list behind it. Everything Quick
  Look previews works: Markdown + math, source toggle and editing, images,
  PDF, generator pages, audio.
- ←/→ step to the previous/next file in the same folder (files only, sorted
  by name with the natural-sort setting, hidden files per the show-hidden
  default; the listing is cached per window). Stepping goes through the
  unsaved-changes prompt, resets find/page/rendered state, re-watches the
  new file for reloads, scrolls to the top and retitles the window.
- PgUp/PgDn scroll a page (0.9× the viewport) or step a paged generator;
  ↑/↓ scroll a smaller step (0.15×, about seven lines) — the main app can't
  do that since its arrows move the file-list cursor. Ignored with Ctrl/Alt
  held and while the editor has focus; repeats throttled to 70 ms, same
  180 ms easeOut as the panel. The window also gets the shared shortcut bar.
- The header drags the window (double-click maximizes/restores) and has a
  maximize/restore button of its own (`onToggleMaximize`, standalone only).
  The window uses a separate icon (a folder with a magnifying-glass badge)
  so it can be told apart from the main window in the taskbar. Esc, the
  close button or closing the window ends it, going through the same
  Save/Discard/Cancel prompt when the editor has unsaved changes (also on a
  window close request, via `AppLifecycleListener.onExitRequested`). Opens
  at 960×720, centred, titled with the file name.
- Kept light and side-effect free: only settings, themes, generators and
  audio players load — no plugins, update check, sidebar, tags, session
  restore, window-geometry saving or archive temp session.
- Launchers get a `%WAYDIR%` placeholder (in `cmd` and `args`) for the
  running Waydir executable, so a launcher can open files in Quick Look
  windows without hard-coding the install path:

  ```json
  {
    "id": "quick-look-window",
    "name": "Open in Quick Look window",
    "extensions": ["md", "markdown"],
    "cmd": "%WAYDIR%",
    "args": ["--quick-look", "%FILE%"]
  }
  ```

  With `%FILE%`, selecting several files opens one window each.
- Considered and deferred: having the running instance open extra OS
  windows (the runner creates a single native window and `window_api`
  assumes it), a separate lightweight `mdview` app sharing the Markdown
  renderer as a package, and a `wql` command that signals the running
  instance like `wd`/`wcd`.

Relevant commits: `f621203`, `425f643` (Ctrl+Enter pop-out), `5485851`,
`ff98136`, `b5050c8`, `53b79a8`.

## Ctrl+wheel zooms Quick Look text

Ctrl+wheel in Quick Look (overlay, bottom pane, standalone window) scales
the previewed text in ~10% steps between 0.5× and 3×. The zoom is temporary:
it is local to that Quick Look, carries over while paging to other files,
resets when Quick Look closes, and never touches the saved Quick Look font
size.

- `QuickLookZoomArea` wraps the body and applies the zoom through
  `MediaQuery`'s text scaler, so Markdown, plain text and the info panel
  follow it; the code editor multiplies its own font size by the same
  scaler (its status bar stays unscaled).
- A Ctrl+wheel must not also scroll. Scrollables claim wheel events before
  any ancestor, and making them non-scrollable through `ScrollConfiguration`
  does not work — Quick Look's lists use `AlwaysScrollableScrollPhysics`,
  which overrides it. Instead, while Ctrl is held the content ignores
  pointer events and the zoom area takes the wheel. So Ctrl+click inside the
  content does nothing while Ctrl is down, and Ctrl+wheel over an image
  zooms the text rather than the image (the plain wheel still zooms images).

Relevant commit: `ba6fee1`.

## Preview generators: separate grid thumbnail (`thumbnailArgs`)

The grid tile and Quick Look used to always share the same image (page 0 of
`args`) — fine for a video frame or a 3D render, not for a type specimen: a
sample paragraph plus the font's family name reads fine in Quick Look but is
just noise shrunk down to a tile. `GeneratorDef` gained an optional
`thumbnailArgs`: when set, the grid runs that command instead of `args` for
its thumbnail, as its own cached image, independent of whatever page Quick
Look is currently showing. Omit it and nothing changes — the grid still
falls back to page 0 of `args`, same cache entry as before.

- `GeneratorRunner.thumbnail(entry)` is the grid's new entry point
  (`file_grid.dart` called `preview(entry, position: 0)` directly before);
  `preview()` is unchanged and still backs Quick Look. Both funnel through a
  shared `_generate` that tags the cache/in-flight key with a `variant`
  (`'preview'`/`'thumbnail'`) so the two can't collide even if `thumbnailArgs`
  happened to render identically to `args`.
- Always a single static image for the thumbnail — `position` is forced to
  0 regardless of `pagingMode`, so a paged generator's grid tile doesn't
  flicker between pages as the file's mtime/size cache key changes.
- Prompted by `font-preview`: a generator using
  `System.Drawing.Text.PrivateFontCollection` (GDI+) to render a font file
  directly, no install/registration needed — tried `ffmpeg`'s `drawtext`
  first, but this scoop ffmpeg build's fontconfig isn't set up on Windows
  (`Fontconfig error: Cannot load default config file`), so it uses the same
  PowerShell/.NET approach as `office-thumbnail`/`comsol-mph` instead. Local
  config (not auto-loaded, same trust model as every other generator), but
  general enough to also commit as a worked example — see
  `docs/examples/generators/font-preview/` and the new "Multi-File
  Generators" section of `docs/generators.md`.

## `font-preview`: per-font language detection, script-file generators

Grew enough real logic that it moved from one `-Command` one-liner into
four real `.ps1` files (`font-preview-lib.ps1` shared by the other three via
`$PSScriptRoot` dot-sourcing) — `args`/`probeArgs`/`thumbnailArgs` pointing
at `-File <script>` instead, each taking named parameters
(`-FontPath`/`-Position`/`-OutPath`) rather than a giant quoted string. Fixed
a real bug as a side effect: a path containing a single quote used to break
the old one-liner's `'%INPUT%'` string-literal substitution (icon fallback);
passed as a plain CLI argument now, so that stopped mattering.

- WPF's `GlyphTypeface` (`System.Windows.Media`, the `PresentationCore`
  assembly) checks which scripts the font actually has glyphs for
  (`CharacterToGlyphMap`, a codepoint → glyph-index lookup; present and
  nonzero means a real glyph) — tried `'Ag'`/`'あ字'`/`'가'` in turn for
  Latin/Japanese/Hangul. Both the grid thumbnail and Quick Look's page order
  follow what's actually detected instead of a fixed guess: a Japanese-
  capable font's Japanese sample becomes page 1 (ahead of the Latin pages)
  and its thumbnail shows `あ字` instead of `Ag`; a Latin-only font never
  gets a blank/tofu Japanese page.
- Switched `paging` from a fixed `"fixed"` count to `"discrete"`:
  `font-preview-count.ps1` (`probeCmd`) runs the identical detection to
  report how many blocks *this* font actually has (3 with no Japanese, 4
  with no Latin after the fallback, 5 with both) — deterministic from the
  font file alone, so the separate probe call and each page's render call
  agree on the same ordering without sharing any state.
- Found while building it: `CharacterToGlyphMap` only proves a codepoint
  maps to *some* glyph ID, not that the glyph has visible ink — a decorative
  font can map a character to an intentionally blank placeholder glyph,
  which this can't detect, and one test font did exactly that for a kanji
  used as the single thumbnail sample. Thumbnail sample is two characters
  (`あ字`, not just `字`) so one being blank doesn't necessarily blank the
  whole tile.
- `GlyphTypeface` construction tries the plain file path first, then with a
  `#0`/`#1` URI fragment — needed for a `.ttc` (TrueType collection, several
  faces in one file): without a face index some collections fail to load at
  all via the plain path.

Relevant commits: `1654047` (`thumbnailArgs`).
- The on-disk preview cache is keyed by `args`/`thumbnailArgs`'s own text,
  with no awareness of an externally dot-sourced file's content — editing
  `font-preview-lib.ps1` alone doesn't change that key, so cached output from
  before the edit keeps getting reused until **Preferences → Quick Look →
  Preview generators → Reload** (or deleting the generator cache folder's
  files directly) clears it.

## Terminal focus chord that survives Google Japanese Input

Google Japanese Input on a US keyboard treats `` Ctrl+` `` as its
Hankaku/Zenkaku key: in both direct and hiragana mode the key arrives as
`VK_PROCESSKEY` and flips the input mode, so Waydir's "focus terminal / back
to the file list" chord never fires. It isn't in the IME's keymap, so it
can't be unbound there. A key probe window (WinForms, logging each `KeyDown`
plus the IME open state) showed `` Ctrl+Alt+` ``, `` Alt+Shift+` `` and
`` Ctrl+Shift+` `` all pass through untouched in both modes.

- `` Ctrl+Alt+` `` and `` Alt+Shift+` `` now do the same as `` Ctrl+` ``
  (focus the terminal from the file list, and back from the terminal).
  `` Ctrl+` `` still works whenever the IME isn't in the way, and
  `` Ctrl+Shift+` `` (show/hide terminal) is unchanged — it already got
  through. In practice that settles into two keys: `` Ctrl+Shift+` ``
  opens/closes the terminal and moves focus with it, `` Alt+Shift+` ``
  moves focus between terminal and file list with the terminal left open.
- Alt+Shift+` (and any other unhandled Alt+key) rang the Windows default
  beep: the `WM_SYSCHAR` it produces makes `DefWindowProc` look for a menu
  mnemonic, and a window with no menu bar beeps when there isn't one.
  `FlutterWindow::MessageHandler` now swallows `WM_SYSCOMMAND`/`SC_KEYMENU`
  carrying a character, except Space, so Alt+Space still opens the system
  menu and a lone Alt is untouched. Ctrl+Alt+` never beeped since Ctrl+Alt
  doesn't go through the `WM_SYS*` path.
- Both places that hardcoded the chord (the shell-level key handler and the
  terminal's own key handler in `pane_view.dart`) now go through one
  `AppShortcuts.terminalChord`, so the two can't drift apart.
- Not on macOS: there the chord is `Cmd+J`, and `Alt+Shift+J` types a
  character a terminal user may want.
- Still hardcoded, as before: the `focus_terminal`/`toggle_terminal` entries
  in Preferences → Keybindings only drive the labels in menus and help, so
  rebinding them there doesn't change these keys.

Relevant commits: `a8f2a96`, `13292c6`.

## Generator text output (`outputExt: "txt"`, `stdout: true`)

Generators could only produce images, so anything a CLI describes in text —
an archive's file list being the motivating case — had no way into Quick
Look short of rendering text into a PNG. Two generator keys fix that:

- `"stdout": true` writes the command's stdout to `%OUTPUT%` byte for byte
  (`_run` pipes `process.stdout` into the temp file instead of decoding it),
  for tools that print their result. Works for images as well, so a PNG-to-
  stdout converter no longer needs a wrapper script.
- `"outputExt": "txt"` shows the output in Quick Look's existing text view
  (`CodeEditor`, re_editor-backed so long listings stay fast) with a new
  `readOnly` flag: no editing, no save, no vim mode. Decoded as UTF-8.
  Paging, `PageUp`/`PageDown` scrolling and the bottom-pane Quick Look all
  work as for any generator. Grid tiles keep the file icon
  (`GeneratorRunner.thumbnail` returns null for text output).
- An empty output file now counts as "no output" (fallback, cached as
  failed) for every generator, not just text ones.
- New example `docs/examples/generators/archive-list/`: `7z l -sccUTF-8 -p`
  on Windows, `bsdtar -tvf` on Linux/macOS, for zip/7z/rar/tar/gz/...; the
  empty `-p` makes a name-encrypted archive fail fast instead of 7z waiting
  for a password on stdin.
- `"textFrom"`: a regex for the first line of text output to show, so the
  archive list starts at 7z's `Date Time Attr ...` column header instead of
  its copyright banner and archive properties. Applied at display time, so
  the cached output and its key are unaffected.
- Windows tarballs go to a second example, `tar-list`: Git for Windows' GNU
  tar with `--force-local` (else `C:` reads as a remote host) and
  `--quoting-style=literal` (else non-ASCII names print as octal escapes),
  which lists a `.tar.gz`'s members where 7z shows only the inner `.tar`.
  Windows' own `System32\tar.exe` (bsdtar) was ruled out: it prints names
  in the console code page, garbling Japanese. `.zst` stays with 7z, since
  Git ships no `zstd` for tar to call.
- `tar-list.linux.json`: the same GNU tar route for Linux hosts without
  bsdtar (no libarchive-tools, e.g. no sudo), with `--quoting-style=literal`
  since GNU tar escapes non-ASCII names as octal under a C locale. Pair it
  with a 7z-based `archive-list` that leaves the tar extensions out.

Relevant commits: `0ed8283`, `63cbc1b`, `a201f4f`.

## Path insert speaks the terminal shell's path dialect

`Ctrl+Enter` / `Ctrl+Shift+Enter` (insert the cursor's or marked items'
relative / absolute paths into the terminal) used to paste Windows paths
verbatim, which a Git Bash terminal can't use as-is (`Q:\dir\x` loses its
backslashes to the shell). Each terminal tab now records the path style of
the shell it was started with, and the insert rewrites paths for it before
quoting:

| Shell (by program) | Style | `Q:\dir\x.txt` becomes |
| --- | --- | --- |
| `bash`/`sh`/`zsh`/`dash`/`fish`/`ksh` (Git Bash, MSYS2) | MSYS | `/q/dir/x.txt` |
| same, path contains `cygwin` | Cygwin | `/cygdrive/q/dir/x.txt` |
| `wsl.exe`, or `bash.exe` in `System32` | WSL | `/mnt/q/dir/x.txt` |
| anything else (PowerShell, cmd, ssh) | native | unchanged |

- Relative paths only switch `\` to `/`. MSYS turns a UNC path into
  `//server/share/...`; WSL maps `\\wsl.localhost\<distro>\...` (and
  `\\wsl$\...`) to the distro's own `/...` and leaves other UNC paths alone.
- Detection is by the launched program only (`TerminalPaths.styleFor`), so
  it follows the configured terminal shell, a Windows Terminal profile, or a
  WSL tab alike. Off Windows nothing changes.

Relevant commits: `7e98c34`.

## Folder scroll position survives going in and back out

Going parent → into a folder or archive → back to the parent put the cursor
back on the right file, but at the bottom edge of the view whenever the
parent had been scrolled: the file list is torn down while the next folder
loads (the loading spinner replaces it), so it came back with a fresh
`ScrollController` at offset 0, and the cursor reveal only scrolls as far as
needed to bring the cursor into view.

- Each tab's `ScrollLink` now also remembers a scroll offset per folder
  (memory only, keyed `list|<path>` / `grid|<path>` since row and tile
  geometry differ), recorded on every scroll — not on dispose, since the
  `Scrollable` child has already detached from the controller by the time
  the list's own `dispose` runs.
- A recreated list or grid starts at the remembered offset
  (`initialScrollOffset`); one that stays mounted across a path change
  swaps offsets via `switchScrollMemory`, jumping before the cursor reveal
  runs. A folder visited for the first time starts at the top as before.

Relevant commits: `c4dad87`.

## Cursor and folder view state follow the item, and come back as left

Going back to Downloads (BS or Alt+←) put the cursor on an unrelated file.
The remembered cursor was restored correctly, but ~28 ms later Downloads'
own date sort arrived from the database and re-sorted the list — and the
cursor was a row index (`cursorIndex`), so it stayed on the same row, now
another file. Marks were already kept by path; the cursor and the Shift
anchor were not. Any re-order or membership change after the cursor was
set had the same effect: sort changes, refresh, a file appearing above the
cursor, tree expand/collapse, list ↔ tree. Rather than remapping each case,
the cursor and the per-folder view state were redesigned (design notes:
`cursor-view-state-spec.md` in the workspace root).

### The cursor is the item

- `ItemCursor` keeps the item's path as the source of truth and derives the
  row index from whatever list the view navigates (tree rows in tree view).
  The `cursorIndex` / `anchorIndex` `.value` API is unchanged, so every
  existing caller became item-bound at once.
- When the item disappears (deleted, renamed away), the cursor lands on the
  nearest row. Deleting no longer clears the cursor.
- The per-case remap in the directory-watcher refresh (the compare ghost-row
  fix above) is gone; it is automatic now.
- In tree view, copy/move to the other pane, the command palette's target
  check, type-ahead and Quick Look's selection now use the same list as the
  cursor, so they no longer pick a different file than the highlighted one.
  Type-ahead also matches files shown inside expanded folders.

### Folder sorts no longer get pinned by visiting

- `folder_prefs` held both a folder's explicit sort and its remembered
  cursor/marks, and the sort columns could not be empty — so remembering a
  cursor created a row with "name, ascending" that then pinned every visited
  folder to that sort, and filled the 500-row cap so real sort choices got
  pruned.
- Split into `folder_sort_prefs` (a row exists only for a sort you chose;
  never pruned) and `folder_view_states` (cursor, marks, on-screen cursor
  row, tree expansion; pruned oldest-first at 2000). Schema v46 migrates
  non-default sorts and remembered cursors and drops the old table. The
  per-folder "folders first" value, saved but never read, was dropped.

### One-step restore

- Entering a folder resolves its sort and its remembered view state while
  the listing loads, then applies sort, entries, cursor and marks together.
  The folder being left is no longer re-sorted to the global order first,
  and the new one no longer flashes name order before its own sort.
- BS / go up puts the cursor on the folder or archive just left, even when
  it was entered some other way (path bar, sidebar). Alt+← / → restore the
  remembered cursor as before.
- The view state is also saved when a tab closes and when Waydir exits (the
  exit handler waits up to 2 s for the database), so it survives restarts.

### Same place on screen, same tree

- The list and grid report how many rows the cursor sits below the top of
  the view; that is saved with the folder state, and on return the view
  scrolls so the cursor is at that row again instead of just being revealed.
  Grid uses tile rows, so it is approximate when the column count changed.
  Without a cursor, the in-memory offset from the previous section applies.
- In tree view, every expanded folder (any depth) is saved per folder. On
  return only the expanded ancestors of the cursor item are listed before
  the one-step restore, so the cursor lands on its row; the rest fill in
  right after. In list view the expansion is kept and loaded when switching
  to tree view.

Not covered: back/forward history across restarts, a view mode per tab, and
keeping the cursor on an item that is only hidden by a search filter
(starting a search still resets it).

Relevant commits: `2e9ffe5`, `4da1b3b`, `80c41c0`, `9363857`, `c33ad94`
(the cursor row's right padding no longer overflows by its 1px border).

## Leaving a tag view returns to the folder it was opened from

A tag view is a virtual listing (`tag://<id>`) with no parent folder, so
there was no way out of it: going up had no parent to go to, and clicking
the already-selected tag in the sidebar just re-navigated to the same view.
Opening the tag in a new tab was worse — that tab's history held only the
tag path, so back could not return to the folder the tag was opened from,
and after a restart even a tag view opened in the same tab lost the folder.

- Clicking the selected tag in the sidebar now toggles the view off
  (`leaveTagView`); going up from a tag view does the same. Both return to
  the last non-tag folder in the tab's history without adding an entry. A
  tab that started directly in a tag view leaves to the configured starting
  folder, or the home folder when none is set.
- Opening a tag in a new tab, or in the other pane's new tab, records the
  opening folder as the tab's origin — the folder the current view shows,
  or, when the current view is itself a tag view, that view's own origin,
  so nested tag views keep pointing at the real folder. The origin is
  prepended to the tab's history, which is what makes back, going up and
  the toggle all return to it.
- The origin is persisted with the session (`tag_origin` column on
  `session_tabs`, schema v47) so it survives a restart; on restore, an
  origin whose folder no longer exists is dropped and the tab behaves as
  if it had no origin.

Relevant commits: `bdb690e`, `994c5e3`.

## Quick Look info pane: image, video and audio details

The info pane's media section (`mediaInfo` in
`lib/features/quick_look/media_info.dart`) now covers more than EXIF:

- **Common images** (PNG, JPEG, GIF, BMP, WebP): Waydir parses the header
  itself from the first 256 KiB: dimensions, format (progressive JPEG,
  interlaced PNG), color mode with bit depth (`RGBA · 16-bit`,
  `YCbCr · 8-bit`, `Palette · 256 colors`) and DPI from PNG `pHYs`, JFIF
  density or BMP pixels-per-metre. This needs no external tool, works over
  sftp (it only reads the head of the file) and avoids a process per
  photo. The existing EXIF rows follow; EXIF's own dimensions are dropped
  when the header already gave them, since a PNG usually has no EXIF at
  all and that is why screenshots showed no size before.
- **Other images** (TIFF, HEIC, AVIF, EXR, ...), **video** and **audio**
  go through `ffprobe -show_format -show_streams -of json`: dimensions,
  duration, frame rate (`30000/1001` → `29.97 fps`), codec and profile,
  pixel format with bit depth (`bits_per_raw_sample`, else derived from
  the `pix_fmt` name), bitrate, the audio track; for audio files also
  sample rate, channels, bit depth and title/artist/album tags. Cover art
  (`attached_pic`) is not taken for the video stream.
- The probe runs off the UI thread with a 5 s timeout, once per
  path/mtime/size, and fails closed: no ffprobe, an sftp path or an error
  just means no media section for video/audio.

Tests: `test/unit/quick_look/media_info_test.dart` builds headers byte by
byte and feeds trimmed real ffprobe JSON, so it does not need ffprobe.

Relevant commit: `b90f1f2`.

## Quick Look reloads when the file changes on disk

A Quick Look preview left open went stale whenever an editor or another
program saved to the file: the rendered content, and the size and modified
time in the properties panel, stayed at the old values until the preview
was closed and reopened. The preview now follows the file on disk, with a
manual reload as a fallback.

- The shown file (its `realPath`) is watched by a `FileChangeWatcher` that
  stats it every second; a change in (modified time, size) rebuilds the
  preview subtree with the fresh stats (zoom resets). Image previews are
  evicted from the image cache before the rebuild, and audio/video playback
  restarts (the playback key includes the reload generation).
- With unsaved editor changes, the auto-reload is skipped and a toast
  suggests F5. Reloading from F5 or the header's reload button then offers
  Cancel / Discard / Save: saving keeps the editor and its cursor and only
  updates the stats; discarding does the full rebuild.
- Waydir's own save (Ctrl+S) runs its write through
  `CodeEditorController.writeGuard`: the watcher is suspended for the
  write and takes the post-write stats as its new baseline on resume, and a
  poll already in flight when the write started is discarded. The save's
  own write is therefore never reported as an external change, so it can't
  raise the toast or rebuild the editor.
- Manual reload is always available for a local single file: F5 (works with
  the editor focused; not in the shortcut registry) and the reload button in
  the header (shown in the compact header too, so text, code and media
  files get it), both also shown in the shortcut bar.
- The logic lives in one `QuickLookReloadController`
  (`quick_look_reload.dart`) shared by the modal, the pop-out window
  (`QuickLookWindow`) and the side panel (`QuickLookPanel`, which gets
  auto-reload and the button but no F5). The Cancel / Discard / Save
  prompt is the shared `confirmUnsavedChanges`, also used by the close
  guards.
- The watcher's baseline is the (modified time, size) of the listed entry
  the preview was built from, not its own first stat. A file opened while
  another program was still writing it (a GIF being rendered, say) failed
  to decode, and if the writer finished before the first poll that poll
  became the baseline, so no change was ever seen and the panel stayed on
  "No preview available" until a manual reload. Now the first poll
  compares against the listed stats and reloads. Entries without a known
  mtime keep the old first-poll baseline. A listing that already shows the
  finished stats while the decode read a partial file still needs the
  reload button.
- Not covered: SMB/SFTP files (no stat polling over the network), diff
  previews, multi-selection and `explicitEntry` lookups.

Relevant commits: `d99771c`, `6af1ebd`, `0cb8717`, `9a6d1f8`.

## Compare & sync exclude patterns

Compare and sync now skip entries that match user-configured glob patterns,
so `*.bin` scratch files or a `.git` folder never show up in the diff, as
ghosts, in the counts, or in a sync plan.

- Patterns are resolved per compare: if either compared folder contains a
  `.waydir-sync-ignore` file (left folder wins), its content is used;
  otherwise the global setting (Preferences → General,
  `compareExcludePatterns`, `app_settings.compare_exclude_patterns`, schema
  49) applies — so the Preferences value is the default.
- `.waydir-sync-ignore` is gitignore-style: one pattern per line, blank
  lines and `#` comment lines ignored, so a `.gitignore` can be pasted in
  as-is. (It was first called `.waydir-sync` with comma-separated content.)
  Typed input may also separate patterns with commas or semicolons; they
  are written back one per line.
- Editing happens in an always-visible field in the compare mode bar
  (`[⊘][patterns][×]`, between Recursive and the Sync buttons), not a
  dialog: Enter saves, re-runs the compare and hands focus back to the file
  list; Esc reverts the text to the last saved value; × saves an empty
  value at once. No autofocus, so starting compare doesn't steal focus from
  the file list. The legend and field share the bar with `flex: 2` / `1`,
  so nothing overflows down to the 700px window minimum.
- Saving writes `.waydir-sync-ignore` to both compared roots (local folders
  only; archive and remote roots fall back to the global setting). An empty
  file explicitly means "exclude nothing" for that folder. The file itself
  is always excluded from compare and sync, at any depth, so it never
  appears in the diff or gets copied.
- Found along the way: `showCustomDialog` could leave a just-closed dialog's
  autofocused field holding focus, so reopening the same dialog didn't
  focus its field; focus is now parked in the root scope when the dialog
  route goes away.
- `CompareExcludes` (`compare_excludes.dart`) compiles each pattern to an
  anchored RegExp: `*` → `[^/]*`, `?` → `[^/]`, `[...]` character classes
  (with `!` negation) pass through, everything else is escaped literal.
  Matching is case-sensitive, and a pattern hits when it matches either the
  whole relative path or a single path segment — so `*.bin` finds files at
  any depth, and `.git` hides the folder plus its entire subtree. A separator
  in the pattern (e.g. `docs/*.md`) pins it to the relative path from the
  compared root, rsync-style.
- `CompareController.start()` filters both listings (via
  `compareRelativePath`) before `buildCompareDiff`, so results, decorations,
  ghosts, counts and the sync plan all agree; a selection containing only
  excluded files syncs nothing.
- Not covered: plain directory listings, drag & drop and search are
  unaffected — the filter only applies to compare and sync.

Relevant commits: `a5366ed`, `165fab7`, `65941a9`, `55d4bac`, `3beec08`,
`874af21`.

## Keeping blocking file-system calls off the UI thread

Waydir went "Not Responding" during a recursive search over SFTP. A full
dump read with `cdb` showed the main thread inside
`waydir_core!waydir_sftp_list`, waiting on a lock while the Rust SFTP runtime
thread waited for the server: every SFTP operation was a synchronous FFI call
on the UI thread with no timeout. A survey for other synchronous I/O on the
UI thread followed, and everything it found was moved off.

- **SFTP**: every `SftpFs` operation and the session manager's open,
  liveness check, home lookup and close run through `Isolate.run` (sessions
  live in the Rust core's process-wide table, so any isolate can use them).
  Since opening is async now, a concurrent open of the same host keeps the
  first registered session and closes the extra one.
- **Windows drives**: the 3 s `getDrives()` probe (`GetDriveType`,
  `WNetGetConnectionW`, `GetVolumeInformation`, `GetDiskFreeSpaceEx`) runs in
  an isolate, and `DriveStore` never stacks refreshes — requests during a
  probe collapse into one follow-up and the last list stays visible.
- **Hidden attribute**: `FileEntry.isHidden` called `GetFileAttributesW` per
  entry inside the `visibleFiles` computed, i.e. one network round trip per
  file on every keystroke or sort on a share. `waydir_list` now reports
  hidden/system from the enumeration's own data in bit 1 of the record's
  kind byte, and `isHidden` is `hiddenAttr || name starts with '.'`. Native
  ABI 18 → 19, so a stale DLL is rejected instead of silently showing hidden
  files.
- **Sidebar and toolbar bookmarks**: presence checks (`existsSync` per
  bookmark per rebuild) run in a background isolate on change and every
  10 s, exposed as a `mounted` signal; the toolbar star only normalises
  paths now, and adding a bookmark checks existence through the worker pool.
- **Failed loads**: the permission probe after a failed `loadDirectory`
  re-listed the whole folder synchronously (waiting out a network timeout a
  second time); it now only opens the folder and reads one entry, in an
  isolate.
- **Git and the folder watcher**: the `.git` search over up to 64 ancestors
  and the repo-state probes run in an isolate (`isNetworkPath` doesn't catch
  OneDrive, `subst` or Unix mounts). The watcher's first subscription drops
  its `existsSync` pre-check; re-subscribing after an error checks
  existence through the worker pool. (Making the first subscription async
  too missed events right after `watch()`; the watcher tests caught it.)
- **User actions**: opening files (`ShellExecuteExW` in an isolate with COM
  initialised, `SEE_MASK_NOASYNC`), rename and multi-rename
  (`renameAsync`, collisions checked in one isolate), Recycle Bin listing,
  tag view stats, cancel cleanup, and the `typeSync` checks behind
  compress/extract names, the address bar and new folder.
- **Native walker threads** are capped at 8: the parallel walkers sized
  themselves from `available_parallelism()` uncapped, so a recursive walk on
  a many-core host started over a hundred I/O-bound threads.

Fixed while testing these:

- "Open With → Other Application…" failed for names with spaces:
  `rundll32 shell32.dll,OpenAs_RunDLL` got the path quoted by
  `Process.start`. It now calls `SHOpenWithDialog` directly (isolate + COM,
  Explorer's flags).
- Trash can be opened in a new tab (context menu, middle-click,
  Ctrl/Shift+click) — upstream disabled it.
- Duplicate names are numbered before the extension (`mergers (1).zip`,
  `backup (1).tar.gz`), not after it (`mergers.zip (1)`); extracted folders
  keep the number at the end so dotted folder names aren't split.
- Tree view: tags were loaded only for the current folder's own entries, so
  items inside expanded folders showed no tag color and the context-menu
  checkboxes always read "not tagged". Tags now load for every loaded tree
  child too.

Relevant commits: `1dc4d1d`, `bd4ba7a`, `397d1d2`, `a40e755`, `c70e259`,
`a85f441`, `ca8d891`, `0936f09`, `82b5694`, `071bf9a`, `0616b9e`, `c2e6a6f`.

## One target rule: the marks, else the cursor

Under the anchor-free model the marks and the cursor are independent, but
most operations read only the marks, so Del, Ctrl+C/X, F2, properties,
compress and the like did nothing with just a cursor, while F5/F6 and
duplicate already fell back to it.

- `NavigationStore.targetEntries` — the marks if any, otherwise the cursor
  item (never a ghost) — now drives delete, copy/cut, rename and
  multi-rename, copy paths, compress/extract, checksum, tags, open all,
  terminal/new tab/location, properties, bulk copy, plugin actions, path
  insert, dual-pane copy/move, duplicate, trash restore/delete and the
  command palette's enabled state. Enter and Quick Look stay cursor-first;
  plugin selection events still report only the marks.
- Right-clicking an unmarked item no longer replaces the marks: the menu
  acts on that item through a temporary target override cleared when the
  menu closes. Right-clicking a marked item still acts on all marks.
- Deleting removes only the deleted paths from the marks instead of
  clearing them; terminal path insertion no longer ignores a single mark.
- Marks out of view are visible: the list/tree scrollbar draws an accent
  tick per marked item, with a semi-transparent thumb while marks exist
  (grid view not covered).
- When marks are the target but the cursor sits on an unmarked item
  (`marksExcludeCursor`), delete and F5/F6 confirmations add a warning with
  the first marked names and are shown even if confirmations are off; copy,
  cut and duplicate toasts say "marked items, not the cursor item".

Relevant commits: `7633481`.

## Quick Look: find in file, F6 edit toggle, more keys

- **Find in file**: a floating bar over the text/code preview with
  case-sensitive (`Aa`) and regex (`.*`) toggles, an `n/total` counter (red
  "No matches"), previous/next and close, backed by re_editor's
  `CodeFindController`. Ctrl+F toggles it (also while editing — re_editor
  had consumed the key without a `findBuilder`, so it's overridden through
  `shortcutOverrideActions` like Ctrl+S), the header has a search button,
  and Esc closes the bar before Quick Look itself. On rendered Markdown,
  Ctrl+F and the button switch to the source view and open the bar; leaving
  the source view closes it.
- **F6** toggles view mode (frame focus) and edit mode (editor focus); on
  rendered Markdown it switches to the source and focuses the editor, and
  F6 from editing goes back to the rendered view. Leaving edit mode never
  prompts — unsaved changes are still confirmed on switching files or
  closing. **F7** toggles the properties panel; **Ctrl+G / Ctrl+Shift+G**
  step through matches while the find bar is open. All of these work in the
  in-app Quick Look and the standalone window, and the shortcut bar shows
  them.
- An earlier Ctrl+↑/↓ "step to the previous/next file while editing" was
  dropped: re_editor binds those keys itself, so they never reached Quick
  Look in the in-app panel, and stripping them from the editor only traded
  one problem for another. Cursor keys belong to the editor and the file
  view.
- Fixed: disposing a focused editor wrote `editorActive` synchronously and
  rebuilt the shortcut bar during tree finalization (`SignalEffectException`);
  the reset now runs post-frame.

Relevant commits: `4b8675f`, `9742537`, `6e2fab8`, `968a520`.

## Quick Look: rendered/source toggle for generator-rendered text files

The Markdown rendered/source toggle now applies to any file a preview
generator renders whose contents probe as text — SVG, DXF and the like get
the `</>` button. `RenderedSource.available(entry)` probes asynchronously
(cached per path/mtime/size); binary outputs such as PDF never get it. The
source view is the normal text/code editor, bypassing the image/PDF/binary
branches, so find and F6 editing work on the source. Shared by the overlay,
side panel and standalone window.

Relevant commits: `6af9aa1`.

## Quick Look follows Markdown links

Links to local `.md` files in a rendered Markdown preview open inside Quick
Look (relative paths, `../`, percent-escapes; fragments dropped), with a
back stack per Quick Look host and a `←` button in the header; Alt+← and
Backspace go back in the overlay and the standalone window, asking first
when the source editor has unsaved changes. http(s) links still open in the
browser, other local targets are ignored, and a missing target shows a
toast. In the overlay and side panel the history resets when the file-list
cursor moves; in the standalone window ←/→ sibling stepping clears it.

Relevant commits: `3819cce`.

## Quick Look: UTF-16 text files

The text probe treated any NUL in the first 8000 bytes as binary, so UTF-16
files (AutoHotkey `IniWrite` `.ini` files, `.reg` exports) only showed
properties. `probeFile` now detects UTF-16 first — a BOM, or without one,
NULs confined to one byte parity — decodes, and then runs the usual
control-character check on the decoded text. The detected encoding and BOM
travel with the probe to the editor, which saves back in the same encoding
instead of converting to UTF-8 (`text_encoding.dart`).

Relevant commits: `42e0a4e`.

## Generator previews hold the previous frame

Paging a generator preview (video, PDF, …) flashed background + spinner on
every page until ffmpeg/mutool finished. `AsyncRetain` gained an opt-in
`holdKey`: while it's unchanged, the old frame stays on screen during the
next load and swaps once it resolves (a null result or error drops back to
the empty view, so failures stay visible). Generated frames are also
pre-decoded with `precacheImage` by both the prefetch loop and the
on-demand load, so the swap itself costs no decode time. An undecodable
frame now shows the no-preview view instead of a blank.

Relevant commits: `97ad81b`.

## Markdown embeds through preview generators (Graphviz, Mermaid, DXF)

Preview generators also render content embedded in Markdown, in Quick Look
and in the help viewer (`MarkdownBodyView`). Full details are in
`docs/generators.md` ("Markdown Embeds").

- **Images**: `![](drawing.dxf)` / `<img src="model.step">` pointing at a
  local file with a generator shows its page-0 image from the shared cache;
  PNG/JPEG/GIF/WebP/BMP/SVG are still drawn natively. Generated images are
  prefetched and the body is rebuilt once they're ready, so inline images
  are never laid out at a stale zero size.
- **Fenced blocks**: a new generator field `fences` (e.g. `["dot",
  "graphviz"]`) claims those languages; the body is written to
  `<cache>/fences/fence-<hash>.<first extension>` and run like a file. An
  image result replaces the block, a `txt` result becomes a code block, and
  a failure keeps the block with `Generator "<id>" failed: <summary>` — the
  last three stderr lines, a timeout, "no output", or why the command
  couldn't start (kept for cached failures too).
- **`%THEME%`** expands to `dark`/`light` (remappable with `themeNames`) and
  makes the theme part of the cache key; **`imageScale`** (default 1,
  0.25–8) is the image's pixel density in the Markdown view.
- Examples: `graphviz` (`dot`, theme-aware colors, 2× DPI, transparent,
  `fontname=sans` so CJK labels don't turn to tofu), `mermaid`
  (`merman-cli`) and `dxf-preview` (netpng `dxf2png`; the Windows config
  points at the real `.exe`, since the `~/bin` shim is a bash script).
- Mermaid first landed as a built-in renderer that piped fences to
  `merman-cli`. It was removed again in favour of the generic mechanism, so
  Waydir has no Mermaid-specific code or dependency; a `mermaid.json`
  generator covers fences, `.mmd` files and grid thumbnails alike.

Relevant commits: `4c04e7d`, `91d04e9`, `f0741cb`, `6601fa0`.

## File list: grid-only zoom, Ctrl+wheel, fitted names and locations

- Zoom (`fileListScale`) now applies to grid view only and never changes
  text size: thumbnails, tile width, padding and badges scale, names and
  captions stay at the theme size. List and tree always render at 100%;
  the zoom actions are no-ops outside grid, and the status-bar zoom control
  is hidden there. An existing non-1.0 scale is kept and only affects grid.
- Ctrl+wheel over the file area steps the zoom. `CtrlWheelZoom` is a render
  proxy that hit-tests itself before its children, so it claims the
  pointer signal ahead of the inner `Scrollable` — unlike Quick Look's
  `IgnorePointer` approach, Ctrl+click marking keeps working.
- Grid names that overflow two lines are middle-ellipsized, keeping the
  extension and a few trailing characters (`quarterly_fin…_v3.pdf`).
- Recursive search: in automatic column mode the Location column is sized
  to the longest relative parent path (capped at 40% of the viewport,
  never squeezing the name below 160px) and shows the full path, shortened
  from the start by whole components (`…/beta/gamma`) when needed. Tree
  view now shows the Location column too — `FileTree` never had the
  `recursiveResults` flag list view used.
- Truncated names and locations show a full-text tooltip on hover (500 ms)
  and for the keyboard cursor after it rests 600 ms in the active pane
  (`CursorTooltip`).
- Fixed: New Folder inserts its name row at the top, but the view only
  revealed the cursor, so a scrolled list hid the name field. While an
  inline rename/create is active, the list and grid reveal the edited row.

Relevant commits: `b75f6b4`, `9411bf1`, `7af7973`, `6c97a3b`.

## Search box keys

- Ctrl+Shift+F toggles recursive search while typing in the search box
  (the global handler skips editable focus, and Enter doesn't move focus,
  so there was no keyboard way to it).
- Down in the search box moves focus to the file list, placing the cursor
  on the first row if there is none; the search stays open. In filter mode
  Down still walks the suggestion list while it's shown.
- View shortcuts pass through while the search box has focus: toggle view,
  list/tree/grid, sidebar, hidden files, zoom. It's an allowlist by
  shortcut id (rebinding keeps working) rather than "everything the text box
  doesn't use", because the shell sees keys before the text-editing
  shortcuts — a denylist would steal editing chords (Ctrl+→ is also compare
  sync) and let file operations act on an off-screen cursor while typing.

Relevant commits: `45fcda2`, `513a63c`, `297d12d`.

## Keyboard: F10 menu popup, sidebar navigation, view-mode shortcuts

- **F10** opens one popup menu at the mouse cursor whose top-level items are
  the menu-bar categories (Waydir, View, Selection, Terminal, Plugins,
  Help), each with its items as a submenu, reusing the context menu's
  keyboard handling. The menu bar itself stays mouse-only. This replaced a
  first attempt that moved focus between menu-bar buttons and their
  dropdowns, which went through several rounds of bugs (escaping to the
  sidebar, focus ownership, focus stealing) with the same root cause: no
  single owner of keyboard focus. Known trade-off: the popup's `onSelect`
  calls all six category handlers, relying on their action ids staying
  disjoint. On Linux, GTK's own F10 menubar accelerator is disabled.
- **Sidebar**: Ctrl+B focuses the sidebar when expanding it; ↑/↓ move a
  keyboard cursor through all sections, Enter opens, Ctrl+Enter opens in a
  new tab, Shift+Enter in the other pane's new tab.
- **View mode**: `view_mode_list` / `view_mode_tree` / `view_mode_grid`
  (Ctrl+Alt+1/2/3) jump straight to a view, next to the `toggle_view`
  cycle; also in the command palette.
- The seven dired shortcuts are rebindable in Keybindings (they were marked
  `editable: false` for no particular reason).
- Command palette entries for actions that only had keys: dired
  mark/unmark-and-advance, move tab to other pane, terminal open/focus/new/
  close, path insert, terminal font size. dired variants identical to
  existing commands were left out.
- Esc closes Preferences (first closing the search-results panel if open).
- **Ctrl+N** creates a new folder, next to F7. It is the shortcut's fixed
  extra key (`altKey`, like Ctrl+D for dual pane), so it stops working
  once the main key is rebound in Keybindings.

Relevant commits: `1252359`, `4181f2f`, `b919bdd`, `54d1901`, `ed8a776`,
`3118cb5`, `dde72a7`, `e8d5b4c` (Ctrl+N).

## Help viewer and standalone tutorial window

- Quick Look's Markdown rendering (HTML preprocessing, centered blocks,
  math, selectable text) is extracted into `MarkdownBodyView` and also used
  by Help, so Help's text is selectable and gets math and generator embeds.
- Quick Look's drag/resize logic became a `FloatingWindowGeometry` mixin;
  the Help dialog is a movable, resizable panel.
- `--app-tutorial` (same self-relaunch mechanism as `--quick-look`) and a
  pop-out button in Help run the tutorial in its own window with minimal
  window chrome, so it can be followed while using the main window.

Relevant commits: `b919bdd`.

## Reduce motion

Preferences → Accessibility → "Reduce motion" (System default / On / Off,
new DB column). `context.reduceMotion` lets an explicit On/Off win and
otherwise follows `MediaQuery.disableAnimations`. It turns off
`PopupOverlay`'s fade (every dropdown and context menu opens instantly and
closes without waiting) and Quick Look's dialog transition.

Relevant commits: `fe378bb`.

## Error details from a failed operation's notification

A copy/move/trash that finished with errors only said "Completed with N
errors" / "Failed"; the per-file errors were reachable only through the
operations panel. The notification now carries `task.errors`, and the toast
and its history tile become clickable (accent border on hover), opening the
same per-file error list dialog. Notifications without errors are unchanged.

Relevant commits: `8fe6ee0`.

## Fixed: orphaned context submenus

Removing a menu's overlay entry only takes effect on the next frame, so a
hover in between could open a submenu (e.g. Compress) into an already-closed
session — a submenu with no barrier that nothing could close. A submenu now
only opens while its owning menu layer is still the live parent. As a safety
net, every open session is registered, and a global Esc handler and a global
outside pointer-down clear them all, orphans included (a session ignores
outside clicks until its first frame, so the opening click doesn't close
it). `dismissAllContextMenus()` is exposed.

Relevant commits: `85aaae7`.

## Opening the linked machine's directory over SFTP

The setting: Waydir runs on two machines, and only one of them can reach the
other — e.g. Windows can SFTP into a Linux box, but nothing on the Linux side
can connect back to Windows. The goal is to hand "the folder I'm looking at"
across in either direction anyway. Both directions run over the SFTP session
the Windows-side Waydir already has open; neither instance opens a new
connection or listens on a socket. Both actions are in the **View** menu.

The channel is two folders in the linked machine's Waydir support directory,
which every Waydir already maintains:

- `pane_dirs/active.txt` — the directory of the focused pane, rewritten by
  `PaneDirPublisher` whenever it changes (the same files `wcd` reads, next
  to `0.txt` / `1.txt` per pane).
- `remote_open_requests/` — watched by `RemoteOpenRequestWatcher` from
  startup (create/modify events, `.txt` files only, 150 ms debounce per
  file). Each file holds one path; the watcher reads it, deletes the file,
  and opens the path in a new tab of its active pane if it is an existing
  directory. Anything else is dropped silently.

The two actions, run on the machine that holds the SFTP session:

- **Send This Directory to Linked Machine** (enabled when the active tab is
  an `sftp://` folder): takes the remote path of that folder, creates
  `~/.config/waydir/remote_open_requests/` on the server if needed (`~` is
  the session's home directory), and writes `<microseconds>.txt` containing
  the path. The Waydir on the server then opens that folder as a local
  path. A toast reports whether the write succeeded — not whether the other
  side opened it (it may not be running).
- **Open Linked Machine's Directory**: reads
  `~/.config/waydir/pane_dirs/active.txt` over the session and opens it here
  in a new tab. A bare local path is turned into an `sftp://` URI with the
  session's user/host/port; a value that is already a remote URI is opened
  as is. It uses the active tab's session if that tab is on SFTP, otherwise
  the first pooled session, so it's enabled whenever any SFTP session is
  open. An empty or unreadable file shows "unavailable".

Limits:

- The server-side paths are hardcoded to `~/.config/waydir/...`, i.e. the
  linked machine must be Linux with the default support directory. A macOS
  server (`~/Library/Application Support/...`), a Windows server
  (`%APPDATA%\dev.waydir\Waydir`) or a custom `$XDG_CONFIG_HOME` won't be
  found.
- With several SFTP sessions open, Open picks the active tab's or the first
  one; there is no machine picker.
- There is no authentication beyond file permissions: anyone who can write
  to the receiving side's `remote_open_requests/` can make that Waydir open
  a new tab on any existing directory (nothing is executed).

Relevant commits: `f6ee0ca`, `79d2a15` (menu order and the relaxed enable
check for Open).

## Fixed: startup failure after an older build touched the database

Waydir failed to open its window with "duplicate column name: tag_origin":
a build from before schema 47 had opened the database and stamped
`user_version` back to 46, so the next current build re-ran the v47 step on
a table that already had the column. The "add only if missing" helper for
`app_settings` columns became `addColumnIfMissing(table, column)` and the
v47 step uses it.

Relevant commits: `228d0a1`.

## PDF preview and thumbnails through pdfium

The built-in PDF Quick Look preview (pdfium-render) showed nothing on
Windows: `build_waydir_core_windows.ps1` never fetched `pdfium.dll`, which
pdfium-render binds to at runtime from next to `waydir_core.dll`. Only the
bash script (Linux/macOS) vendored it. The PowerShell script now downloads
`pdfium-win-x64.tgz` from bblanchon/pdfium-binaries and puts `pdfium.dll`
in `third_party/waydir_core/windows/` (CMake's `*.dll` glob bundles it) and
in `target/release/` for dev runs.

With pdfium working, PDFs also get grid thumbnails without a generator:
`PdfThumbnailCache` renders page 1 at 360 px in a background isolate,
encodes it to PNG, and caches it in the generator cache, keyed by path,
mtime and size; at most 2 at a time. SFTP PDFs (with remote thumbnails on)
are downloaded through `RemoteThumbnailCache` first. A configured `pdf`
generator still wins unless its thumbnail use is turned off (next section);
pdfium is noticeably quicker than spawning `mutool` per file.

Relevant commits: `ab09595`, `de8443b`.

## Per-use generator toggles, Generators preferences tab

A generator used to apply everywhere it matched: Quick Look, grid
thumbnails and Markdown embeds. Comparing it with a built-in renderer meant
moving its JSON out of the folder. Now each use can be switched off:

- JSON keys `quickLook`, `thumbnail`, `markdown` (default `true`).
  `GeneratorRegistry.forExtension(ext, use)` takes the `GeneratorUse`, so
  every caller names which use it is asking for; `forFence` follows
  `markdown`. A use that's off falls back to the built-in renderer (images,
  PDF via pdfium, text/Markdown), else the icon.
- Generators moved out of the Quick Look preferences into their own
  **Generators** tab next to Launchers (they had outgrown Quick Look). Each
  row has Quick Look / Thumbnail / Markdown chips on their own wrapping line;
  a chip writes or removes the key in the JSON and reloads the registry.
- In Markdown, png/jpg/gif/webp/bmp/svg are always rendered natively; other
  embeds go to a Markdown-enabled generator. `![](x.pdf)` without one now
  renders page 1 through pdfium (`PdfThumbnailCache.firstPage`, 1600 px,
  shown at 2x) instead of nothing.

Typical PDF setup: `mutool` generator with only Thumbnail on, so Quick Look
gets pdfium's scrolling multi-page view.

Several generators can claim the same extension. Each lookup takes the first
one, by file name, that has that use on, so one generator can serve the grid
and another Quick Look (e.g. the embedded Office thumbnail for the grid,
ibisOffice's `--export png` for Quick Look), and the chips switch between
them. A use claimed by an earlier file is logged and left to it.

Relevant commits: `59dc086`, `52be9af`.

## `--version` / `--help` from any shell, even without a display

`waydir --version` printed a blank line from Git Bash, and on Linux without
`DISPLAY` neither flag worked. Both were handled in Dart, which only runs
after the runner has created the window and the engine (GTK needs a
display); on Windows the GUI-subsystem exe also had nowhere to write unless
stdout was redirected.

- The runners now answer `-v`/`--version` and `-h`/`--help` before any GUI
  setup: `HandleCliQuery` in `windows/runner/utils.cpp` (after
  `AttachConsole`, stdout is pointed at the console unless it is already a
  pipe or file) and in `linux/runner/main.cc`. macOS still goes through the
  Dart path in `main.dart`.
- The help text lives in `assets/cli_help.txt`, read by the runners from
  `data/flutter_assets/assets/` next to the exe and by Dart via
  `rootBundle`.
- The version line includes the personal build:
  `Waydir 0.23.0 (personal <git describe>, <branch>, <date>)`. The
  `build_personal` scripts export `WAYDIR_PERSONAL_LABEL`, which the runner
  CMake files bake in as a define; Dart's `AppInfo.cliVersion` prints the
  same from the dart-defines.
- From Git Bash (mintty), which is not a Windows console, pipe it:
  `waydir --version | cat`. From PowerShell/cmd the text appears, but the
  shell doesn't wait for a GUI exe, so it may land after the next prompt.
- `irondash_engine_context` (a `super_native_extensions` dependency) printed
  `P ATTACH` to stderr from its Windows `DllMain`. It's now vendored in
  `third_party/irondash_engine_context` (via `dependency_overrides`) with
  that `fprintf` removed. Re-apply when upgrading the package.

Release builds from CI export `WAYDIR_PERSONAL_LABEL` (`<tag>, release,
<date>`) from `release.yml`, so their `--version` shows the tag as well.

Relevant commits: `cce699f`, `95348f1` (release builds).

## Tab strip follows a newly opened tab

With many tabs the strip scrolls, and a tab opened from `wd` (or `+`) could
land outside the visible part. Whenever the active tab changes — a new tab, or switching to an
existing one (`wd` bringing an open folder's tab to the front,
`Ctrl`+`Tab`, `Ctrl`+digit) — the strip scrolls just far enough to show it
(220 ms `easeOutCubic`, or an instant jump under Reduce motion). Resizing
and scrolling by hand leave the position alone; an earlier attempt that
kept the active tab in view on every layout fought manual scrolling, so the
reveal fires only on an active-tab change. Originally only newly opened
tabs were revealed. `_TabStripState._revealIfActivated` / `_revealTab` in
`lib/features/tabs/tab_strip.dart`; test in
`test/integration/tabs/tab_strip_reveal_test.dart`.

Relevant commit: `12e6988`.

## Command palette lists every menu command

The palette now also builds entries from the menus themselves, so anything
reachable from a right-click menu or the menu bar can be run from it:

- **File right-click menu** (for the marks, else the cursor): launchers,
  Open with, open all, extract/compress variants, bulk copy, open location,
  open in new tab, open in terminal, copy path, verify checksum, tags (each
  tag, new, clear), multi-rename, trash restore/permanent delete, plugin
  context items. The target's name shows under the label (`name +N` for
  several); these only appear when there is a target.
- **Empty-area menu** (current folder): open in terminal, the sort options,
  folder properties. The folder name shows under the label.
- **Menu bar**: send/open linked directory, About, changelog, quit, manage
  plugins, keybindings, diagnostics, repository, create issue.
- **Shortcuts that had no entry**: switch pane, recursive compare, compare
  sync both ways, exit compare, close search, toggle selection, open the
  F10 menu popup.

Submenu items are labelled `Parent: Item` (`Tags: Important`, `Sort:
Name`). An entry already in the palette isn't added again, so items that
duplicate an existing command are skipped. To share the items,
`_entryMenuItems` / `_backgroundMenuItems` were split out of the context
menu handlers in `menus.dart`; the palette side is `_menuCommands` in
`command_palette.dart`. Left out: cursor movement, the duplicate `dired_*`
keys, keys that only work inside the Quick Look window, numbered tab and
bookmark jumps.

Relevant commit: `e614189`.

## UI responsiveness, locally and over xpra

### List and tree view: no per-frame pass over every file

Every rebuild of the list (each cursor move, mark, hover-driven drag
state, folder-size tick) walked the whole folder several times: formatting
every file's size/date/kind to find the widest cell per column, summing the
largest item for size bars, mapping marks to scrollbar ticks, scanning the
decorations for a badge, and in tree view copying the row list (the copy
also ran on every scroll tick and pointer hit test). Cost grew with the
folder: in a debug-mode widget benchmark one cursor move took 46 ms with
5 000 files and 380 ms with 50 000.

These results are now cached in `_FileListState` (`_Memo`) and recomputed
only when their inputs change (the file list, visible columns, date format,
folder sizes, marks, decorations, text style). The same benchmark is ~5 ms
at any folder size. Relative dates ("5 minutes ago") re-measure at most
once a minute. The scrollbar mark ticks sit behind a `RepaintBoundary` and
adjacent ticks are drawn as one rectangle, so scrolling with tens of
thousands of marks no longer redraws each tick per frame. Grid view was
already independent of folder size.

### Cursor and marks rebuild only the rows they touch

`_TabContent` used to read the cursor and the marks in the same
`SignalBuilder` as everything else and pass them to the view as plain
values, so each cursor move rebuilt the list widget and every visible row.
The views now take a `FileListSelection` (`NavigationStore.selection`,
`lib/features/files/file_list_selection.dart`) holding the two signals.
Each row or tile subscribes to its own `cursorAt(index)` /
`marked(path)`, so a cursor move rebuilds the two rows involved and a mark
change the rows whose mark flipped; the scrollbar mark ticks subscribe
separately. Scrolling the cursor into view is driven by an effect on the
cursor instead of the list's build. In the debug-mode benchmark a cursor
move went from 4.6 ms to 1.2 ms in the list and from 9.5 ms to 2.0 ms in
the grid. Tests construct a view with `FileListSelection.fixed(...)`.

### `file_view.dart` split, list and grid share their item logic

`file_view.dart` (2 563 lines) is now the `FileList` widget and its state
plus four `part` files under `lib/features/files/file_view/`: `columns.dart`
(column ids, labels, widths), `header.dart` (header, resize handles, column
menu), `row.dart` (list row) and `scrollbar.dart`. The code moved as is.

The list row and the grid tile had separate copies of the same logic; it
now lives in one place:

- `file_item.dart`: `FileItemWidget` (the shared fields) and the
  `FileItemState` mixin — cursor and mark subscriptions, the inline rename
  field, single/double click handling, drag items and the multi-file drag
  configuration (used by the list; the grid still drags as one item).
- `file_view_behavior.dart`: the `FileViewBehavior` mixin — scrolling the
  cursor into view when it moves, and the drop region with folder hover.

### `visibleFiles` no longer writes state while computing

The `visibleFiles` computed stored its own result in
`_previousBrowseOrder` / `_previousSearchOrder` (the order ties fall back
to after a sort change) as it ran. That write now happens in an effect
that observes the list, so evaluating the computed has no side effect.
Behaviour is unchanged; `test/integration/navigation/sort_tie_order_test.dart`
pins the tie order. The effects that defer a signal write with
`scheduleMicrotask` (ghost marks, size bars, tree loading, compare
restart) were reviewed and left alone: writing in the effect itself would
re-enter it, and none of them showed a defect.

### Fewer frames when idle and under Reduce motion

Each frame is cheap on a local GPU but expensive over xpra (software GL
plus encoding and sending the window), so the remote-display work is about
producing fewer frames.

- Reduce motion now reaches every framework animation, not just the popup
  fade and Quick Look: `WaydirWidgetsBinding` (installed in `main.dart`)
  overrides `SemanticsBinding.disableAnimations`, which makes
  `AnimationController`s run at 5% of their duration. Dialog transitions,
  toasts, notifications, tooltips and implicit animations finish in a frame
  or two.
- Scrolling the cursor into view (list, tree, grid) and PageUp/PageDown in
  Quick Look jump instead of animating under Reduce motion. A held arrow
  key then costs 2–3 frames per step instead of an 80 ms animation each.
- Indeterminate spinners (`AppSpinner`: folder loading, search, checksum,
  tree expansion, Open With, Quick Look) advance four times a second under
  Reduce motion instead of repainting at the display rate for as long as
  the work runs.
- With the setting on "System default", Reduce motion also turns on when
  the display looks remote on Linux: an `XPRA_*` environment variable, or a
  `DISPLAY` with a host part (`localhost:10.0`). The xpra variable check is
  a guess at what the server exports and wasn't verified against a real
  session; setting Reduce motion to On is the reliable switch, and Off
  overrides the detection.
- The 3 s drive probe, the 10 s bookmark presence check and the 8 s WSL
  list assigned a new list on every tick, which rebuilt the sidebar and
  produced a frame even when nothing had changed. They now only publish
  changes, so an idle window stays idle.

- Those three polls also follow the window state (`AppActivity` /
  `ActivityPoller` in `lib/core/platform/app_activity.dart`, fed by the
  app lifecycle): every interval while the window is focused, every fifth
  interval while it is visible but unfocused, not at all while it is
  minimized, and once immediately when it gets the focus back. A drive
  plugged in while Waydir is unfocused therefore shows up after up to 15 s
  instead of 3 s. They are still polls: OS notifications (Windows device
  change messages, Linux mount monitoring) need native code per platform
  and were left for later.

Not done: the mouse hover highlight still repaints a row per pointer
move, and operation progress bars with an unknown total still animate.

### Software renderer over xpra

Over xpra with VirtualGL (`vglrun`), most of a frame's cost is outside
Flutter: GDK switches GL contexts while compositing the Flutter view, and
each switch goes through VirtualGL's faker into the NVIDIA EGL driver.
Frames end up about 200–500 ms apart however small the window is, so a
held arrow key shows a few frames per second and lags behind the input.

Flutter's software renderer skips GL. Launch with
`FLUTTER_LINUX_RENDERER=software` and without `vglrun`:

```sh
FLUTTER_LINUX_RENDERER=software waydir
```

To make it the default on one host, replace the `~/bin/waydir` symlink
with a launcher script. `scripts/build_and_install_linux.sh` keeps a
regular file there and only refreshes the symlink, and the `.desktop`
entry it writes runs `~/bin/waydir`, so both pick the script up:

```sh
#!/bin/sh
export FLUTTER_LINUX_RENDERER="${FLUTTER_LINUX_RENDERER-software}"
exec "$HOME/.local/share/waydir/waydir" "$@"
```

`FLUTTER_LINUX_RENDERER= waydir` (set but empty) goes back to the default
renderer for one launch.

The software renderer cannot draw Impeller's text, so the Linux runner
(`linux/runner/my_application.cc`) turns Impeller off when that variable is
set. Without this, the app aborted on the first frame
(`Impeller DlText cannot be drawn to a Skia canvas`), and release builds
ignore the `FLUTTER_ENGINE_SWITCHES` way of turning it off.

Measured on xpra (20 000-file folder, 1920×1181 window, Reduce motion on,
three runs each, profile builds):

| | ↓ ×100, frames | ↓ frame gap | PageDown ×20, frames | PageDown frame gap |
|---|---|---|---|---|
| `vglrun`, Impeller GL | 13–17 | 270–280 ms | 16–25 | 280–490 ms |
| software renderer | 86–142 | 20–80 ms | 56–58 | 80–150 ms |

With the software renderer the last frame lands when the input stops; with
`vglrun` it trails by 0.3–1.2 s. The process uses about 1.5–2× the CPU
time, spread over the raster thread. Without `vglrun` and with the default
renderer (Mesa llvmpipe), frames rasterize in about 280 ms each on many
cores (around 300% CPU).

Flutter warns that not every feature works with the software renderer.
The file list, sidebar, Quick Look with generator frames and the image
info pane draw correctly; in-app video playback was not checked.

Tests: `test/unit/files/file_list_responsiveness_test.dart`,
`test/unit/ui/motion_test.dart`.

## Generator cache on the source file's device

Generator output (Quick Look pages, grid thumbnails, Markdown embeds) and
PDF thumbnails are cached on the same device as the source file, instead
of always in `%APPDATA%\dev.waydir\Waydir\generator_cache` on the system
drive: a file on another local fixed or removable volume gets a hidden
`<volume root>\.waydir-cache\generator_cache` (dot-prefixed on Linux and
macOS; `FILE_ATTRIBUTE_HIDDEN` on Windows).

- `GeneratorCacheLocation.forSource` picks the folder. On Windows it
  resolves `subst` drives (`QueryDosDevice`) to the volume they point at,
  so a subst drive over a synced folder never gets a cache folder inside
  it. It keeps only `DRIVE_FIXED`/`DRIVE_REMOVABLE` drives and takes the
  volume root from `GetVolumePathName`, so a volume mounted into a folder
  counts as its own device. Linux uses the deepest `/proc/self/mounts`
  entry, skipping network and pseudo file systems; macOS uses `mount`
  output and only `local` volumes.
- Files on the settings folder's volume, network drives, UNC paths and
  remote URIs keep the default cache. So does any volume where the folder
  can't be created or written (checked once per volume, with a warning in
  the log).
- Clearing the generator cache (after editing generators in Preferences)
  also empties every `.waydir-cache/generator_cache` it finds on the
  current drives.
- Fenced-block sources and downloaded remote thumbnails stay in the
  default cache.
- Existing cache files in the old location aren't moved; previews for
  files on other drives are regenerated once.

### Linux and macOS: a folder the user owns, mode 700

A volume root on Linux or macOS is often shared: a data disk mounted at
`/mnt/data` owned by root with mode 777, one folder per user below it.
A cache at its root would hold every user's previews in one folder that
everyone can read, so on Linux and macOS the cache goes into the topmost
folder between the volume root and the source file's folder that the
current user owns and can write:

| source file | root owner | cache |
|---|---|---|
| `/mnt/data/alice/work/a.pdf` | root, 777 | `/mnt/data/alice/.waydir-cache` |
| `/mnt/usb/b.pdf` | the user | `/mnt/usb/.waydir-cache` |
| `/mnt/data/bob/c.pdf` | root, 777 (`bob/` not the user's) | default cache |

- `.waydir-cache` is created with mode 700, an existing one is tightened
  to 700, and one owned by someone else is not used (default cache).
- Ownership comes from `statx` on Linux and `stat -f %u` on macOS;
  writability from `access(W_OK | X_OK)`. Windows keeps the volume root.
- Every folder it creates is recorded in `generator_cache_locations.txt`
  in the settings folder, so clearing the cache finds folders below a
  volume root as well.
- Clearing the cache no longer fails on mounts whose root can't be read
  (`/sys/fs/pstore` and similar pseudo file systems).

## `wd` reuses a tab that already shows the folder

`wd <path>` used to open a new tab every time. If a tab already shows that
folder, it now brings that tab to the front (and activates its pane), and
for `wd <file>` puts the cursor on the file. The cursor reveal scrolls the
row into view the same way keyboard moves do.

- `ShellStore.tabShowing` looks in the terminal's own pane first (the
  active pane for the side panel and external shells), then the other
  pane, and within each pane the active tab before the rest. Folder paths
  compare with `p.equals`, so case and separators don't matter.
- `NavigationStore.placeCursorOn` moves the cursor without marking. It
  closes an active search first. If the file isn't in the listing yet (just
  created, or the listing is still loading), it reloads and lands on it
  once the listing arrives. Unlike `focusPath`, it doesn't pull keyboard
  focus to the file list, so a `wd` typed in the built-in terminal keeps
  the terminal focused.
- The pending-select step after a load now matches paths case-insensitively
  on Windows, as `focusPath` already did.
- No match opens a new tab, as before.

## Quick Look: continuous seek slider, in-app audio

The video and audio previews replace the `‹ n/10 ›` page bar with a seek
slider plus `elapsed / total` time.

- `QuickLookPlaybackController` now exposes `position` and `duration`
  signals (position ticks every 100 ms while playing, from the engine's own
  position for in-app media, the stopwatch otherwise) and `seekTo(seconds,
  {settle})`. A playing in-app file seeks in place (`InAppVideoPlayer.seek`,
  keyframe-fast) without restarting; a paused one is re-cued at the new
  point, so scrubbing while paused shows frames. The external player only
  restarts on `settle` (slider release). The generator page index follows
  the seek, so PageUp/PageDown keep stepping ±10% from there.
- `PlaybackTimeline` (in `video_preview.dart`) throttles drag seeks to one
  per 60 ms and commits on release; it absorbs taps so a click on the bar
  doesn't toggle pause.
- Local audio files now play in-app on the same fvp engine as video
  (`InAppVideoPlayer.canPlayAudio`), instead of ffplay. `player.json` /
  ffplay stays the fallback for remote audio and for generator-previewed
  media such as mkv. Reaching the end (`VideoPlayerValue.isCompleted`)
  pauses and rewinds the resume point to 0.
- `AudioPreview` shows the `audio-waveform` generator image with the slider
  below. When the generator has no paging (the updated example renders the
  whole file in one image), the image is stretched to the width and a
  playhead line is drawn at `position / duration`. An older time-paged
  waveform config still works (its pages follow playback, no playhead); no
  generator shows a music-note icon.
- `docs/examples/generators/audio-waveform` now renders the whole file
  (`showwavespic` without `-ss`/`-t`, timeout 30 s).

## File list: folders deleted and recreated outside Waydir

A shown folder that was deleted and recreated by another program (a script
doing `rm -rf out; mkdir out`) stayed on "Folder is empty" although it had
files again. The watch dies with the old folder, but the watcher kept it as
active, so the new folder at the same path was never watched, and F5 only
listed it once.

- `DirectoryWatcherService` now treats the end of the watch, and a delete or
  move of the watched folder itself, as a lost watch. It checks every 500 ms
  until the path exists again, then watches it and reloads the list.
- Files created between listing a folder and starting its watch were missed.
  The folder's modification time is compared before and after, and the list
  is reloaded if it changed.
