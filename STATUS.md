# Where Ruffle5 is (26 November 2026)

What works, what has only been built, what has only been checked on a PC, and what is still
open, for the two pieces of work on this branch: Shockwave (Director) games and web games (Crayon).
Each line says how it is known: **on the console**, **built on the server**, or **on a PC**.

## Builds

| version | state |
|---|---|
| 1.000.038 | the last version run on the console |
| 1.000.040 | **built on the server** (20 November): compiled, linked, converted and signed; 413 imports, each one exported by the title's libraries; `eboot.bin` 67 MB; the web helper `r5web.elf` (145 KB) built in full, with the process list it logs on its first runs. Not run on the console |
| 1.000.041 | 1.000.040's code; the build takes the build machine's folder paths out of what is shipped. Not built on the server |
| 1.000.042 | in this branch: two DirPlayer fixes (below). Not built on the server yet |

Away from the server: since 20 November the whole title, with Ruffle and DirPlayer, compiles on a
PC from the crates in `Cargo.lock`, and its 91 tests pass there (a PC's target, not the console's).
The crates themselves are kept outside the repository (`ruffle-ps5-title/tools/pack-crates.sh`
packs them).

## Shockwave (Director) games

How it is built: DirPlayer, a Director player in Rust, compiled into the title, with
`ruffle-ps5-title/tools/dirplayer-native.patch` for a native host (no browser). Details:
[the title's README, "Shockwave (Director) games"](ruffle-ps5-title/README.md#shockwave-director-games).

**What plays**

* 2D Director movies (`.dcr`, and projector folders with `.cct` casts, `Xtras/`, `Projector.ini`
  or a Windows projector): the stage drawn on the CPU and scaled to the TV, keys and the mouse as
  a browser would give them, DirPlayer's sound mixed without Web Audio, fonts a movie does not
  carry drawn with the Liberation fonts.
* Flash cast members inside a Director movie, played by Ruffle (1.000.036).
* Shockwave 3D, drawn by a software WebGL 2 (`softgl`) on up to 8 threads, checked against
  Chromium's WebGL 2 on a Supersonic RC frame (99.95% of pixels within 32 levels).
* Havok physics: the Golf Ace engine plays its holes through (1.000.038, in the probe).
* Checked in `dcr-probe` on a PC: Teen Titans Battle Blitz, Trick or Treat Beat!, Supersonic RC,
  3D Golf, The Jetsons' Longshot Golf, 3D Blast Billiards, 3D Pool, Battle Ready.

**Open**

| what | known from | state |
|---|---|---|
| Shockwave 3D is slow | on the console | the 3D is drawn on the CPU (`softgl`); the GPU is not used for it. The web engine's JavaScript JIT does not apply: DirPlayer is native Rust, not JavaScript |
| Paul Blart: Mall Cop does not load its first level properly | on the console | not looked into yet: needs `/data/ruffle5/ruffle.log` from such a run |
| DirPlayer's other branches | on GitHub, 26 November | every branch checked against Ruffle5's pin (b9b9466). DirPlayer's `main` has nothing the pin lacks. `RasmusKD-engine-fixes` (21 fixes) is in the pin already, rebased into `main` under other commit names (found by applying each). So are `v31-fixes`' 2, in fuller forms. Of the rest, two fixes for playing were missing and are in 1.000.042's patch: a movie's own palette for its colours, and MP3 sounds that loop without a gap (README, "Shockwave"). Left out: a change to how frame-script behaviours get events (never merged upstream in seven months; it could deliver frame events twice), a `charPosToLoc` fix for code the pin has rewritten, and tooling (`feat/castpack`: decompiler and script export) |

**Next**

1. Paul Blart's `ruffle.log`, to see where the first level stops.
2. 1.000.042 built, and a game with a looping MP3 soundtrack and one with a custom palette tried in
   `dcr-probe` on the server (the server's `dcr-probe/` folder is older than the repository's:
   1.000.042's update brings the new one).
3. Shockwave 3D speed: measure where a frame's time goes on the console (the "Shockwave 3D" line
   `ruffle.log` writes every 5 s), then decide between a faster software path and drawing the
   3D on the GPU through the RADV driver the title already has.

## Web games (Crayon)

How it works: a web game is a link (`<name>.url`) in the games folder, listed under **Web**.
Choosing it hands the console over to the web engine **BrowserPS5 RN** (PPSA97024, installed
separately) through a small helper payload (`ruffle-ps5-title/web/r5web.c`). The helper sets the
game as the engine's start page, in full screen, with the controller as the keyboard, opens the
engine, puts its settings back afterwards and opens Ruffle5 again. The first start writes two
links: **Crayon Arcade** (Crayon's own game list, for browsing) and **Goku - Four-Star Road** (the
test game). Details: [the title's README, "Web games"](ruffle-ps5-title/README.md#web-games-1000039).

| what | known from | state |
|---|---|---|
| the hand-off code (Ruffle5's side and the helper) | built on the server; on a PC | built with the console's SDK (1.000.040). On a PC: the helper's 208 checks against a pretend console, `src/web.rs`'s 8 tests. Not run on the console |
| the clean close (Circle held, and the hand-off) | built on the server | Ruffle5 now asks the system to end it (`sceSystemServiceLoadExec("exit")`) instead of returning from `main`, which ended in the system's error box. Not run on the console |
| BrowserPS5 RN on firmware 10.01 | its README | not known. Its author tested on 13.60 only; a user reports 11.20 working and 12.20 not starting. Unchanged since 1.0.0-rc17 (18 November; checked 26 November). It needs a payload loader on port 9021 (etaHEN's, as on this console) and ShadowMountPlus |
| what a Crayon game asks of a browser | `crayon-probe` on the server | the self-test page (WebGL 2, Web Audio, WebAssembly, storage) ran in Chrome on the server, and its report sets each feature against the engine's documentation. The engine has WebGL 2 and Web Audio; WebAssembly runs without its JIT tiers, so a heavy module is slow; storage is not documented. Crayon's own games were not probed: Crayon's terms (14 October 2026) do not allow automated access it has not approved, so the probe refuses its addresses without `--i-have-permission` |
| browsing Crayon's catalogue | by design | Crayon's own Arcade page in the engine. Ruffle5 does not fetch Crayon's list: there is no public API, and the terms above |

**Next, on the console** (each needs the one before it):

1. 1.000.041 built and copied over (`eboot.bin`, `sce_sys/` and `web/`).
2. The close: open Ruffle5, hold Circle; it should reach the home screen with no error box.
3. The engine by itself: BrowserPS5 RN installed and opened once from the home screen. If it does
   not start on 10.01, the web part waits; nothing else depends on it.
4. A web game: Games › R2 until Web › Goku - Four-Star Road › Cross.

What to send after each: `/data/ruffle5/ruffle.log`, and after step 4 also
`/data/ruffle5/web/r5web.log`.
