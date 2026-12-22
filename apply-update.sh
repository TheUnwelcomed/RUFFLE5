#!/usr/bin/env bash
# apply-update.sh — put Ruffle5 1.000.042 (two DirPlayer fixes in its patch: a movie's own palette
# for its colours, and MP3 sounds that loop without a gap; with 1.000.041's build that names no
# build machine, 1.000.040's way out — Circle held closes the title without the system's error —
# and 1.000.039's web games, and everything before them: branch shockwave) into the
# ruffle-ps5-title folder you already build from. No root needed. It changes source files only:
# build/, target/, vendor/ and Cargo.lock are left where they are, so nothing already fetched or
# set up is lost. The files it replaces are saved first in a .tar.gz next to that folder (written
# without the owner's names). It works on a folder at 1.000.038 or later. In the repository this
# file is beside ruffle-ps5-title/, as in the update zips: a copy of the repository is an update
# package.
#
# DirPlayer's patch (tools/dirplayer-native.patch) changed in 1.000.042, so vendor/dirplayer is
# patched again (step 5 below, or the build) and DirPlayer compiles again: longer than a build of
# the title's crate alone (1.000.038's, which also compiled DirPlayer and Ruffle's changed crates,
# took 8 min 24 s). wgpu's and Ruffle's patches did not change.
#
# Only files that differ are written, and each gets the time of now (since 1.000.041). cargo decides
# what to compile again by comparing a source file's time with the time it last compiled, and
# until now the files kept the times they had in the package: a file made while the server's
# last build was already running was older than that build, and cargo would have taken the old
# program for current.
#
#   bash apply-update.sh                            find the folder (~/ruffle-ps5/ruffle-ps5-title, ...)
#   bash apply-update.sh ~/path/ruffle-ps5-title    or name it
#
# (R5_APPLY_NO_FETCH=1 skips the look at DirPlayer and Ruffle at the end: for trying this script
# on a copy, on a machine without the network.)
set -euo pipefail
PKG="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NEW="$PKG/ruffle-ps5-title"
die() { echo "error: $*" >&2; exit 1; }
# what is printed says ~ for the home folder: a terminal gets pasted on (1.000.041)
TILDE='~'; brief() { printf '%s' "${1/#"$HOME"/$TILDE}"; }
[[ -f "$NEW/build-title.sh" ]] || die "run this from the unzipped package (ruffle-ps5-title/ is not next to it)"

# --- 1. the folder you build in ---------------------------------------------------------------------
DEST="${1:-}"
if [[ -z "$DEST" ]]; then
    for c in ~/ruffle-ps5/ruffle-ps5-title ~/RUFFLE5/ruffle-ps5-title ~/ruffle-ps5-title; do
        [[ -f "$c/build-title.sh" ]] && { DEST="$c"; break; }
    done
fi
if [[ -z "$DEST" ]]; then
    found=$(find ~ -maxdepth 4 -type f -name build-title.sh -path '*ruffle-ps5-title/*' 2>/dev/null | grep -v "^$PKG/" || true)
    [[ $(printf '%s\n' "$found" | grep -c .) == 1 ]] && DEST="$(dirname "$found")"
    [[ -n "$DEST" ]] || die "could not tell which ruffle-ps5-title folder you build in; run: bash $0 <that folder>${found:+ (found: $(echo $found))}"
fi
DEST="$(cd "$DEST" && pwd)"
grep -q PS5_RUFFLE_TITLE_BUILD "$DEST/build-title.sh" 2>/dev/null || die "$DEST/build-title.sh is not the Ruffle5 build script"
[[ "$DEST" != "$NEW" ]] || die "that is the package's own copy; name the folder you build in"
echo "==> updating $(brief "$DEST")"
echo "   was: $(grep -m1 -o 'APP_VERSION: &str = "[^"]*"' "$DEST/src/lib.rs" 2>/dev/null | cut -d'"' -f2 || echo '?')," \
     "$(grep -m1 -o 'PS5_RUFFLE_TITLE_BUILD_V[0-9]*' "$DEST/build-title.sh")"

# build-title.sh finds these two beside the folder unless PS5_RUST_KIT / PS5_RUST_M1 say otherwise
# (the update does not change them)
for kit in "${PS5_RUST_KIT:-$DEST/../ps5-rust-title}/native-app/native_app_builder.cpp" \
           "${PS5_RUST_M1:-$DEST/../ruffle-ps5-m1}/shim/ps5_shim.c"; do
    [[ -f "$kit" ]] || echo "   note: $(brief "$kit") is not there — set PS5_RUST_KIT / PS5_RUST_M1 as you did for the last build"
done
command -v git >/dev/null || die "git is needed by the build (it fetches DirPlayer); it is not on PATH"
# 1.000.029 links the kit's resolver (native-app/stubs/evo_dns.c: getaddrinfo over sceNetResolver*)
DNS_C="${PS5_RUST_KIT:-$DEST/../ps5-rust-title}/native-app/stubs/evo_dns.c"
if [[ -f "$DNS_C" ]]; then
    grep -q 'sceNetResolverStartNtoa' "$DNS_C" && echo "   ✓ the kit's evo_dns.c asks the console's resolver (sceNetResolverStartNtoa)" \
        || die "$DNS_C is not the console-resolver version (no sceNetResolverStartNtoa): update ps5-rust-title from the repository"
fi

# A build of this folder that is still running (1.000.039's, say) would compile some files of one
# version and some of the other: nothing is changed under it.
running="$(cat "$DEST/build/.build-lock.pid" 2>/dev/null || true)"
if [[ -n "$running" ]] && kill -0 "$running" 2>/dev/null && ps -o args= -p "$running" 2>/dev/null | grep -q build-title; then
    pg="$(ps -o pgid= -p "$running" 2>/dev/null | tr -d ' ' || true)"
    die "a build of this folder is running (PID $running). Let it end first (~/ruffle5-status.sh shows where it is)${pg:+, or stop it: kill -- -$pg}; then run this again. Nothing was changed."
fi

# --- 2. save what gets replaced ---------------------------------------------------------------------
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="$(dirname "$DEST")/ruffle-ps5-title-before-1.000.042-$STAMP.tar.gz"
tar --owner=0 --group=0 --numeric-owner -C "$(dirname "$DEST")" -czf "$BACKUP" \
    --exclude="$(basename "$DEST")/build" --exclude="$(basename "$DEST")/target" \
    --exclude="$(basename "$DEST")/vendor" "$(basename "$DEST")"
echo "   saved the current sources: $(brief "$BACKUP")"

# --- 3. the new files -------------------------------------------------------------------------------
written=0; same=0
while IFS= read -r -d '' f; do
    rel="${f#"$NEW"/}"
    if [[ -f "$DEST/$rel" ]] && cmp -s "$f" "$DEST/$rel"; then same=$((same + 1)); continue; fi
    mkdir -p "$(dirname "$DEST/$rel")"
    cp -p "$f" "$DEST/$rel" || die "could not write $(brief "$DEST/$rel"); your old sources are in $(brief "$BACKUP")"
    touch "$DEST/$rel"          # the time of now: see the top of this file
    written=$((written + 1))
done < <(find "$NEW" -type f -print0)
echo "   $written file(s) written, $same already the same (left as they are, times too)"
chmod +x "$DEST"/*.sh "$DEST"/tools/*.sh 2>/dev/null || true
# a file of an older package that 1.000.042 does not have is not removed: nothing was taken out

# --- 4. check -----------------------------------------------------------------------------------------
fail=0
check() { if grep -q -- "$2" "$DEST/$1"; then echo "   ✓ $1: $3"; else echo "   ✗ $1: $3 missing"; fail=1; fi; }
check src/lib.rs 'APP_VERSION: &str = "1.000.042"' "Ruffle5 1.000.042"
check tools/dirplayer-native.patch 'pub fn get_frame_palette_where(' "DirPlayer patch: score palette entries that change nothing are skipped (ScummVM's rule)"
check tools/dirplayer-native.patch 'pub fn default_cast_palette(' "DirPlayer patch: the movie's own default palette (South Park Ask Chef's blue kitchen)"
check tools/dirplayer-native.patch 'default_palette_member = if member <= 0' "DirPlayer patch: the default palette read from the movie's config"
check tools/dirplayer-native.patch 'pub const MP3_DECODER_DELAY: usize = 1057;' "DirPlayer patch: an MP3 member's decoder warm-up skipped (no gap in a loop)"
check tools/dirplayer-native.patch 'decode_mp3_cached(mp3, sound_member.info.sample_count)' "DirPlayer patch: an MP3 member cut to its own sample count"
check tools/ruffle5-status.sh 'R5_STATUS_RAW' "status script: says ~ for the home folder"
check build-title.sh 'PS5_RUFFLE_TITLE_BUILD_V12' "build script V12 (this machine's folder paths taken out of what is shipped)"
check build-title.sh 'scrub_paths "$BUILD/llvm-pie.elf"' "build: the linked title gone over before it is converted and signed"
check build-title.sh 'scrub_paths "$WEB_ELF"' "build: the web helper gone over"
check build-title.sh 'scrub_paths --check "$BUILD/eboot.elf"' "build: the converter's output looked at once more"
check build-title.sh 'zip -qrX' "build: the zip without the owner's ids"
check tools/scrub-paths.py 'PS5_RUFFLE_SCRUB_V1' "tools/scrub-paths.py (same-length overwrite; the library-name table left alone)"
check tools/repo-audit.py 'PS5_RUFFLE_AUDIT_V1' "tools/repo-audit.py (what this server holds that the repository does not; it only looks)"
check tools/repo-audit.sh 'repo-audit.py' "tools/repo-audit.sh (starts it at the lowest priority)"
check tools/pack-crates.sh 'tar --owner=0 --group=0 --numeric-owner' "tools/pack-crates.sh: the crates' archive without the owner's names"
check tools/webkit-recon.sh "A='<account>'" "tools/webkit-recon.sh: its file names neither the host nor the account"
check README.md '## What is shipped names no build machine (1.000.041)' "README: what is shipped names no build machine"
check shell/main.c 'PS5_RUFFLE_SHELL_V9' "shell V9: the way out of the title"
check shell/main.c 'int ps5_exit_to_home(void)' "shell: the system is asked to end the title (sceSystemServiceLoadExec \"exit\")"
check shell/main.c '__attribute__((weak)) int sceSystemServiceLoadExec' "shell: that call is optional at link time (an SDK without it still links)"
check src/lib.rs 'fn leave(why: &str)' "lib.rs: leave(): asks, then waits to be ended from outside"
check src/lib.rs 'leave("Circle held");' "lib.rs: Circle held leaves that way"
check src/lib.rs 'leave("a web game goes to the web engine");' "lib.rs: the hand-off to the web engine leaves that way"
check src/host.rs 'pub extern "C" fn ps5_exit_to_home' "host.rs: the stand-in for the tests"
check tools/pack-crates.sh 'ruffle5-crates.tar.part' "tools/pack-crates.sh (the crates from cargo's cache, to send)"
check src/web.rs 'PS5_RUFFLE_WEB_V1' "web games: links, the request, the helper sent to the payload loader (src/web.rs)"
check src/web.rs 'pub fn hand_off' "web games: the hand-off, answered by the helper before Ruffle5 closes"
check src/web.rs 'pub fn recover' "web games: a hand-off that never finished is put right at the next start"
check src/web.rs '/data/homebrew/PPSA99620/web/r5web.elf' "web games: the helper looked for in the title's folder"
check src/lib.rs 'mod web;' "lib.rs: the web module"
check src/lib.rs 'web::hand_off(&web_console' "lib.rs: a web game chosen is handed over, and Ruffle5 closes"
check src/lib.rs 'fn web_connect' "lib.rs: the console's socket for the helper (sceNetInit first)"
check src/lib.rs 'web::seed_links' "lib.rs: Crayon Arcade and the test game written into games/ once"
check net/src/http.rs 'pub fn tcp_connect' "net/: the console's TCP connect, for the title"
check src/menu.rs 'PS5_RUFFLE_MENU_V6' "menu V6: web games listed (a .url file), the Web category"
check src/menu.rs 'fn web_game' "menu: a link file read into a game"
check src/menu.rs 'Category::Web => g.kind == Kind::Web' "menu: the Web category on R2"
check src/menu.rs '"WEB GAME"' "menu: WEB GAME on the stage"
check web/r5web.c 'PS5_RUFFLE_WEB_HELPER_V1' "the web helper (web/r5web.c): to the web engine and back"
check web/r5web.c 'static int engine_restore' "the web helper: the engine's settings put back from restore.txt"
check web/r5web.c 'sceSystemServiceLaunchApp' "the web helper: titles asked of the system"
check web/r5web_test.c 'test_there_and_back' "the web helper's PC test (web/r5web_test.c)"
check build-title.sh 'V11 (1.000.039): the web helper' "build script: the web helper built first, shipped in web/ (V11)"
check build-title.sh 'cp "$WEB_ELF" "$APPDIR/web/r5web.elf"' "build: web/r5web.elf beside the eboot"
check tools/webkit-recon.sh 'webkit-recon' "tools/webkit-recon.sh (what the server has for building an engine: looks only)"
check tools/ruffle5-status.sh 'sce_sys/ and web/' "status script: names web/ among what to copy"
check README.md '## Web games (1.000.039)' "README: Web games"
check src/hwserver.rs 'pub fn answer' "the stand-in level server (src/hwserver.rs: Happy Wheels' User Submitted Levels)"
check src/lib.rs 'mod hwserver;' "lib.rs: the hwserver module"
check src/navigator.rs 'fn stand_in_answer' "navigator: a missing db/*.php answered by the level server"
check Cargo.toml 'encoding_rs = { version = "0.8.35", optional = true }' "Cargo.toml: encoding_rs for the navigator's answers"
check src/dirflash.rs 'struct MemberLog' "Flash members: what they trace is logged"
check tools/dirplayer-native.patch 'fn parse_hke_text(data:' "DirPlayer patch: a text .hke read (3D Golf's ball)"
check tools/dirplayer-native.patch 'v3_scale(rb.linear_velocity, rb.mass)' "DirPlayer patch: linearMomentum is mass x velocity"
check tools/dirplayer-native.patch 'state.collision_list_cache.clear();' "DirPlayer patch: a step reports its own contacts only"
check tools/dirplayer-native.patch 'pub mesh_name: Symbol,' "DirPlayer patch: a held resting contact reported each step"
check tools/dirplayer-native.patch 'let reach = state.tolerance + 0.25 \* eff_radius;' "DirPlayer patch: the held surface must be under the body (the cup)"
check tools/dirplayer-native.patch "(',', 43)," "DirPlayer patch: keyPressed of the punctuation keys (3D Blast Billiards)"
check tools/dirplayer-native.patch 'if !used.contains(name) { continue; }' "DirPlayer patch: particle resources drawn through their models"
check tools/dirplayer-native.patch 'pub fn add_done_task' "DirPlayer patch: a movie's own address is a done stream (The Jetsons' loader)"
check tools/ruffle-dirplayer.patch 'AS3::split("+").AS3::join(" ")' "Ruffle patch: every + in URLVariables is a space (Happy Wheels' level names)"
check tools/ruffle-dirplayer.patch 'tracker.set(None, context);' "Ruffle patch: the focus of a removed object's child is dropped (Happy Wheels' keys)"
check tools/ruffle-dirplayer.patch 'Some(Value::Number(n)) => LingoValue::Number(n),' "Ruffle patch: getVariable typed for returnAsString FALSE"
check src/dirinfo.rs 'PS5_RUFFLE_PROJECTOR_V1' "a Windows projector's movie found in the .exe (src/dirinfo.rs)"
check src/dirinfo.rs 'pub fn projector_movie' "the projector's movie read out of it"
check src/dirinfo.rs 'if let Some(exe) = with("exe")' "a folder with a projector is started by its movie"
check src/shockwave.rs 'player.load_bytes(movie, &path).await' "Shockwave games: the projector's movie handed to DirPlayer"
check src/shockwave.rs '&& projector.is_none()' "Shockwave games: no site pretended for a projector"
check src/dir3d.rs 'a projector, mallcop.exe, is not read' "3D scan: the projector's .exe not read"
check tools/dirplayer-native.patch 'pub async fn load_bytes' "DirPlayer patch: a movie loaded from bytes (NativePlayer::load_bytes)"
check tools/dirplayer-native.patch "Sound channel property (\`the volume of sound 1\`)" "DirPlayer patch: the volume of sound N read (3D Pool)"
check tools/dirplayer-native.patch "Lingo's sqrt does not raise a script error" "DirPlayer patch: sqrt of a negative number is NaN (DQ Minigolf)"
check src/dirflash.rs 'PS5_RUFFLE_DIRFLASH_V1' "Flash inside Shockwave: a Ruffle player per Flash sprite (src/dirflash.rs)"
check src/lib.rs 'mod dirflash;' "lib.rs: the dirflash module"
check src/shockwave.rs 'flash_host::set_host(Some(Box::new(crate::dirflash::MemberHost' "Shockwave games: DirPlayer's Flash host installed"
check src/shockwave.rs 'flash.mix_into(&mut mix, &mut scratch)' "Shockwave games: the Flash members' sound mixed in"
check src/shockwave.rs 'Shockwave Flash members: {n} playing' "Shockwave games: the Flash members' line in ruffle.log"
check tools/ruffle-dirplayer.patch 'PS5_RUFFLE_DIRPLAYER_FLASH_V1' "Ruffle patch: what Lingo asks of a Flash member (core/src/dirplayer.rs)"
check tools/ruffle-dirplayer.patch 'pub fn dirplayer_hit_classify' "Ruffle patch: hitTest / mouseOverButton"
check tools/fetch-ruffle.sh 'REV=be342ba07b48f3045a16659bdda5bd654ba064fe' "tools/fetch-ruffle.sh: Ruffle at the pinned revision into vendor/ruffle"
check Cargo.toml 'ruffle_core = { path = "vendor/ruffle/core" }' "Cargo.toml: Ruffle built from vendor/ruffle"
check build-title.sh 'fetch-ruffle.sh' "build runs tools/fetch-ruffle.sh"
check tools/dirplayer-native.patch 'pub trait FlashHost' "DirPlayer patch: the Flash host (player/flash_host.rs)"
check tools/dirplayer-native.patch 'pub async fn run_flash_calls' "DirPlayer patch: the Flash members' calls to Lingo run each frame"
check tools/dirplayer-native.patch 'pub fn flash_mouse_move' "DirPlayer patch: the mouse over a Flash sprite reaches its movie"
check tools/dirplayer-native.patch 'fn link_flash_members' "DirPlayer patch: a Flash member's fileName address fetched and linked"
check tools/dirplayer-native.patch '    result: FlashValue,' "DirPlayer patch: a Flash function's answer as a Lingo value, natively"
check src/pretend.rs 'PS5_RUFFLE_PRETEND_V1' "Pretend to be on: Automatic reads the movie for the site it names (src/pretend.rs)"
check src/lib.rs 'mod pretend;' "lib.rs: the pretend module"
check src/settings.rs '("Automatic", "")' "Settings: Pretend to be on > Automatic"
check src/settings.rs '("Shockwave.com", "http://www.shockwave.com/content/")' "Settings: Pretend to be on > Shockwave.com"
check src/shockwave.rs 'crate::pretend::address(&app.settings, &path, true)' "Shockwave games: Pretend to be on"
check src/game.rs 'crate::pretend::address(&s, &path, false)' "Flash games: Pretend to be on, Automatic too"
check src/dir3d.rs 'pub(crate) fn resources(' "Director movies: each resource read (3D check, Automatic)"
check src/online.rs 'pub fn fetched_in_this_run' "Keep online games Off: only games fetched in this run"
check src/lib.rs 'fetched_in_this_run(&g.path)' "Keep online games Off: the check where a game is left"
check tools/dirplayer-native.patch 'fn strip_override_base' "DirPlayer patch: getStreamStatus / netDone by address under a movie address"
check tools/dirplayer-native.patch 'let later_movie =' "DirPlayer patch: a movie the first one goes to keeps its own name (Battle Blitz with an address)"
check src/fsutil.rs 'fn kind_of(p: &Path) -> Kind' "deleting: what is there asked with stat, not lstat (refused on the console)"
check src/fsutil.rs 'fn is_there(p: &Path) -> bool' "deleting: gone only when stat no longer finds it"
check src/fsutil.rs 'Ok(t) => t.is_dir(),' "deleting: a folder's entries told apart by what listing it gives"
check src/fsutil.rs 'a folder with files: removed' "deleting: the start-up check removes a folder of files the same way"
check src/fpfetch.rs 'PS5_RUFFLE_FPFETCH_V1' "Flashpoint: files not on the console from its server (src/fpfetch.rs)"
check src/fpfetch.rs 'client.io_timeout = std::time::Duration::from_secs(10)' "Flashpoint: a server that does not answer is given up after 5 s / 10 s"
check src/lib.rs 'mod fpfetch;' "lib.rs: the fpfetch module"
check src/online.rs 'pub fn web_root_or_made' "Flashpoint: a content folder for what is fetched while a game without game data plays"
check src/shockwave.rs 'player.set_fetcher(Some(Box::new' "Shockwave: DirPlayer asks Flashpoint's server for what is not on the console"
check src/game.rs 'navigator.set_fetch(crate::fpfetch::FpFetch::new' "Flash: the navigator asks Flashpoint's server for what is not on the console"
check src/navigator.rs 'fn fetched(&self, url: &Url) -> bool' "Flash: the navigator's fetch from Flashpoint's server"
check tools/dirplayer-native.patch 'pub type Fetcher = Box<dyn Fn(&Url, Option<&std::path::Path>)' "DirPlayer patch: the host's fetcher for requests not on disk"
check tools/dirplayer-native.patch 'net: {url}: not found' "DirPlayer patch: a request that fails is named in the log"
check tools/dirplayer-native.patch 'get_sprite_at(player, x, y, true)' "DirPlayer patch: mouseEnter/Leave to the front-most sprite with a script (Battle Blitz)"
check tools/dirplayer-native.patch '"idleHandlerPeriod" => IdleHandlerPeriod' "DirPlayer patch: the idle* movie properties (Virus Raider)"
check net/src/source.rs 'Source::InternetArchive, Source::FlashpointFlash, Source::Flashpoint\]' "Flash Browser: Internet Archive, Flashpoint Flash, Flashpoint Shockwave"
check net/src/fp.rs 'pub const FLASH: &str = "Flash"' "Flashpoint: its Flash games (platform:Flash)"
check net/src/fp.rs 'ruffleSupport' "Flashpoint: its Ruffle mark (ruffleSupport)"
check src/navigator.rs 'PS5_RUFFLE_NAVIGATOR_V1' "Flash games: files by web address from the game data (src/navigator.rs)"
check src/game.rs 'crate::navigator::Ps5Navigator::new' "Flash games: the new navigator in use"
check src/lib.rs 'mod navigator;' "lib.rs: the navigator module"
check Cargo.toml 'dep:async-channel' "Cargo.toml: async-channel for the navigator's trait"
check net/src/fp.rs 'pub fn any_platform_url' "Flashpoint: a search that finds nothing is asked again without the platform"
check src/online.rs 'fn nothing_found' "Flash Browser: what Flashpoint has elsewhere, and Cross to that list"
check src/online.rs 'kind = {}' "online.txt: the source's kind (Game / Animation)"
check src/dir3d.rs 'PS5_RUFFLE_DIR3D_V1' "menu: which Director games have Shockwave 3D (src/dir3d.rs)"
check src/lib.rs 'mod dir3d;' "lib.rs: the dir3d module"
check src/menu.rs 'Category::Animations' "menu: categories on R2 (All, Flash, Shockwave, Shockwave 3D, Animations)"
check src/keyboard.rs 'pub fn draw_typed' "search keyboard: shows what is typed"
check src/controls.rs 'SEARCH_KEYBOARD_FILE' "search keyboard: settings of its own (_Menu Search.keyboard.txt)"
check src/editor.rs 'Target::Search' "Settings: the search keyboard's page"
check src/settings.rs 'Row::SearchKeyboard' "Settings: Controls & Sound > Search keyboard"
check tools/dirplayer-native.patch 'FILMLOOP_OLD_RECT' "DirPlayer patch: film loops at their own size (Trick or Treat Beat's powers)"
check tools/dirplayer-native.patch 'default_sprite_colours' "DirPlayer patch: default-coloured 32-bit sprites take the fast path (Supersonic RC)"
check src/fsutil.rs 'pub fn remove_or_trash' "files: what cannot be removed goes to games/.ruffle5-trash"
check src/fsutil.rs 'pub fn empty_trash' "files: each start tries to empty the trash folder"
check src/fsutil.rs 'pub fn check_removal' "files: what removing answers, call by call, in ruffle.log"
check src/lib.rs 'fsutil::check_removal(&paths.data)' "files: the check in /data/ruffle5 too"
check src/menu.rs 'remove_or_trash(folder, &root)' "menu: Delete and Keep online games Off use the trash fallback"
check src/online.rs 'remove_or_trash(&folder, games_dir)' "Online: a failed fetch's folder uses the trash fallback"
check src/watchdog.rs 'PS5_RUFFLE_WATCHDOG_V1' "watchdog: a step of a game's loop that takes 5 s or more is named"
check src/game.rs 'Watchdog::start' "Flash games: the watchdog"
check src/shockwave.rs 'Watchdog::start' "Shockwave games: the watchdog"
check src/shockwave.rs 'if !first_drawn' "Shockwave: first stage drawn logged once"
check src/menu.rs 'chosen over' "menu: a folder with a Director movie and a .swf plays the movie (Paul Blart)"
check shell/main.c 'V8 (1.000.032): ruffle.log keeps the runs before' "shell V8: ruffle.log keeps the runs before"
check shell/main.c 'static long trim_log' "shell V8: the log cut to its last 512 KB past 1 MB"
check net/src/source.rs 'Flash Museum is no longer one of them' "Flash Browser: Flash Museum taken out"
check src/controls.rs 'PS5_RUFFLE_CONTROLS_V4' "controls V4: keyboard_size / _position / _game / _opacity in the mapping files"
check src/keyboard.rs 'PS5_RUFFLE_KEYBOARD_V2' "keyboard V2: four sizes, eight places, the game beside it"
check src/keyboard.rs 'pub const PRESETS' "keyboard: ready-made settings for kinds of game"
check src/editor.rs 'PS5_RUFFLE_EDITOR_V2' "editor V2: the keyboard page, its map and full-size preview"
check src/editor.rs 'pub fn open_keyboard' "editor: opens on the keyboard page (Settings, quick menu)"
check src/settings.rs 'Row::KeyboardLayout => "On-screen keyboard"' "Settings: Controls & Sound > On-screen keyboard"
check src/quickmenu.rs '"Keyboard for this game"' "quick menu: Keyboard for this game"
check src/shell.rs 'pub fn set_game_area' "shell V4: the game drawn in part of the screen"
check src/shell.rs 'var<uniform> crop: vec4<f32>' "shell V4: the blit's crop"
check src/game.rs 'fn stage_crop' "Flash: the stage without its letterbox beside the keyboard"
check src/shockwave.rs 'stage_rect(stage_w, stage_h, dw, dh, fit, area)' "Shockwave: the stage fitted beside the keyboard"
check tools/dirplayer-native.patch '_mm_unpacklo_epi8' "DirPlayer patch: Shockwave 3D texture blend in SSE2"
check tools/dirplayer-native.patch 'struct Vals' "DirPlayer patch: one lookup per uniform"
check tools/fetch-dirplayer.sh 'DP_REV=b9b9466628721d810a0bd5fde8e3228ab04b73ed' "DirPlayer pinned to cham/w3d-fullscreen b9b9466"
check tools/dirplayer-native.patch 'rendering_gpu/softgl/gl.rs' "DirPlayer patch: the software WebGL2 (softgl)"
check tools/dirplayer-native.patch 'pub fn execute(cmds: &\[DrawCmd\]' "DirPlayer patch: 3D pixels written by threads (row bands)"
check tools/dirplayer-native.patch 'fn draw_w3d_sprite' "DirPlayer patch: 3D sprites on the CPU stage"
check tools/dirplayer-native.patch 'fn is_lightmap_name' "DirPlayer patch: LightingMap lightmaps (Supersonic RC's black slabs)"
check src/cpu.rs 'pub fn work_cpus' "CPU layout: the work CPUs counted"
check src/shockwave.rs 'softgl::set_threads' "Shockwave 3D: threads for the 3D pixels"
check src/shockwave.rs 'Shockwave 3D: {f3} sprite frames' "Shockwave 3D: per-frame times in ruffle.log"
check build-title.sh 'the console.s resolver' "build script: the console's resolver (V10); --bg, reads ~/.ruffle-radv-env"
check build-title.sh '--defsym=getaddrinfo=\*' "build: the recipe's getaddrinfo binding taken out"
check build-title.sh 'is the console resolver' "build: the image is checked for the console resolver"
check shell/main.c 'void evo_boot_log' "shell: the resolver's dns: lines in ruffle.log (V7)"
check src/menu.rs '"Flash Browser"' "menu: the Online tab is Flash Browser"
check src/menu.rs 't.push(Tab::Online);' "menu: Flash Browser last before Settings"
check build-title.sh 'fetch-dirplayer.sh' "build runs tools/fetch-dirplayer.sh"
check Cargo.toml 'vendor/dirplayer/vm-rust' "DirPlayer (vm-rust) in the ruffle feature"
check src/shockwave.rs 'PS5_RUFFLE_SHOCKWAVE_V1' "Shockwave player (src/shockwave.rs)"
check tools/dirplayer-native.patch 'native_rt' "DirPlayer patch: native executor (no async-io)"
check tools/dirplayer-native.patch 'r1.intersect(r2) is the overlap' "DirPlayer patch: rect.intersect fix"
check shell/libc_fixes.c 'PS5_RUFFLE_LIBCFIX_V2' "link fix (dup3, procctl, dx_host_call)"
check shell/hid.c 'PS5_RUFFLE_HID_V4' "keyboard/mouse loader V4 (direct imports, read state, close)"
check src/hid.rs 'PS5_RUFFLE_HID_V4' "keyboard/mouse V4 (answers in the log, read state, re-open)"
check shell/main.c 'ps5_hid_preload' "keyboard/mouse modules load first"
check shell/main.c 'ps5_net_init' "shell V6: sceNetInit before the first socket"
check src/menu.rs 'V5 (1.000.027): the Online tab' "menu V5: the Online tab, online.txt games"
check src/shockwave.rs 'pub fn bench' "Shockwave benchmark + draw costs in the log"
check tools/dirplayer-native.patch 'draw_stats' "DirPlayer patch: draw counters"
check src/shockwave.rs 'next_frame_at' "one score frame per picture (Director's model)"
check tools/dirplayer-native.patch 'run_native_frame' "DirPlayer patch: per-frame steps (sound channels, idle, cue points)"
check tools/dirplayer-native.patch 'fn upright_rows' "DirPlayer patch: upright blit fast path"
check src/hid.rs 'first key down' "USB: first key and mouse movement in the log"
check tools/dirplayer-native.patch 'a film loop.s natural size is its rect' "DirPlayer patch: a film loop swapped onto a sprite gets its own size"
check tools/dirplayer-native.patch 'fn layer_over' "DirPlayer patch: blended layers inside a film loop stay see-through"
check src/online.rs 'PS5_RUFFLE_ONLINE_V1' "the Online tab (src/online.rs)"
check net/src/lib.rs 'R5NET_V1' "net/: HTTPS (rustls + RustCrypto) and the online sources"
check Cargo.toml 'r5net = { path = "net"' "r5net in the ruffle feature"
check tools/online-check.sh 'flashpointarchive.org' "tools/online-check.sh (three sources)"
check tools/dirplayer-native.patch 'native_text' "DirPlayer patch: text without a browser (Liberation fonts)"
check tools/dirplayer-native.patch 'fn go_tell_film_loop' "DirPlayer patch: a film loop's own go (Battle Blitz START)"
check tools/dirplayer-native.patch 'yield_now().await' "DirPlayer patch: the event loop after each frame (mouseEnter/Leave)"
check tools/dirplayer-native.patch 'pub fn parse_launch_command' "DirPlayer patch: launch commands (Flashpoint)"
check tools/dirplayer-native.patch 'pub fn native_read' "DirPlayer patch: files by web address, any case"
check tools/dirplayer-native.patch 'pub fn read_cast_list_bytes' "DirPlayer patch: a movie's cast list without a player"
check src/shockwave.rs 'fn give_fonts' "Shockwave: the Liberation fonts for text"
check src/shockwave.rs 'launch_for' "Shockwave: a fetched game starts as its source starts it"
check src/online.rs 'fn fetch_archive' "Online: game data zips (SHA-256, unpacked)"
check net/src/fp.rs 'flashpointarchive.org/api/search' "net/: Flashpoint Archive"
check net/src/zip.rs 'pub struct Zip' "net/: zip reader"
check net/Cargo.toml 'sha2' "net/: SHA-256"
check src/menu.rs 'Action::Delete' "menu: OPTIONS deletes a game"
check src/settings.rs 'keep_online' "Settings: Keep online games"
for f in dadnme ttbattleblitz; do
    [[ -f "$DEST/Custom Mappings/$f.controls.txt" ]] && echo "   ✓ Custom Mappings/$f.controls.txt" || { echo "   ✗ Custom Mappings/$f.controls.txt missing"; fail=1; }
done
n=$(ls "$DEST"/fonts/liberation/Liberation*.ttf 2>/dev/null | wc -l)
[[ $n == 12 ]] && echo "   ✓ fonts/liberation: 12 Liberation fonts" || { echo "   ✗ fonts/liberation: $n of 12 fonts"; fail=1; }
[[ -d "$DEST/vendor/wgpu" ]] && echo "   ✓ vendor/wgpu kept (the patched wgpu is reused)" || echo "   - no vendor/wgpu: build-title.sh fetches it again"
[[ $fail == 0 ]] || die "the update is incomplete (above); your old sources are in $(brief "$BACKUP")"

# --- 4b. the status script (says which build a log is from) ------------------------------------------
if [[ -f "$DEST/tools/ruffle5-status.sh" ]]; then
    [[ -f ~/ruffle5-status.sh ]] && cp -p ~/ruffle5-status.sh ~/ruffle5-status.sh.before-1.000.041
    cp "$DEST/tools/ruffle5-status.sh" ~/ruffle5-status.sh && chmod +x ~/ruffle5-status.sh
    echo "   ✓ ~/ruffle5-status.sh updated"
fi

# --- 5. DirPlayer and Ruffle: a look, so a network or patch problem shows before the build -----------
# 1.000.042: DirPlayer's patch changed, so its line below patches vendor/dirplayer again (a few
# seconds; DirPlayer then compiles again in the build). Ruffle's is the one of 1.000.038: its line
# comes at once and nothing is touched. On an older folder they are fetched or re-patched here,
# as the build would.
if [[ "${R5_APPLY_NO_FETCH:-0}" == 1 ]]; then
    echo "==> R5_APPLY_NO_FETCH=1: DirPlayer and Ruffle not looked at"
else
    echo "==> DirPlayer (vendor/dirplayer)"
    bash "$DEST/tools/fetch-dirplayer.sh" "$DEST/vendor/dirplayer" || die "DirPlayer could not be fetched or patched (above); nothing was built"
    echo "==> Ruffle (vendor/ruffle)"
    bash "$DEST/tools/fetch-ruffle.sh" "$DEST/vendor/ruffle" || die "Ruffle could not be put in vendor/ruffle or patched (above); nothing was built"
fi

cat <<EOF

==> done. Build it (rootless, as before):

  cd $(brief "$DEST")
  ./build-title.sh --ruffle --bg       # runs in the background, reads ~/.ruffle-radv-env itself
  ~/ruffle5-status.sh                  # where it is (until it says "built: 1.000.042")

Nothing is built until you run that. New in the build log, within its first seconds:
   ==> the web helper (web/r5web.c: the hand-off to the web engine and back)
   ✓ <size> bytes r5web.elf (imports: ...)
If that step stops the build, send me build/r5web-build.log; R5WEB_SKIP=1 ./build-title.sh --ruffle --bg
builds Ruffle5 without the helper meanwhile. Then DirPlayer (its patch changed in 1.000.042) and
this crate compile, not the whole tree. Near the end of the log (since 1.000.041):
   ==> this machine's folder paths out of the linked title (tools/scrub-paths.py; ...)
   ✓ llvm-pie.elf: N place(s) that named this machine's folders now read /builder____ ...
   ✓ eboot.elf: this machine's folder paths are not in it
Send me those lines as they come (a "!" line there is something I need to see).
The output is $(brief "$DEST")/build/app/PPSA99620/ : copy eboot.bin, sce_sys/ AND web/ to the console.

What this server holds that the repository does not (it only looks; a few minutes):
  bash $(brief "$DEST")/tools/repo-audit.sh     # then send ~/ruffle5-audit.zip
To undo: tar -C $(brief "$(dirname "$DEST")") -xzf $(brief "$BACKUP")
EOF
