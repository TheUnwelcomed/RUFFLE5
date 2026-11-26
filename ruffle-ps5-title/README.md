# ruffle-ps5-title — Ruffle5: Ruffle as a native PS5 title

Flash content on the TV, rendered on the console's GPU, as a Games-row title — the real goal.

## Why a title, not a payload

The payload route (milestone 2) proved the GPU works but died on the launcher: Sony's `libSceAgc`
refuses the process websrv/elfldr hand it (`FS Table offset has shifted`, `sceAgcInit = 0x8a6c002f`),
while the payload-manager process that passed `sceAgcInit` had no direct-memory budget. A **title**
has neither problem: the system loader gives it a proper process with a game's memory and a GPU the
graphics library accepts — exactly as the Rust Hello tile (milestone 1) and PS5_RetroArch run. So the
renderer moves into a title, and everything is **static** (a title cannot `dlopen`).

## The renderer

```
ruffle_core ──► ruffle_render_wgpu ──► wgpu 30 ──► wgpu-hal (vulkan) ──► RADV (static archive)
                                                                           │
                                   VK_KHR_display on VideoOut ◄────────────┘   (RADV flips the display)
```

The one piece with no Rust prior art is handing wgpu a Vulkan device built on the **statically
linked** RADV instead of a `dlopen`'d `libvulkan.so.1`:

* the C shell exports RADV's `vk_icdGetInstanceProcAddr` (as PS5_RetroArch's `radv_icd_ps5.c` does);
* `src/gpu.rs` builds `ash::Entry` from that static symbol (no loader — a title cannot dlopen),
  creates the instance + a `VK_KHR_display` surface with plain Vulkan, and adopts them into wgpu
  through its `*_from_hal` seams;
* `ruffle_render_wgpu` then runs unchanged.

Every wgpu-hal / wgpu call in `src/gpu.rs` is written against the sources of the pinned versions
(wgpu 30.0.1, ash 0.38): `Instance::from_raw`, `expose_adapter`, `Adapter::open`, `from_hal`,
`create_adapter_from_hal`, `create_device_from_hal`. One thing wgpu 30 cannot do is adopt a
`VkSurfaceKHR` the application made itself (its only display-less route wants a Linux DRM fd), so
`build-title.sh` fetches wgpu v30.0.1 into `vendor/wgpu` and applies
`tools/wgpu-hal-ps5-surface.patch` — eleven lines in wgpu-hal's Vulkan backend that take the surface
handle through a raw-window-handle; `Cargo.toml` points `[patch.crates-io]` at that tree.

## The one dependency you must build first: the static RADV archive

A title links RADV as `libvulkan_radeon.ps5.a`, which **PS5_Vulkan** builds from its Mesa fork:

```sh
# in a PS5_Vulkan checkout (it pulls its PS5_Mesa fork):
tools/build-radv.sh release      # → .deps/native/radv-release/lib/libvulkan_radeon.ps5.a
```

`build-title.sh` here links that archive with PS5_Vulkan's own `tools/radv-link.sh` recipe (libc++,
libunwind, the SDK platform layer, the pthread/memstream wraps), the same way PS5_RetroArch's title
does. Point `RADV_ARCHIVE` / `PS5_VULKAN_DIR` at your checkout.

This is the largest single setup step in the whole project. If PS5_Vulkan + PS5_Mesa are not already
building for you, that is step one, before any of this links.

## Phases

* **3a — `./build-title.sh` (no features):** bring up wgpu on RADV and clear the display to an
  animated colour. Proves the static-RADV + VK_KHR_display + wgpu seam in a title; it exercises
  only `src/gpu.rs`.
* **3b — `./build-title.sh --ruffle`:** the product: the Ruffle5 menu, a Ruffle player per game.

Release builds are `opt-level = 3`, fat LTO, one codegen unit, for `znver2` (the PS5's Zen 2 cores:
`"cpu"` in `x86_64-sie-ps5.json`).

## The display: 4K, and what "4K output" in Settings does

The swapchain is opened at **3840x2160** (1920x1080 if the TV offers no 4K mode), once. Each game
is then drawn one of two ways, chosen by Settings › Display › Resolution:

* **4K** — Ruffle renders the game straight into the 4K swapchain. Flash is vectors, so this is a
  real 4K rendering of the shapes and text (not an enlarged picture), with no extra copy.
* **1080p** — Ruffle renders into a 1920x1080 texture that one GPU pass scales to the screen
  (bilinear). The cheaper choice for a game that is slow at 4K.

The menu is laid out at 1920x1080 and drawn at the display's size, its text rasterised at 4K.
The `[Game]` lines in the log (below) say which a game ran at and how long each frame took, so the
two settings can be compared on the same game.

## Files

| file | what |
|---|---|
| `src/gpu.rs` | the static-RADV → wgpu bring-up (the novel piece); picks 3840x2160, else 1920x1080 |
| `src/lib.rs` | `ruffle_ps5_main`: 3a clear-screen; 3b the app — the menu loop, a player per game, back |
| `src/shell.rs` | the display: the swapchain, a game's `RenderTarget` (direct at 4K, or 1080p + GPU scale), cover capture, frame timings |
| `src/menu.rs` | the menu: Games / Favorites / Recent / Badges / Flash Browser / Settings; stage, shelf, search, screensaver |
| `src/online.rs` | the Flash Browser tab (*Online* before 1.000.029): lists, pictures and fetching games from the Internet Archive and Flashpoint (its Flash and Shockwave games; Flash Museum until 1.000.032), on threads of its own |
| `net/` | `r5net`, its own crate: HTTPS on the console's sockets (rustls + RustCrypto, Mozilla's roots), the three sources' APIs and pages, a zip reader for Flashpoint's game data; `examples/online-check.rs`, `examples/fetch.rs` |
| `src/game.rs` | one game: loading screen, the player and its options, quick menu, overlay, the frame-time log |
| `src/dir3d.rs` | which Director games have Shockwave 3D (the menu's categories, 1.000.033) |
| `src/dirinfo.rs` | what the menu says of a Director game and which file in its folder starts it: `Projector.ini`'s movie, the movie inside a Windows projector (`mallcop.exe`, 1.000.037), else its `.dcr` |
| `src/navigator.rs` | where a Flash game's files come from: beside the movie, and (a Flashpoint game) by web address from its game data's `content/` (1.000.033), or from Flashpoint's server (1.000.034); a missing `db/*.php` beside a game's level files is answered by the stand-in level server (1.000.038) |
| `src/hwserver.rs` | the stand-in level server: Happy Wheels' "User Submitted Levels" browser answered from the game's own `db/` folder — the level list filtered, sorted and paged as `get_levels_wr2.php` does (1.000.038) |
| `src/fpfetch.rs` | a Flashpoint game's files that are not on the console: asked of Flashpoint's server when the game asks for them, and kept (1.000.034) |
| `src/pretend.rs` | Pretend to be on for Flash and Shockwave games, and its Automatic choice: the site the game's own file names (1.000.035) |
| `src/dirflash.rs` | a Shockwave game's Flash cast members: a Ruffle player per Flash sprite, drawn into the sprite, talking with Lingo as through Director's Flash Asset Xtra (1.000.036) |
| `tools/fetch-ruffle.sh`, `tools/ruffle-dirplayer.patch` | Ruffle's crates at the pinned revision in `vendor/ruffle`, with what Lingo asks of a Flash member (`core/src/dirplayer.rs`) (1.000.036) |
| `src/fsutil.rs` | writing files safely; removing a game's folder with the calls the console allows a title (no `lstat`, 1.000.034), or moving it to `games/.ruffle5-trash` when it refuses (1.000.032) |
| `src/watchdog.rs` | names the step of a game's loop that takes 5 s or more, in ruffle.log (1.000.032) |
| `src/web.rs` | web games: a link file's address, the request to the web helper, the helper sent to the console's payload loader, its answer (1.000.039) |
| `web/r5web.c` | the web helper, a payload of its own (`web/r5web.elf` in the title's folder): waits for Ruffle5 to close, points the web engine (BrowserPS5 RN) at the game, opens it, puts its settings back, opens Ruffle5 again; `web/r5web_test.c` runs its file work and waits on a PC (1.000.039) |
| `src/background.rs` | the menu's moving background: ruffle.rs's logo animation, played by Ruffle at the display's size |
| `src/widgets.rs` | the shared look: Ruffle's colours, buttons, hints, focus halo/ring, ribbons, sparks, easing |
| `src/ui.rs` | the 2D renderer: one instanced SDF-quad pipeline (rounded rects, rings, glows, sheared ribbons, pictures), text, clipping |
| `src/editor.rs` | the controls editor (one game, or all games), in the menu's look; writes Custom Mappings |
| `src/controls.rs` | the mapping as data: defaults, the layered files, writing a file the way presets are written |
| `src/settings.rs` | Settings: rows, values, help lines, `settings.txt` |
| `src/quickmenu.rs` | the in-game menu (hold OPTIONS) |
| `src/keyboard.rs` | the on-screen keyboard |
| `src/library.rs` | favourites, recently played, play time, the last session (recovered after a crash) |
| `src/badges.rs` | 34 badges for using the app, with progress |
| `src/covers.rs` | a game's own cover picture, taken from its frame |
| `src/saves.rs` | Flash saves (SharedObjects) on disk |
| `src/ps5ui.rs` | Ruffle's UI hooks: text boxes open the keyboard, the pointer can be hidden |
| `src/hid.rs` + `shell/hid.c` | a USB keyboard and mouse (system modules loaded first thing in `main()`, functions imported directly; the log shows what the console answers) |
| `src/cpu.rs` | a CPU core of its own for the sound |
| `src/sounds.rs` | the menu's sounds, on their own audio port |
| `src/input.rs` | the DualSense (and USB devices) as keyboard and mouse; menu navigation with auto-repeat |
| `src/cursor.rs` | the pointer drawn over the game |
| `src/audio.rs` | Ruffle's mixer → AudioOut: mixed in f32, clamped to s16 |
| `src/swfinfo.rs` | a SWF's header (version, size, fps, frames) without inflating the movie |
| `src/paths.rs`, `src/fsutil.rs` | where things live; durable and background writes |
| `shell/main.c` | the C title shell: `sceAgcInit`, the ICD entry, toasts, the folders, `sceNetInit` for Flash Browser, the resolver's log lines, the way out (`sceSystemServiceLoadExec("exit")`, 1.000.040) |
| `shell/pad.c` | scePad / AudioOut |
| `Custom Mappings/` | presets shipped in the title's Custom Mappings folder (`dadnme` so far) |
| `controls.txt` | the mapping file's format and the defaults, shipped as a commented example |
| `assets/` | `ruffle-mark.png` (the menu's logo), `logo-anim.swf` (the background) |
| `art/` | `make-art.py`: draws `assets/ruffle-mark.png` and the launch icon `sce_sys/icon0.png` from Ruffle's logo |
| `fonts/` | Inter Regular/SemiBold, Montserrat Medium (SIL OFL 1.1), embedded; `liberation/`: Liberation Sans, Serif and Mono (SIL OFL 1.1) for Shockwave text |
| `build-title.sh` | links the Rust staticlib + RADV archive + runtime into a PPSA title (needs PS5_Vulkan) |
| `tools/online-check.sh` | asks the online sources from the build server, with the same code, and packs the answers |
| `tools/pack-crates.sh` | packs the crates cargo downloaded for this build (and `Cargo.lock`) into parts of 20 MB, so the title can be compiled and tested elsewhere before a build reaches you (1.000.040; from 1.000.041 the archive carries no owner's names) |
| `tools/webkit-recon.sh` | what the server has for building a web engine itself; it only looks (1.000.039) |
| `tools/scrub-paths.py` | takes the build machine's folder paths out of the linked title and the web helper, same length, nothing moved; `build-title.sh` runs it (1.000.041) |
| `tools/repo-audit.sh` | what the build server holds that the repository does not: files, changes made by hand in the outside checkouts (as patches), the toolchain as it is. It only looks, and its zip names neither the server nor the account (1.000.041) |

## What is shipped names no build machine (1.000.041)

Compilers write the path of every source file into a program: Rust for the place a panic names, C
for `__FILE__`. Built on a server, those paths begin with the builder's home folder, and a home
folder's path holds the account's name; `eboot.bin` is what gets handed on. From 1.000.041
`build-title.sh` (V12) runs `tools/scrub-paths.py` on the linked title and on `web/r5web.elf`
before they are converted and signed. Every such path is overwritten with `/builder` and
underscores of the same length, so nothing in the file moves and a panic still names its crate,
file and line. The table of library names the converter reads is left alone (what stays there is
counted and said), and the converter's output is looked at once more. The build log says what was
done:

    ✓ llvm-pie.elf: N place(s) that named this machine's folders now read /builder____ (same length: nothing moved)
    ✓ eboot.elf: this machine's folder paths are not in it

`R5_KEEP_PATHS=1 ./build-title.sh ...` leaves the paths in. To look at a build made before:
`python3 tools/scrub-paths.py --check --prefix "$HOME" build/llvm-pie.elf`.

The same care in what the tools write for sending. The archives (`tools/pack-crates.sh`, the
probes' zips, the build's zip, `apply-update.sh`'s backup) carry no owner's names or ids. The
reports (`crayon-probe`, `dcr-probe`, `tools/webkit-recon.sh`, `tools/repo-audit.sh`) say `~` for
the home folder and do not name the host. A build log and a pasted terminal still show the
server's paths: fine to send to whoever helps, not to post.

Checked on a PC: a C and a Rust program built under a made-up home folder still run and name the
neutral path; files that are empty, missing, cut short or without section headers; a 400 MB file
(0.6 s). Not yet run by a build on the server: its first build shows the two lines above.

## On the console

| where | what |
|---|---|
| `/data/homebrew/PPSA99620/games/` | your games (`*.swf`, or one game per sub-folder); also `ruffle5/` on a USB drive; games from Flash Browser, each in its folder with `cover.png` and `online.txt` (a Flashpoint game: its game data's `content/` too) |
| `/data/homebrew/PPSA99620/Custom Mappings/` | every controls file: the shipped presets, the ones the editor writes, `_All Games.controls.txt` |
| `/data/ruffle5/` | `ruffle.log`, `settings.txt`, the library and badges, `saves/`, `covers/` |
| `/data/homebrew/PPSA99620/web/` | `r5web.elf`, the web helper (1.000.039): copy it with each new build, as `eboot.bin` |
| `/data/ruffle5/web/` | the web helper's files (1.000.039): `r5web.log` (and `r5web.log.1`, the run before), `restore.txt` while the web engine is open, `no-return` if you make it |

Ruffle5 used `/data/ruffle` before 1.000.020; Ruffle-Flash-PS5 uses that folder too, so Ruffle5 now
keeps its own. Mapping files found in the old places (`/data/ruffle/*.controls.txt`,
`games/*.controls.txt`) are moved into Custom Mappings once, at start; the log lists each move.

## Shockwave (Director) games

Ruffle plays Flash. Macromedia Director movies — Shockwave games (`.dcr`), projector games
(`.dir`/`.dxr` with `.cct` casts and Xtras) — are a different format with their own language,
Lingo; Ruffle5 plays them with [DirPlayer](https://github.com/igorlira/dirplayer-rs), a Director
player in Rust, built into the title (`src/shockwave.rs`):

* put a `.dcr` in the games folder, or a game's whole folder (movie, `.cct` casts, `Xtras/`,
  `Projector.ini`, a projector): the menu lists the folder as one game, started by the movie its
  `Projector.ini` names (`[Movies] Movie01=`), else by the movie inside its Windows projector
  (1.000.037: a `.exe` with a Director movie appended — Paul Blart: Mall Cop's `mallcop.exe` holds a
  6 KB movie that mounts Miniclip's loader casts and goes to `paul_blart.dcr`; started on
  `gameloader.dcr`, the first `.dcr` by name, the folder showed the web loader's white screen),
  else its only `.dcr`; its controls are `Custom Mappings/<folder name>.controls.txt`;
* the stage is rendered on the CPU and scaled to the TV: Settings › Display › Scale mode
  *Unscaled* = whole multiples (every pixel the same size), *Zoom to Fit*/*Crop* = as large as fits,
  *Stretch* = the whole screen; Quality Low/Medium = sharp pixels, High and up = smooth;
* keys and the mouse reach the movie as a browser's events would; sound is DirPlayer's, mixed
  without a browser (`native_audio`, MP3 through Symphonia);
* quick menu, controls editor, on-screen keyboard, covers, FPS and play time work as for Flash;
* a shipped preset for *Teen Titans: Battle Blitz* (`Custom Mappings/ttbattleblitz.controls.txt`,
  for a `games/ttbattleblitz/` folder): Square punch (Z), Cross/Circle kick (X), Triangle jump,
  d-pad run/duck, OPTIONS pause (P; hold it for the quick menu).

DirPlayer's tasks and timers run on its own small executor off the web (`native_rt.rs` in the
patch): async-std's runtime needs async-io, whose kqueue reactor does not start on the console
(1.000.021 aborted with "cannot initialize I/O event notification", EINVAL). Nothing in Ruffle5
opens a kqueue now.

Frames follow Director's model, as DirPlayer's own frame loop does: one score frame, then the stage
drawn, at most at the movie's tempo and never a burst of frames to catch up (1.000.024; before, up
to three frames ran per picture, and a game that paces itself — Battle Blitz sets `puppetTempo 999`
and waits inside each frame until 33 ms after the last — showed one frame in three). After each
frame the same steps run as on the web (`run_native_frame` in the patch): the sound channels'
tick (the end of a sound frees its channel and loops or queues the next one; without it every
channel stayed busy and a game ran out of them), the `idle` event and cue points.

`tools/fetch-dirplayer.sh` (run by `build-title.sh`) fetches DirPlayer at a pinned commit into
`vendor/dirplayer` and applies `tools/dirplayer-native.patch`: an embedding API for a native
program (`player/native.rs`), a sound mixer without Web Audio (`player/native_audio.rs`), local
files instead of `fetch()`, browser-console calls compiled out off the web, `rect.intersect()`
returning the overlap (DirPlayer returned the union, so every collision test in a fighting game
hit), its `image` dependency cut to the formats movies use (no AV1 encoder in the build), its
wasm-bindgen pins relaxed to share Ruffle's versions, an rlib-only crate type, and a native task
executor and timers (`player/native_rt.rs`) in place of async-std's runtime, the web frame loop's
per-frame steps for a native host (`run_native_frame`), and a per-row path for sprites drawn
upright onto the stage (`copy_pixels_with_params`: the same pixels as DirPlayer's per-pixel loop,
checked by `dcr-probe --blit-selftest` and `DCR_PROBE_COMPARE=1`, 3 to 4 times faster). Two
film-loop fixes (1.000.026): a film loop assigned to a sprite by Lingo gets the loop's own size when
the sprite is not stretched, as bitmaps already did (DirPlayer kept the score's box of the member
before, so Battle Blitz's opponent portrait drew 2.5 times too large over the fighter grid); and a
blended sprite inside a film loop is laid over the loop's offscreen with its coverage in the alpha
channel, so where the loop is empty the stage shows through it (before, a 30% layer over the cleared
offscreen became an opaque dark box: the selection highlights hid the chosen fighters' portraits).
1.000.032: a film loop on the stage is drawn at the size DirPlayer's WebGL2 renderer gives it (the
loop's own rect, from the cast member); the size worked out from its score's records can be the
whole stage (Trick or Treat Beat!'s Keys_Loop says 432x330 for a 93x50 loop), and the loop was
squeezed by that much: every power in that game (spell, smash, keys, swim) showed as a few dots and
the character vanished while it played; Battle Blitz's fighters and names on the select screen drew
narrowed. Checked with `DCR_PROBE_COMPARE=3` (each stage drawn both ways): only film-loop stages
differ. And a sprite whose foreColor/backColor are set but left at black and white takes the
upright path with a 32-bit picture, as those colours tint nothing (Supersonic RC's whole stage: the
blit went from 11–13 ms to 2 ms a frame on a PC, the same pixels in 630 race frames).
1.000.034: `mouseEnter` / `mouseLeave` / `mouseWithin` go to the front-most sprite under the
pointer that has a script (a behaviour, or its member's script: Director's "active sprite"), not
to the front-most sprite of any kind. Teen Titans Battle Blitz's select screen shows a fighter's
highlight (a sprite with no script) over the fighter's tile on mouseEnter and hides it on
mouseLeave; with the highlight in front, the tile was left on the next frame, the highlight
hidden, the tile entered again — the screen flickered every frame (1.000.032's video). ScummVM's
Director engine also gives these events to one sprite, the front-most that responds to the mouse.
And `the idleHandlerPeriod`, `idleLoadMode`, `idleLoadPeriod`, `idleLoadTag` and
`idleReadChunkSize` (Director 5 movie properties) are kept as a movie sets them and read back
(Virus Raider's startMovie stopped at "Symbol 'idleHandlerPeriod' is not a built-in symbol");
nothing is paced by them.
1.000.028, in the patch: text in a font the movie does not carry (Arial, Times New Roman, Verdana…)
no longer stops the game — DirPlayer asked a browser's canvas for it; off the web `native_text.rs`
lays it out and draws it with the Liberation fonts (`fonts/liberation/`, the advance widths of
Arial, Times New Roman and Courier New), measuring as Chromium's canvas measures (checked against
Chromium: kerning inside words, the "top" baseline, the font box); DirPlayer's own system font
(`charmap-system.png`) is loaded as the web front end loads it; the event loop gets its turn after
each frame, so `mouseEnter` / `mouseLeave` / `mouseWithin` reach the movie; a `go` told to a
film-loop sprite (`tell sprite(n)` … `go 1`) moves that loop's playhead, not the movie's (Battle
Blitz's START button); what a
movie asks of a browser — a message box, `gotoNetPage`, the Flash bridge —
is answered as no browser here can (a notice shown in the game, a refusal the movie sees) instead of
stopping the title; `setPref` / `getPref` keep their files in the game's
saves folder; a file a movie asks for is found whatever the case of its name, as on Windows
(1.000.034: one that is not there goes to the host's fetcher — Flashpoint's server for a
Flashpoint game — and a request that fails is a `net: … not found` line in ruffle.log). A game
from Flashpoint starts as Flashpoint starts it: its launch command is parsed as DirPlayer's web front
end parses it (`parse_launch_command`, a port of its `launchCommand.js`) — the projector's
LeechProtectionRemovalHelp flags and `--do` become Lingo run when the movie loads, `--doBefore`
before, `--go N` after, `--setExternalParam` sets an external param — `the moviePath` is the address
it was published at (DirPlayer's movie path override, so a sitelocked movie runs and the files it
asks for there come from its folder), and every other web address it asks for is read from its
game data (`http://host/path` → `content/host/path`, `set_web_root`); nothing else is fetched.
`dcr-probe/` (at the repository root) runs a movie in DirPlayer on a PC or server and saves the
stage as PNGs — for checking a game before it goes on the console (`DCR_PROBE_LAUNCH`,
`DCR_PROBE_ADDRESS` and `DCR_PROBE_WEBROOT` start it as a Flashpoint game).

1.000.042, in the patch, two fixes from DirPlayer's own unmerged branches, ported. **A movie's own
palette.** A colour given as a palette index (the stage colour, a shape's colours, a field's
fore and back colours) is an index into the palette the movie is in, as Director and ScummVM
resolve it: the last palette the score's palette channel set, carried forward; an entry with
member 0 (Director 5 and later write (castLib, 0)) or naming a palette that is not there changes
nothing; when the score sets none, the movie's default palette from its config if it is one of
its own palette members (South Park "Ask Chef": its kitchen's stage colour 47 is blue in
counter.pict, olive in the system palette), else the system palette as before. A built-in
default palette is still taken from the movie's platform, as before. The upstream fix
(`fix/active-palette-resolution`, fc9cccc) also took a built-in palette in the score for "no
change"; ScummVM does not, nor does this. **MP3 sounds that loop without a gap.** An MP3 member
(Shockwave Audio and MP3 sounds) is played as Director plays it: the decoder's warm-up (1,057
samples, about 24 ms at 44.1 kHz) skipped and the end cut to the member's own sample count, so a
looping sound no longer replays the warm-up at every turn (upstream b3ac033, for the web; here in
`native_audio.rs`). It trims only when the decode is longer than the count by at most a few MP3
frames: a count that does not fit plays the sound as decoded, in full. Checked on a PC:
DirPlayer's own tests (167, 10 of them new; 166 pass, and one is ignored as before) and
`dcr-probe --blit-selftest`; not yet against a game.

### Flash cast members (1.000.036)

A Director movie can hold Flash movies as cast members, and Lingo works them through Director's
Flash Asset Xtra: it reads and sets their ActionScript variables (`getVariable`, `setVariable`,
`sprite(n).someVariable`), calls their functions (`callFunction`, a Flash object handle's methods:
`getVariable(sprite(n), "_level0", 0).mcLoading.gotoAndStop(101)`), moves their timelines
(`gotoFrame`, `sprite.frame`, `play`, `stop`, `rewind`, `callFrame`), makes ActionScript objects in
them (`newObject`) and asks what is under the mouse (`hitTest`, `mouseOverButton`); they answer
with `getURL("event:…")`, `getURL("lingo:…")` and `fscommand`. Game loaders and menus are made
this way: Miniclip's loader (in front of Golfish, Golf Ace, Paul Blart) waits for its Flash intro's
`isReady`, Paul Blart's frame 6 waits for its Flash check's `getURL("event:flash_start_game")` and
its menus are Flash. Until 1.000.036 such a member drew nothing and answered nothing.

Ruffle5 plays them the way DirPlayer's web front end does (its `flashPlayerManager.ts`), with the
Ruffle it plays Flash games with (`src/dirflash.rs`):

* a Flash sprite gets a Ruffle player of its own when DirPlayer shows the member; its first frame
  runs at once, then the Lingo calls made for the sprite before it was there (kept, in order, as the
  web build keeps them); it goes when the sprite stops showing the member;
* it is drawn on the GPU at the sprite's size on the stage, never below the Flash movie's own,
  transparent where the movie draws nothing, read back and put in the sprite with the sprite's
  ink and blend; between score frames the players run at their own frame rates, and a picture
  that changed is drawn into the stage again;
* clicks on a Flash sprite reach its movie (as on the web) and so do the mouse's moves over it
  (its buttons light up); keys go to the Flash sprite clicked last;
* its sound is mixed with the movie's; it loads what it asks for as a Flash game does (the game's
  folder, its web root, Flashpoint's server for a Flashpoint game) and keeps its SharedObjects in
  the game's saves (`flash/`); it runs ActionScript under Settings' script time limit;
* a Flash member whose `fileName` is set to an address gets that movie once it has been fetched
  (the web build leaves it empty unless `preloadNetThing` fetched it first); Miniclip's loader
  sets its intro's to `http://www.miniclip.com/swfcontent/components/intro_as2.swf`, which plays
  where the game's data or Flashpoint's server has that file;
* what Lingo asks goes to `core/src/dirplayer.rs`, added to Ruffle by `tools/ruffle-dirplayer.patch`
  (`tools/fetch-ruffle.sh`, run by `build-title.sh`, puts the pinned Ruffle in `vendor/ruffle`
  and Cargo.toml builds Ruffle from there). It follows DirPlayer's own fork of Ruffle: a variable
  is answered as it is, and DirPlayer writes a number or a boolean as Flash's `String()` does
  when `returnAsString` (the default) asks for text, else hands it over as a number or 1/0
  (1.000.038: 3D Golf's menu asks `getVariable("externalImagesLoaded", 0) <> 1`); an
  object or movie clip as a handle; an object a function returns is kept in the movie
  (`_root.__dirplayer_ref_N`) for later calls; `newObject` makes the object (the web build answers
  a handle to nothing); `callFrame` runs a frame's actions and leaves the playhead (the web build
  goes to the frame); `sprite.playing` is FALSE when Lingo stopped the sprite or the movie's root
  timeline stopped itself.

Not there yet: `setCallback` (a Lingo handler run when an ActionScript object's method is called),
a LocalConnection between a Director movie and its Flash members, `convert(#image, …)` of a
BitmapData, and Lingo reading the variables of a Flash member made for ActionScript 3 (it plays).

### Havok (1.000.038)

DirPlayer's Havok (its own physics in `havok_physics.rs`, standing in for the Havok Xtra) plays
the Golf Ace engine's holes through (3D Golf, zapak 1178, is the copy checked; Golf Ace itself
has the same scripts): a `.hke` in its text form (`BEGIN_WORLD … END_WORLD`) gives the world its
bodies and drag action; `linearMomentum` is mass × velocity; a step reports the contacts of that
step only, a body held on a surface by its resting contact is in contact with it every step (as
the engine reports a body on a surface while it is awake; a game's collision callback is how it
knows what the ball is on), and the held surface must be under the body (a ball over the cup cut
out of its green drops into it). The ball's flight is the drag law's (a 1-wood 204 yards, a
pitching wedge 72, at full power); how far a putt rolls on the green is not checked against
Director (the green has no script drag: only the engine's own).

### Shockwave 3D (1.000.030)

DirPlayer is pinned to its `cham/w3d-fullscreen` branch (b9b9466: its main plus the Shockwave 3D
work — W3D scenes, cameras, lightmaps, motions, Havok). On the web DirPlayer draws 3D cast members
with WebGL2; the patch adds `rendering_gpu/softgl`, a software WebGL2, and compiles the same
renderer (`webgl2/scene3d.rs`, `mesh3d.rs`, `context.rs`, unchanged but for their imports) a
second time against it:

* `gl.rs` is the part of WebGL2 the renderer calls, with web_sys' names and signatures; `state.rs`
  its objects and state (buffers, vertex arrays, 2D textures with mipmaps, framebuffers with depth
  renderbuffers, depth test, culling, scissor, blending, colour mask, polygon offset, clears, blits,
  `copyTexSubImage2D`); `raster.rs` the pipeline (clipping in homogeneous coordinates, top-left
  fill rule, perspective-correct varyings, depth, blending); `texture.rs` sampling as GL ES 3.0
  §3.8 defines it (level of detail from the coordinates' derivatives, the mipmap filters, the
  wrap modes);
* GLSL is not compiled: the renderer's four programs (the model program, particles, post-process,
  outlines) are recognised by their source and run by Rust ports (`programs.rs`); each source's
  fingerprint is kept, so a DirPlayer update that changes one is reported in the log; the model
  program lights per vertex, as Director's own (IFX) renderer did;
* the CPU compositor (`rendering.rs`) puts each 3D sprite where DirPlayer's WebGL compositor does:
  a pass per camera in the sprite's camera list, overlays, the sprite's ink and blend,
  directToStage sprites last, `world.image` when a script asks for it;
* a draw is set up on the game's thread (vertex shading, clipping, triangle setup) and its pixels
  written later, with the draws before it, in row bands by up to 8 threads (`pool.rs`: the work
  CPUs the CPU layout leaves the game, `src/cpu.rs`); every band keeps the draws' order.

It was checked by recording a game's WebGL calls and replaying them in Chromium's WebGL2 with
DirPlayer's GLSL (`dcr-probe/softgl-replay/`): on a Supersonic RC frame, with depth rounded as the
browser's 16-bit depth buffer rounds it, 99.95% of the pixels are within 32 levels of the browser's
and the mean difference is 0.15 levels (the rest: per-vertex against per-pixel lighting on curved
surfaces, and edge pixels). The software keeps depth as f32, so it does not show the z-fighting
the 16-bit buffer gives the web build (staircase-edged black shapes at a distance).

One DirPlayer fix in the patch, found that way: a lightmap behind an empty first texture slot
(Director's lightmap-only layout) is a lightmap, also when it is named "...LightingMap" — Supersonic
RC's ceiling slabs had their lightmap atlas taken for the diffuse texture and sampled far outside
its islands (black slabs, on the web too) — and whether a mesh's second UV set is pre-centered is
decided by the coordinates its faces use, not by vertices no face uses.

ruffle.log gets a "Shockwave 3D" line every 5 s: 3D sprite frames, triangles and pixels per frame,
and the milliseconds a frame takes (in all, setting up the draws, writing the pixels) on how many
threads.

## Web games (1.000.039)

A web game — a Crayon game from app.usecrayon.ai, or any page that needs WebGL 2, Web Audio and a
JavaScript JIT — is not a file Ruffle or DirPlayer can play. It needs a browser engine, and one
exists for jailbroken consoles: BrowserPS5 RN (github.com/ramalhoboss/BrowserPS5,
GPL-3.0-or-later), WebKit drawing through ANGLE and Mesa's zink on the RADV driver this title uses
too. It is not a library: it is a title of its own (PPSA97024) whose interface and network process
are payloads, started through the console's payload loader (port 9021) at every launch, and its
own build guide says it has not yet been built from scratch on another machine. So Ruffle5 does not
contain the engine. A web game here is a link, and playing it hands the console over:

| step | who | what |
|---|---|---|
| 1 | Ruffle5 (`src/web.rs`) | writes `/data/ruffle5/web/request.txt` (the address, the name, the keys), sends `web/r5web.elf` to the payload loader on 127.0.0.1:9021, waits for `ack.txt` |
| 2 | the helper (`web/r5web.c`) | checks what a title cannot see — BrowserPS5 RN is installed, no update of it is waiting — and answers yes, or why not (a no is a notification, and the menu stays) |
| 3 | Ruffle5 | saves and closes, as on Circle held (1.000.040: the system is asked to end it, no error box) |
| 4 | the helper | waits until no app has been in front for 2 s, then 2 s more; writes what it will change to `restore.txt`; in the engine's `settings.txt` makes the game the home page and the start "home"; gives the site "Controller as keyboard" the first time; adds a user script that asks for the whole screen at the first press; asks the system for PPSA97024 |
| 5 | the helper | sleeps while the engine is open; 6 s after it is gone puts the engine's files back as they were, checks them once more, and asks the system for Ruffle5 again |

Why a helper: a title cannot start a program and cannot see `/user`, where the engine keeps its
settings; a payload can. Why the waits: BrowserPS5's own notes record the console going down twice
when a title was asked for while another's processes were still ending (its `play_after`, whose
pattern the helper follows).

**What you need on the console**: BrowserPS5 RN installed and opened once by itself (its README
says how; it was tested by its author on firmware 13.60 only), and what it needs at every start:
a payload loader on port 9021 (etaHEN's) and ShadowMountPlus. And `web/r5web.elf` beside
`eboot.bin`: build-title.sh puts it in `build/app/PPSA99620/web/`.

**A link** is a text file, `<name>.url` (or `.weblink`), in the games folder, or in a folder of
its own with a `cover.png`:

    https://app.usecrayon.ai/play/76dbd04f-0684-4486-8cc4-eae0585295e8

is enough. More, if you like, one `key = value` a line: `title = Goku: Four-Star Road`;
`keys = arrows`, `wasd` or `off` (what the controller is on that site the first time); `fullscreen
= off`. A Windows Internet shortcut is read too. The first start of 1.000.039 writes two into the
games folder: **Crayon Arcade** (Crayon's own list of games, to pick from with the engine's
cursor) and **Goku - Four-Star Road** (the test game). Deleted, they stay deleted. The menu lists
links as WEB GAME, in the category Web (R2); Favorites and Recent work; Triangle (the controls
editor) does not apply.

**In the engine**: the left stick moves the cursor and Cross clicks. A click of the touch pad
gives the controller to the game — the D-pad and left stick are the arrow keys (or W A S D), Cross
is space, Square / Triangle / Circle are Z / X / C (J / K / L with W A S D), L1 Q, R1 E, L2
Shift, R3 Enter, Options Esc, the right stick the mouse and R2 its button — and another click
takes it back. Options (with the controller back) opens the engine's menu: Controller as keyboard
(arrows, W A S D, off: kept by the engine for each site), Full screen, Quit. The first press on
the game's page asks for the whole screen; Circle (with the controller back) leaves it. Quit, or
closing the app from the PS button, ends the game: about 12 seconds later Ruffle5 is open again
(a notification says so). An empty file `/data/ruffle5/web/no-return` turns the coming back off.

**What is changed in the engine, and put back**: `settings.txt`'s `startup`, `home_kind`,
`home_url`, `fullscreen`, `gamepad` (and `last_url`, which the engine writes); `last-tabs.txt`;
one user script in `extensions/`. A line for the site in `padkeys.txt` is added once and then left
to the engine's own menu. If the console loses power with the engine open, `restore.txt` is still
there: the next start of Ruffle5 sends the helper to put things back. Nothing else of the engine's
is read or written; its history will list the game's page, as for any page.

**Browsing Crayon's games** is Crayon's own Arcade page in the engine. Ruffle5 does not fetch
Crayon's list itself: Crayon has no public API, and its terms (14 October 2026) do not allow
scraping or automated access it has not approved.

**Built on the server, not yet run on a console.** The build of 1.000.040 (20 November 2026)
compiled the new Rust and the helper, linked, converted and signed. Checked on a PC: `src/web.rs`'s tests (the link format, the request,
the helper sent to a stand-in loader, each refusal), and `web/r5web_test.c` (the helper's file
work and every wait against a pretend console: there and back, the engine not starting, another
app started meanwhile, the engine writing its settings late, a run cut off). The system calls are
the ones BrowserPS5's `play_after` makes. What the first run on a console will show is in
`/data/ruffle5/web/r5web.log` — send it with `ruffle.log`.

This does not change Flash or Shockwave. In particular the web engine's JavaScript JIT does
nothing for Shockwave 3D: DirPlayer here is already native code, and its 3D is slow because
`softgl` draws it on the CPU (above), not because of an interpreter.

## The menu

The look is Ruffle's: its blue and orange, its logo beside the name, and the ruffle.rs logo
animation playing behind everything (Settings › App can turn it off). The layout follows
ProsperoStore's home screen: a big stage for the focused game, a shelf of tiles below. The focused
cover breathes a soft glow, a ring with a running light goes round its border, and a leaning
Ruffle ribbon sits under its name; tiles lift and wobble as the focus lands, the stage crossfades
between games, and a ribbon wipe carries you into a game and back out.

| pad | in the menu |
|---|---|
| d-pad / left stick | move (held: repeats) |
| Cross | play the focused game / open a Settings row |
| Triangle | this game's controls editor |
| Square | favourite / unfavourite |
| L2 | search (on-screen keyboard, or type on a USB keyboard); the keyboard shows what is typed (1.000.033) |
| R2 | category (1.000.033): All · Flash · Shockwave · Shockwave 3D · Web (1.000.039) · Animations, each with its count |
| L1 / R1 | Games · Favorites · Recent · Badges · Flash Browser · Settings |
| OPTIONS | delete the focused game (1.000.028): Cross deletes, Circle keeps; its saves, cover and play time stay |
| Circle, held | close Ruffle5 |

**Closing** (1.000.040). Until now Circle held ended in the system's error for the game. The title
returned from `main()`, and the runtime's `exit()` ran the static destructors while RADV's, the
sound's and the workers' threads were still at work: the likeliest cause (BrowserPS5's title
crashed exactly there; the console's own record of Ruffle5's crash was not seen). Now Ruffle5 saves, then asks
the system to end it (`sceSystemServiceLoadExec("exit")`, `shell/main.c` V9) with everything still
open, as when a title is closed from the home screen, and waits to be ended from outside. It is
the call BrowserPS5's title ends with, for the same reason. ruffle.log's last lines are then
`exit: Circle held: asking the system to end the title ...` and `exit: sceSystemServiceLoadExec =
0x...`; a line `still running 15 s after that` means the console did not end it, and the old end
(with its error) followed. A start that fails leaves the same way. The build of 1.000.040 has one
import more than 1.000.038's (413 for 412): this call, which the SDK's library has, so it is
bound at link time; whether the console's own library answers it on a given firmware is what
`ps5_exit_to_home` asks first. Not yet run on a console.

**Categories** (1.000.033, R2 on Games, Favorites and Recent; All at each start): every game is in
one of Flash, Shockwave, Shockwave 3D and Animations. A Director game is *Shockwave 3D* when one of
its files has a Shockwave 3D cast member — an Xtra member whose record holds the type
`shockwave3d`, as DirPlayer itself tells them (`src/dir3d.rs`; a game in a folder of its own counts
every Director file beside its movie, so Paul Blart's loader counts its 3D movie). The movie's Xtra
list is not used: a loader can list the 3D Xtra and have no 3D member. Each file is read once; the
answers are kept in `/data/ruffle5/shockwave3d.txt` by size and time. *Animations* are the movies
Flashpoint calls animations (its Animations library; `kind = Animation` in the game's online.txt
from 1.000.033 on) and every movie or folder in a folder named `Animations` in the games folder or a
USB drive's `ruffle5` folder. The stage says which (*Shockwave 3D game*, *Flash animation*).

**Flash Browser** (1.000.027 as *Online*, Flashpoint 1.000.028, renamed and moved last before
Settings 1.000.029): games and movies from three lists, R2 switching
between them — the Internet Archive's Flash collection (`softwarelibrary_flash`, the movies
archive.org itself plays with Ruffle: found through its search API, most downloaded first, its
sub-collections left out), Flashpoint Archive's Flash games (1.000.033, `platform:Flash`, A to Z)
and its Shockwave games (`platform:Shockwave`, A to Z), through flashpointarchive.org's search API.
A Flash game Flashpoint's own launcher plays with Ruffle (its `ruffleSupport`) is marked *Ruffle*.
A Flashpoint game comes as its game data (a zip, checked against its SHA-256) when it has one —
`content/<host>/<path>`, the files at the addresses it was published at — and plays as if from its
address; the files it loads by web address are read from `content/` (`src/navigator.rs`), as
Flashpoint's own proxy serves them. One without game data comes as its movie alone, from
Flashpoint's legacy server; the files it loads that are not on the console are asked of that
server when the game asks for them (1.000.034, `src/fpfetch.rs`; before, they were not fetched),
as Flashpoint's own game server does (FlashpointGameServer: the game data, then its `htdocs`, then
`infinity.flashpointarchive.org/Flashpoint/Legacy/htdocs/<host>/<path>`, never a server script),
and kept where they were looked for, so the next time they are on the console. The game waits
while a file comes; each one is a `net:` line in ruffle.log with its size and seconds. Flash Museum was a
source until 1.000.032: its file server refused the movies on the console (403 Forbidden), so it
was taken out; games fetched from it before still play. L2 searches the current list.
Flashpoint's search (FPA-Rust, the archive's search library) looks for each word in the title, an
alternate title, the developer, the publisher and the series, in one platform per list; a search
that finds nothing in its list is asked again without the platform (1.000.033), and the page names
what the archive has and on which platform — Cross goes to the other list when it is Flash or
Shockwave (1.000.032's single Flashpoint list was Shockwave only: no Pyongyang Racer, a Flash
game).
Cross fetches the focused one and plays it, Square only fetches it; it lands in the games folder in a
folder of its own — the movie (and, from the Internet Archive, the small files beside it in the
item: levels, sounds, XML), its picture as `cover.png`, and `online.txt`, which names the source,
the movie to play and the title to show — so it is an ordinary game from then on. Circle cancels a
download. Nothing touches the network until the tab is opened.

A Flashpoint entry is fetched as the archive's own launcher fetches it: its game data — a zip of the
files at the addresses the game was published at, `content/<host>/<path>` — from
download.flashpointarchive.org (download.unstable.life when that fails), checked against the
SHA-256 the archive lists, and unpacked into the game's folder; an entry without game data gets its
movie from the archive's legacy server, with the external casts the movie names. `online.txt` also
keeps how the archive starts the game — its Shockwave Projector command (`launch`: the movie's
address and flags such as `--forceTheExitLock 0` or `--do "…"` Lingo), the address (`url`) and the
folder that holds its files by address (`webroot = content`) — and Ruffle5 hands DirPlayer all
three (see *Shockwave*).

A game stays in the games folder after it is played; Settings › Library › *Keep online games* Off
deletes a game fetched in this run of Ruffle5 when it is left (its saves stay; 1.000.035 — before,
any game from Flash Browser, one fetched in an earlier run too), and OPTIONS on any game's tile
deletes it there and then.

**Pretend to be on** (Settings › Player; 1.000.035 for Shockwave games too): the address a game is
told it was loaded from — a Flash game's `_url` / `loaderInfo.url`, a Director movie's `the
moviePath` and `the movieName` (the files under that address are still read from the game's
folder) — on a chosen site (Newgrounds, Kongregate, Armor Games, Miniclip, Addicting Games, Y8,
Shockwave.com), or **Automatic** (`src/pretend.rs`): the movie is read — a Flash movie decompressed,
a Director movie's resources — and the site whose domains it names most often (as whole names:
"y8.com" in "www.y8.com", not in "heavy8.com") is the one the game is told it runs on; a movie that
names none is told nothing. A game whose source gave it an address (a Flashpoint game's online.txt
`url`) keeps that. Read on a PC: Paul Blart's gameloader.dcr names Miniclip 10 times, its
paul_blart.dcr Shockwave.com 12 times; Trick or Treat Beat!, Battle Blitz and Supersonic RC name
none of the sites. A Director movie is given the http:// form of the address (Miniclip's game
loader tests `the moviePath contains "http:"`). With an address, a movie the first one goes to keeps
its own name in that folder (DirPlayer had kept the first movie's name: Battle Blitz, whose
wrapper goes to game.dcr, stopped at its title); `getStreamStatus` and `netDone` by address find
what `preloadNetThing` asked for.

Removing on the console (1.000.034). The console refuses `lstat` to Ruffle5 in the games folder
and in `/data/ruffle5` ("Operation not permitted"), while `stat`, listing a folder, `unlink`,
`rmdir` and `rename` work (1.000.032's `files: removing in …` lines). Rust's `remove_dir_all` asks
`lstat` first, and 1.000.032 and 1.000.033 told a folder from a file, and whether a removal had
worked, with `lstat` too, so a refused `lstat` read as "gone": Delete and Keep online games Off said
`menu: deleted …` and left the game there, and nothing went to the trash. A game's folder is now
removed by listing it — an entry is a folder when the listing says so, or when it can be listed —
with `unlink` for each file and `rmdir` for each folder, deepest first, and it is gone only when
`stat` no longer finds it (`src/fsutil.rs`). What the console still refuses moves into
`games/.ruffle5-trash/` (1.000.032): the game leaves the menu (a folder whose name starts with a dot
is never listed), the files stay on the disk until they can be removed. Each start tries to empty
it and says in ruffle.log what is left and why; you can also delete the folder over FTP. The log's
`files: removing in …` lines say what removing a file, an empty folder and a folder of files
answers in the games folder and in `/data/ruffle5`, whether renaming works, and whether `lstat`
is refused.

HTTPS is `net/`'s: rustls 0.23 with RustCrypto's algorithms (no C, no assembly) and Mozilla's root
certificates compiled in, on the console's own sockets and resolver; the title calls `sceNetInit`
first (a title's sockets answer EACCES before it). Names are looked up by the kit's `evo_dns.c`
(`getaddrinfo` over `sceNetResolver*`, the DNS the console's network settings name), compiled into
the eboot; its `dns:` lines go to ruffle.log. 1.000.027 and 1.000.028 linked the platform layer's
`ps5_getaddrinfo` in its place (PS5_Vulkan's link recipe binds it with `--defsym`), which answers
every lookup "Non-recoverable failure in name resolution"; `build-title.sh` V10 takes that binding
out and checks the image for the resolver. Requests say `User-Agent: Ruffle5/<version>
(PlayStation 5 Flash player; +https://github.com/TheUnwelcomed/RUFFLE5)`. `tools/online-check.sh`
runs the same code on the build server against the three sites and packs what they answered.

**Settings**: *Display* — Resolution (4K / 1080p), quality, scale mode, letterbox, alignment;
*Player* — frame rate, Flash Player version, runtime, load behaviour, script time limit, dummy
ExternalInterface, a pretend site for sitelocked games; *Controls & Sound* — controls for all
games (the editor), the on-screen keyboard (its size and place for every game), keyboard for text
boxes, USB mouse speed, game volume, menu sounds; *App* — animated
background, screensaver, FPS counter, automatic covers, badges; *Library* — rescan, clear recent,
keep online games; *About*.

## In a game

| pad | |
|---|---|
| OPTIONS, held (or Esc on a USB keyboard) | the quick menu: resume, restart, volume, controls, keyboard, take a cover picture, FPS counter, back to games |
| L2 (by default) | the on-screen keyboard (a text box in the game opens it too) |
| on the keyboard | d-pad picks a key, Cross types it, Square deletes, Triangle types a space, L1 moves it on round the screen, R1 across it, Circle closes it |

A game without a picture gets one from its own frame after 8 seconds (Settings › App).

## Controls

The pad does what `src/controls.rs` says, by default:

| pad | Flash |
|---|---|
| d-pad, left stick | arrow keys |
| Cross / Square / Triangle / Circle | Space / Z / X / C |
| L1 / R1 | Shift / Control |
| L3 / R3 | A / S |
| Options | Enter |
| touchpad | the mouse: touch to point, press to click |
| right stick | moves the pointer |
| R2 | left mouse button |
| L2 | the on-screen keyboard (it was the right mouse button before 1.000.020) |

Change them without editing files: **Triangle** on a game opens its controls editor, **Settings ›
Controls & Sound › Controls for all games** the one for every game. Pick a button, then what it
does (Cross sets it, Square adds or removes a key so one button can press up to four, Triangle
resets a row). Leaving saves a file to Custom Mappings written like the shipped presets: a comment,
then only the lines that differ.

### The on-screen keyboard (1.000.031)

Its own settings, per game or for every game, like the rest of the controls: **Settings › Controls
& Sound › On-screen keyboard** (every game), **Keyboard for this game** in the quick menu, or the
**On-screen keyboard ›** row at the end of either controls editor.

| setting | |
|---|---|
| Made for | ready-made settings for kinds of game (below); "Your own" when the rows say something else |
| Size | Large (804 x 594 of the 1920 x 1080 screen, as before), Medium (659 x 496), Small (518 x 396), Mini (384 x 240: no title, no button hints) |
| Opens at | bottom, bottom left, left, top left, top, top right, right, bottom right |
| The game | under the keyboard (it keeps the whole screen) or beside it (while the keyboard is open the game is shown smaller in the part of the screen the keyboard leaves free, none of it hidden) |
| Background | solid, 80, 60 or 40% (the game shows through where it is under the keyboard) |

| made for | size, place, the game, background |
|---|---|
| Typing a name or a code | Large, bottom, under, solid (the keyboard as before) |
| RPG and turn-based | Small, bottom right, beside, solid: the map, the menus and the question stay in view |
| Typing games | Medium, bottom, beside, solid: the words to type above the keys |
| A key now and then | Mini, top right, under, 60%: one key from time to time, the game keeps the screen |

The page shows a map of the screen with the keyboard and the game where they will be; **Square**
shows the keyboard at full size where it will open (in a game, the paused game moves out of its way
as it will), where L1 / R1 move it, Left / Right size it, Up / Down set its background and Triangle
puts the game under it or beside it. With the game beside it, a Flash game's stage is shown without
Ruffle's letterbox around it, so it gets as much of the free part as its shape allows; a Director
stage is fitted the same way.

The menu's search keyboard (1.000.033) has settings of its own, Settings › Controls & Sound ›
Search keyboard: its size, where it opens and its background, starting from the keyboard for all
games (so a change there reaches it until it is given its own), kept in `Custom Mappings/_Menu
Search.keyboard.txt`. It shows what is typed in its head, with a caret (Mini, which has no head: in
a box above or below it).

The files are layered, generic first: the defaults; `controls.txt` in the title folder (all
comments); `Custom Mappings/_All Games.controls.txt`; the game's own
`Custom Mappings/<movie>.controls.txt` (or a shipped preset such as `dadnme.controls.txt` — Dad 'n
Me: Cross/Triangle = A, Square/Circle = S, R1 = Q); then a `<movie>.controls.txt` beside the SWF.
`ruffle.log` lists every file read and every line applied.

## The log

`/data/ruffle5/ruffle.log` (FTP). Since 1.000.032 it keeps the runs before (each starts with a
`==== Ruffle5 started <date> ====` line); past 1 MB the oldest are cut, keeping the last 512 KB.
A step of a game's loop that takes 5 s or more is named (`watchdog: <game>: still in <step> after
<n> s`, then how long it took): a game that hangs says where. While a game plays, every 5 s, in
Ruffle-Flash-PS5's format so the same SWF can be compared in both players:

```
[Game] 5 s: 300 ticks, 300 frames drawn, 0 read back, 0 readbacks failed, root frame Some(42), playing true
[Game] ms per loop: game 1.2, jobs 0.0, draw 2.9 | per frame drawn: readback 0.0 | overlay 0.3, present 11.8
[Game] 3840x2160 4K: 60.0 fps drawn, 60.0 presents/s
```

*game* is Ruffle's tick (ActionScript and the timeline), *jobs* its background work, *draw*
building and submitting the frame, *readback* copying a frame to the CPU (Ruffle5 does that only
for a cover picture; Ruffle-Flash-PS5 does it every frame), *overlay* the pointer, menus and the
1080p scale pass, *present* waiting for a swapchain image and showing it (time spent waiting for
the TV's refresh lands here). 3a's success line is `ok   wgpu on RADV: 3840x2160 …` then
`RADV present OK`.
