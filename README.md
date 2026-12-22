# Ruffle5 — Flash and Shockwave (Adobe Director) games on a jailbroken PS5

**Ruffle5** is a native homebrew title for a jailbroken **PlayStation 5** that plays
**Flash games** (`.swf`) and **Shockwave games**: Macromedia / Adobe Director movies (`.dcr`,
`.dir`, `.dxr` with their `.cct` casts), **Shockwave 3D** included. It shows up as a tile in the
Games row and is played with the DualSense, or a USB keyboard and mouse. Flash runs on
[Ruffle](https://github.com/ruffle-rs/ruffle), the Flash Player emulator, on the console's own GPU.
Shockwave runs on [DirPlayer](https://github.com/igorlira/dirplayer-rs), a Director player
written in Rust, built into the title. Both are written in Rust and compiled for the PS5. It is a
way to keep playing the web games of the 2000s on the console, such as Miniclip's and Cartoon
Network's, and those kept by [Flashpoint](https://flashpointarchive.org).

* **Download:** [Releases](https://github.com/TheUnwelcomed/RUFFLE5/releases). The newest build run
  on the console is 1.000.038. It is installed in `/data/homebrew/` like other homebrew titles;
  the steps are in [`RELEASE-NOTES.md`](RELEASE-NOTES.md).
* **Newest source:** this branch, up to 1.000.042. 1.000.039 to 1.000.042 have not been run on the
  console yet. Where each piece stands, and what is known from the console, from a build or only
  from a PC, is in [`STATUS.md`](STATUS.md).

## Shockwave (Adobe Director) on PS5

Director movies are a different format from Flash, with their own scripting language, Lingo.
Ruffle5 plays them natively: no browser, no Shockwave plugin.

**What it handles**

* Shockwave movies (`.dcr`), and projector games: a game's whole folder with its `.dir`/`.dxr`
  movie, `.cct` casts, `Xtras/`, `Projector.ini` or Windows projector (`.exe`), listed as one game;
* the stage drawn and scaled to the TV; keys and the mouse delivered as a browser would deliver
  them; sound mixed natively, MP3 and Shockwave Audio included;
* **Shockwave 3D** (W3D), drawn by a software renderer on the console's CPU;
* Havok physics (the Golf Ace engine), Flash cast members inside a Director movie (played by
  Ruffle), Director's film loops, text and fonts;
* per-game controller presets (`Custom Mappings/`), covers, the quick menu, like Flash games.

**On a PS5** (reported from the console)

* Teen Titans: Battle Blitz plays to its fighter-select screen. Two faults were seen on the
  console and fixed after: a pink block (1.000.024) and a flickering hover (1.000.032).
* Shockwave 3D games start and run, slowly: the 3D is drawn on the CPU, not the GPU.
* Paul Blart: Mall Cop starts from its projector, but its first level does not load properly yet.

**Checked on a PC only, with `dcr-probe`:** 3D Golf (holes 1 and 2), The Jetsons' Longshot Golf,
3D Blast Billiards, 3D Pool, Battle Ready, Supersonic RC, Trick or Treat Beat!.

**`dcr-probe`** plays a Director game in DirPlayer on a PC or a server, with no browser and no
console. It saves the stage as a PNG every 2 seconds, with the log and timed input, so a game
can be checked before a build reaches the console.

## Flash on PS5

Flash games (`.swf`, or a folder with its own files) play in Ruffle on the console's GPU (wgpu on
a statically linked RADV Vulkan driver), at up to 4K. Ruffle5 has its own menu (Games,
Favorites, Recent, Badges, Settings), a controls editor, an on-screen keyboard, saves, covers and
Ruffle's player options. In the newer builds, a Flash Browser tab finds games in the Internet
Archive and in Flashpoint.

## How it was built

This began as an experiment in bringing Ruffle to the PS5 as a native homebrew title, the way
[Jelly5](https://github.com/02dnot/jelly5) brought Jellyfin and
[PS5_RetroArch](https://github.com/mihawk-99/PS5_RetroArch) brought RetroArch. The plan, the
decisions and every measurement taken on the console are in
[`docs/ruffle-ps5-plan.md`](docs/ruffle-ps5-plan.md).

## Status (2026-12-21)

| milestone | state |
|---|---|
| 1 — Rust's standard library on the console, as a Games-row title | **done, 10/10 checks on hardware** (threads, clocks, files, directories, 64 MB allocations, random, TCP in and out of the sandbox) |
| 2 — Flash on the TV as a payload (SDL2 + Mesa/zink on RADV + Ruffle core) | set aside: RADV runs in a payload process, but every launcher that gives a payload the GPU's memory budget is refused by `libSceAgc` (`FS Table offset has shifted`) — see the plan, §5j–5l |
| 3 — the standalone title: Ruffle's wgpu renderer on a **statically linked RADV** | **done — Ruffle plays Flash on the console** (2026-10-21): `ruffle-ps5-title/` builds a 43 MB Games-row title (Rust std + Ruffle + wgpu 30 + the RADV archive + the SDK fork's platform layer); wgpu comes up on RADV in 60–90 ms and presents at 1920x1080 through `VK_KHR_display` on VideoOut; the DualSense is the keyboard and mouse, sound goes through AudioOut |
| 4 — the product, **Ruffle5** | released and in use: 1.000.038 is the newest build run on the console; Shockwave (Director) games since 1.000.021; Shockwave 3D, Havok and Flash inside Shockwave since; web games handed to a web engine (1.000.039 on, not yet run on the console). Where each piece stands: [`STATUS.md`](STATUS.md) |

## What is here

| directory | what |
|---|---|
| `ruffle-ps5-m1/` | the Rust toolchain for the PS5: a custom target spec (`x86_64-sie-ps5.json`, FreeBSD-11 ABI, no native TLS), `build-std`, a C shim that gives std what the console lacks or refuses (`shim/ps5_shim.c`), and the milestone-1 test program (`src/lib.rs`). `build.sh` builds it as an elfldr payload. |
| `ps5-rust-title/` | packages the same Rust code as a PPSA title for `/data/homebrew` (ShadowMount+): a C shell, the PIE→module converter and FSELF signer from Jelly5's toolkit (`native-app/`, GPL-3.0, BlackBearReloaded), the title-mode shim (no raw syscalls), and the checks that catch what a sandboxed title cannot do. `build-title.sh` does it all. |
| `ps5-gl-probe/` | milestone 2, step 1: a C payload that drives SDL2 → EGL → zink → RADV on the console and logs every step (`/data/ruffle/gl-probe.log`). Needs pacbrew ≥ v0.41.1 and its Mesa shared objects on the console. |
| `ruffle-ps5-title/` | milestone 3: the Ruffle title. `build-radv-server.sh` builds PS5_Vulkan's RADV archive on a shared Ubuntu 22.04 host with no root (the host LLVM 18 from LLVM's own packages, every build job-capped); `build-title.sh` builds the title from the m1 target, ps5-rust-title's tail and PS5_Vulkan's `radv-link.sh`; `src/gpu.rs` brings wgpu up on the static RADV (`tools/wgpu-hal-ps5-surface.patch` lets wgpu 30 adopt the title's `VK_KHR_display` surface); `src/lib.rs` is phase 3a (clear the screen) and, behind `--ruffle`, 3b (play a SWF). |
| `dcr-probe/` | plays a Director (Shockwave) game in DirPlayer on a PC or a server and keeps the stage as PNGs, the log and timed input: how Shockwave is checked before a build reaches the console. |
| `crayon-probe/` | the same for a web game: runs it in a headless Chrome on the server (no root) and brings back pictures, the page's console, its network requests and the browser features it used, set against what the PS5's web engine (BrowserPS5 RN) documents. |
| `docs/` | the plan and the findings, section by section, as they were made. |

## Building

- The Rust side needs the [ps5-payload-dev SDK](https://github.com/ps5-payload-dev/sdk), LLVM 18 and a
  Rust nightly with `rust-src` (`ruffle-ps5-m1/build.sh --setup` fetches what it can). A stable toolchain
  works with `RUSTC_BOOTSTRAP=1`.
- The title needs, in addition, a C++20 compiler for the converter (built on first use).
- The GL probe needs the [pacbrew](https://github.com/ps5-payload-dev/pacbrew-repo) SDK tarball
  (v0.41.1 or later), which carries Mesa 26.2 for the PS5 and the SDL2 that loads it.

### What the build fetches from elsewhere

None of this is in the repository; the scripts fetch it, at these versions.

| what | from | pinned by |
|---|---|---|
| Rust nightly with `rust-src` | rustup | the scripts take `nightly` as it is installed; the one that built 1.000.038 to 1.000.041 is rustc 1.101.0-nightly (07e526db9 2026-10-19), `nightly-2026-10-20` |
| LLVM 18.1.8 | llvm-project's release tarball; apt.llvm.org's jammy packages for the host tools | the addresses in `ruffle-ps5-m1/build.sh` and `ruffle-ps5-title/build-radv-server.sh` |
| PS5_Vulkan, PS5_Mesa, PS5_PayloadSDK | github.com/mihawk-99 | each by commit in `build-radv-server.sh` (Mesa: `MESA_REV`; the other two from v15, on a fresh clone) |
| the ps5-payload-dev SDK | its releases: v0.42 under PS5_Vulkan's platform layer, v0.43 for milestone 1 | PS5_Vulkan's setup script; `ruffle-ps5-m1/build.sh --get-sdk` |
| wgpu v30.0.1, Ruffle be342ba, DirPlayer b9b9466 | their repositories | `build-title.sh`, `tools/fetch-ruffle.sh`, `tools/fetch-dirplayer.sh`; each one's patch is in `ruffle-ps5-title/tools/` |
| 478 crates | crates.io | `ruffle-ps5-title/Cargo.lock` (in the repository from 1.000.041) |
| BrowserPS5 RN, for web games (on the console, not at build time) | github.com/ramalhoboss/BrowserPS5 | installed separately |

Two things take hours or a working network to get back and are worth a copy outside the build
server: the static RADV archive (about 260 MB, built from the first three repositories) and the
crates (`ruffle-ps5-title/tools/pack-crates.sh`). `ruffle-ps5-title/tools/repo-audit.sh` lists
what else a server holds that this repository does not. What it found on the build server on
20 November 2026 (every version, commit and checksum of the toolchain) is in
`docs/toolchain-2026-11-20.md`.

`apply-update.sh` (beside this file) puts this tree's `ruffle-ps5-title/` into the folder a server
already builds from: it saves what it replaces, leaves `build/`, `target/`, `vendor/` and
`Cargo.lock` alone, and checks the result. The update zips are that script, the folder and a note.

## What a sandboxed PS5 title cannot do (and what this repository does instead)

Measured on hardware, firmware with the usual homebrew setup; details and the probe output are in the plan:

1. No raw `syscall` instructions — the console kills the process (0xa002030a). The SDK's `libc.a` has
   three members that use them; the title links without them and the shim supplies the calls.
2. `opendir` is refused; directories are read with `getdents` into a 64 KiB buffer (`getdirentries`
   with 16 KiB is EINVAL on a mounted title folder). `getcwd` jumps to address 0; `realpath` is EPERM.
3. Imports resolve only against the libraries a title loads; a weak import of something else is a
   silent NULL. The build refuses any.
4. `sceNetInit()` before the first socket.
5. `ioctl(FIONBIO)` and `fcntl(O_NONBLOCK)` are EACCES; non-blocking is `setsockopt(SOL_SOCKET, 0x1200)`
   (`SCE_NET_SO_NBIO`), which the shim does for std behind `--wrap=ioctl`. `kqueue` works.
6. The `dlopen` of the payload SDK cannot be used in a title (its loader makes raw syscalls), so the
   GPU driver is linked statically: RADV as `libvulkan_radeon.ps5.a`, built by PS5_Vulkan's Mesa fork,
   and linked the way its titles link it (`tools/radv-link.sh`).
7. Mesa's dispatch tables reference every Vulkan entry point weakly; lld exports the undefined ones as
   dynamic imports unless the title links with `--no-dynamic-linker`, and the converter refuses them.
8. RADV on the PS5 reports Vulkan conformance version 0.0.0.0 (no CTS release has passed yet); wgpu
   needs `ALLOW_UNDERLYING_NONCOMPLIANT_ADAPTER` to use it.

## Licence

GPL-3.0-or-later (see `LICENSE`). `ps5-rust-title/native-app/` is from Jelly5's toolkit (GPL-3.0,
BlackBearReloaded); the Vita ports' `ruffle_render_glow`, when it joins, is MIT OR Apache-2.0 (Ruffle LLC).
