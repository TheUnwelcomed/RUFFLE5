#!/usr/bin/env bash
# PS5_RUFFLE_TITLE_BUILD_V12 — build the Ruffle PS5 title: a PPSA folder for /data/homebrew, a tile
# under Games. Phase 3a by default (wgpu on the static RADV clears the display); 3b with --ruffle.
# V8 (1.000.025): the first line of the log names the version and when the build started, so
# tools/ruffle5-status.sh can tell a log of this build from the last one's.
# V9 (1.000.028): --bg starts the build in the background itself (log in ~/ruffle5-build.log);
# one build per folder at a time (a second one is refused before it touches anything — two at once
# overwrote each other's objects and log, 2026-10-24); ~/.ruffle-radv-env is read when it was not
# sourced.
# V10 (1.000.029): name lookups are the console's own resolver. PS5_Vulkan's link recipe binds
# getaddrinfo / freeaddrinfo to the platform layer's ps5_getaddrinfo, which answers every lookup
# EAI_FAIL ("Non-recoverable failure in name resolution": every Online source on the console,
# 2026-10-25); those two bindings are taken out, so the kit's evo_dns.c (sceNetResolver*) answers,
# and the link is checked for it. Its log lines go to ruffle.log (shell/main.c V7).
# V11 (1.000.039): the web helper. web/r5web.c is built first (a payload of its own, not part of the
# eboot: the SDK's ordinary payload link) and shipped as web/r5web.elf in the title's folder, where
# src/web.rs finds it. R5WEB_SKIP=1 builds without it (web games then say the helper is missing).
# V12 (1.000.041): nothing of the machine that builds in what is shipped. Compilers write each source
# file's path into the program (Rust for the place a panic names, C for __FILE__), and on a build
# server those paths start with the builder's home folder, which holds the account's name.
# tools/scrub-paths.py overwrites them in the linked title and in the web helper with a neutral
# text of the same length before they are converted and signed, and the converter's output is
# looked at once more; the zip is written without the owner's ids (zip -X). R5_KEEP_PATHS=1 leaves
# the paths in.
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Three proven pieces, joined:
#   * ruffle-ps5-m1 (milestone 1): the Rust-for-PS5 target and the C shim (title mode) that put
#     Rust's std on the console as a Games-row title.
#   * ps5-rust-title: the title tail that ran it — converter + signer, PRX stubs, libc.prx, the
#     link line, the import / raw-syscall / TLS gates.
#   * PS5_Vulkan's tools/radv-link.sh: how a title links the RADV archive (whole), libc++/libunwind
#     for ACO, Clang's builtins, and the SDK fork's platform layer (the heap in direct memory via
#     --wrap=malloc & co, the pthread/memstream wraps, the ps5_* libc stand-ins via --defsym).
#     Where the platform layer and the m1 shim both give a function a body (opendir, openat,
#     clock_nanosleep, ...), the --defsym binding wins at link time: RADV's own functions, used by
#     Mihawk's titles and PS5_RetroArch, serve Rust too.
#
# Needs (all made by build-radv-server.sh, which wrote ~/.ruffle-radv-env — source it first):
#   PS5_VULKAN_DIR   a PS5_Vulkan checkout with .deps/native/radv-release/lib/libvulkan_radeon.ps5.a
#   PS5_PAYLOAD_SDK  its SDK (.deps/native/ps5-payload-sdk: upstream v0.42 + the platform layer)
#   LLVM_CONFIG      the LLVM 18 tarball (~/llvm18); rustup nightly + rust-src (milestone 1)
#
#   source ~/.ruffle-radv-env && ./build-title.sh           → build/app/PPSA99620/{eboot.bin,...}
#   ./build-title.sh --ruffle     3b: Ruffle compiled in (--features ruffle): the Ruffle5 menu and player
#   ./build-title.sh --ruffle --bg   the same in the background, its log in ~/ruffle5-build.log
#                                    (~/ruffle5-status.sh shows where it is)
#   ./build-title.sh --clean      remove build/ and target/ first
#   JOBS=n                        parallel compile jobs (default 4: the build box is shared)
#   R5WEB_SKIP=1                  leave the web helper out (if web/r5web.c does not build with your SDK)
#   R5_KEEP_PATHS=1               leave this machine's folder paths in the programs (V12 takes them out)
#   PS5_RUST_KIT=<path>           ps5-rust-title (default ../ps5-rust-title)
#   PS5_RUST_M1=<path>            ruffle-ps5-m1 (default ../ruffle-ps5-m1)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${HERE}"
log() { echo "==> $*"; }
ok()  { echo "   ✓ $*"; }
die() { echo "error: $*" >&2; exit 1; }
need() { [[ -e "$1" ]] || die "$2"; }

RUFFLE=0; CLEAN=0; BG=0; ARGS=()
for a in "$@"; do case "$a" in --ruffle) RUFFLE=1; ARGS+=("$a") ;; --clean) CLEAN=1; ARGS+=("$a") ;; --bg) BG=1 ;; -h|--help) sed -n '2,53p' "$0"; exit 0 ;; *) die "unknown option $a" ;; esac; done
JOBS="${JOBS:-4}"

# One build of this folder at a time: a second one is refused before it changes anything.
mkdir -p "$HERE/build"
LOCK="$HERE/build/.build-lock"
if command -v flock >/dev/null 2>&1; then
    exec 9>"$LOCK"
    if ! flock -n 9; then
        pid="$(cat "$LOCK.pid" 2>/dev/null || true)"
        pg="$( [[ -n "$pid" ]] && ps -o pgid= "$pid" 2>/dev/null | tr -d ' ' || true)"
        die "a build of this folder is already running${pid:+ (PID $pid)}: wait for it (~/ruffle5-status.sh shows where it is)${pg:+, or stop it first with: kill -- -$pg}"
    fi
fi
if [[ $BG == 1 ]]; then
    # the background build takes the lock over: this one lets go of it first
    exec 9>&-
    nohup "$HERE/$(basename "$0")" "${ARGS[@]}" > "$HOME/ruffle5-build.log" 2>&1 &
    echo "build started in the background (PID $!); its log: ~/ruffle5-build.log; where it is: ~/ruffle5-status.sh"
    exit 0
fi
echo $$ > "$LOCK.pid"
# The environment build-radv-server.sh wrote, when it was not sourced (its defaults are these too).
if [[ -z "${PS5_VULKAN_DIR:-}" && -f "$HOME/.ruffle-radv-env" ]]; then
    # shellcheck source=/dev/null
    source "$HOME/.ruffle-radv-env"
    echo "   (read ~/.ruffle-radv-env)"
fi
log "Ruffle5 $(sed -n 's/^pub const APP_VERSION: &str = "\(.*\)";/\1/p' src/lib.rs) — build started $(date '+%Y-%m-%d %H:%M')"
NICE=(nice -n 19); command -v ionice >/dev/null 2>&1 && NICE+=(ionice -c 2 -n 7)

# --- 1. environment -------------------------------------------------------------------------------
[[ -f "$HOME/.cargo/env" ]] && source "$HOME/.cargo/env"
if [[ -z "${LLVM_CONFIG:-}" && -x "$HOME/llvm18/bin/llvm-config" ]]; then export LLVM_CONFIG="$HOME/llvm18/bin/llvm-config"; fi
[[ -n "${LLVM_CONFIG:-}" ]] || die "LLVM_CONFIG not set (source ~/.ruffle-radv-env)"
export LLVM_CONFIG
LLVM_BIN="$("$LLVM_CONFIG" --bindir)"; export PATH="$LLVM_BIN:$HOME/.local/bin:$PATH"
VK="${PS5_VULKAN_DIR:-$HOME/ps5gpu/PS5_Vulkan}"
need "$VK/tools/radv-link.sh" "PS5_VULKAN_DIR=$VK has no tools/radv-link.sh"
RADV_ARCHIVE="${RADV_ARCHIVE:-$VK/.deps/native/radv-release/lib/libvulkan_radeon.ps5.a}"
need "$RADV_ARCHIVE" "no RADV archive at $RADV_ARCHIVE — run build-radv-server.sh first"
SDK="${PS5_PAYLOAD_SDK:-$VK/.deps/native/ps5-payload-sdk}"
need "$SDK/bin/prospero-clang" "no prospero-clang under PS5_PAYLOAD_SDK=$SDK"
need "$SDK/target/lib/libps5platform.a" "$SDK has no platform layer (libps5platform.a): the title needs PS5_Vulkan's SDK (.deps/native/ps5-payload-sdk), not the plain v0.43"
export PS5_PAYLOAD_SDK="$SDK"
SYSROOT="$SDK/target"; STUBDIR="$SYSROOT/lib"
TCC="$SDK/bin/prospero-clang"; TCXX="$SDK/bin/prospero-clang++"; LLD="$SDK/bin/prospero-lld"
TBIN="$("$SDK/bin/prospero-llvm-config" --bindir 2>/dev/null || true)"; [[ -n "$TBIN" ]] || TBIN="$LLVM_BIN"
NM="$TBIN/llvm-nm"; READELF="$TBIN/llvm-readelf"; AR="$TBIN/llvm-ar"; OBJDUMP="$TBIN/llvm-objdump"
for t in "$TCC" "$TCXX" "$LLD" "$NM" "$READELF" "$AR"; do [[ -x "$t" ]] || die "missing tool: $t"; done
KIT="${PS5_RUST_KIT:-$HERE/../ps5-rust-title}"; KIT="$(cd "$KIT" 2>/dev/null && pwd || true)"
[[ -n "$KIT" && -f "$KIT/native-app/native_app_builder.cpp" ]] || die "ps5-rust-title kit not found (PS5_RUST_KIT=<path>)"
M1="${PS5_RUST_M1:-$HERE/../ruffle-ps5-m1}"; M1="$(cd "$M1" 2>/dev/null && pwd || true)"
[[ -n "$M1" && -f "$M1/shim/ps5_shim.c" ]] || die "ruffle-ps5-m1 kit not found (PS5_RUST_M1=<path>)"
NATIVE="$KIT/native-app"
TOOL="$KIT/host/ps5-native-tool"
if [[ ! -x "$TOOL" ]]; then
    log "building the host converter (clang++ + zlib)"
    ZI="${ZLIB_INCLUDE:-$VK/.deps/native/zlib/root/usr/include}"; ZA="${ZLIB_ARCHIVE:-$VK/.deps/native/zlib/root/usr/lib/libz.a}"
    [[ -f "$ZA" && -f "$ZI/zlib.h" ]] || die "static zlib not found (ZLIB_INCLUDE/ZLIB_ARCHIVE; build-radv-server.sh's setup makes one)"
    mkdir -p "$KIT/host"
    clang++ -std=c++20 -O2 -static -I "$ZI" "$NATIVE/native_app_builder.cpp" "$NATIVE/self_container.cpp" \
        "$NATIVE/elf_object.cpp" "$NATIVE/sce_module_writer.cpp" "$ZA" -o "$TOOL"
fi
LIBC_PRX="$NATIVE/runtime/libc.prx"; need "$LIBC_PRX" "native-app/runtime/libc.prx missing"
(cd "$NATIVE/runtime" && sha256sum -c libc.prx.sha256 >/dev/null) || die "libc.prx does not match its pinned digest"
ok "SDK $SDK ($("$TCC" --version | head -1)); RADV $(du -h "$RADV_ARCHIVE" | cut -f1); kit $KIT; m1 $M1; $JOBS jobs"

# Hardware-validated loader profile (Jelly5 app/scripts/build.sh, PS5_Vulkan tools/build-radv-title.sh).
MODULE_SDK=0x02000009
COMPANION_SDK=0x08050001
FSELF_MAGIC=0x1D3D154F
TFLAGS=(-fno-plt -fno-stack-protector -ffunction-sections -fdata-sections)

PARAM="$HERE/sce_sys/param.json"
TITLE_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["titleId"])' "$PARAM")"
BUILD="$HERE/build"; APPDIR="$BUILD/app/$TITLE_ID"
[[ $CLEAN == 1 ]] && rm -rf "$BUILD" "$HERE/target"
rm -rf "$BUILD/obj" "$BUILD/stubs"; mkdir -p "$BUILD/obj" "$BUILD/stubs" "$BUILD/app"

# --- 1a. this machine's folder paths out of what is shipped (V12) ------------------------------------
# scrub_paths FILE...          overwrite them (tools/scrub-paths.py says how many places)
# scrub_paths --check FILE...  only look
# What is looked for: the home folder, as $HOME names it and as it resolves; and the folder this
# project is in, when that is not under the home folder and has the account's name in it. The
# account's and the host's names are counted afterwards (never printed). Never fatal: a title with
# the paths in it works the same.
scrub_paths() {
    local mode=() args=() me host real proj
    if [[ "${1:-}" == --check ]]; then mode=(--check); shift; fi
    if [[ "${R5_KEEP_PATHS:-0}" == 1 ]]; then
        [[ ${#mode[@]} == 0 ]] && echo "   ! R5_KEEP_PATHS=1: this machine's folder paths are left in ${*##*/}"
        return 0
    fi
    if [[ ! -f "$HERE/tools/scrub-paths.py" ]]; then echo "   ! tools/scrub-paths.py is missing: this machine's folder paths stay in ${*##*/}"; return 0; fi
    me="$(id -un 2>/dev/null || true)"; host="$(hostname 2>/dev/null || true)"
    real="$(cd "${HOME:-/}" 2>/dev/null && pwd -P || true)"
    [[ -n "${HOME:-}" ]] && args+=(--prefix "$HOME")
    [[ -n "$real" && "$real" != "${HOME:-}" ]] && args+=(--prefix "$real")
    proj="$(cd "$HERE/.." && pwd -P)"
    if [[ -n "$me" && "$proj/" == */"$me"/* && "$proj/" != "${HOME:-/-}"/* && "$proj/" != "${real:-/-}"/* ]]; then args+=(--prefix "$proj"); fi
    [[ ${#args[@]} == 0 ]] && return 0
    [[ -n "$me" ]] && args+=(--name "$me")
    [[ -n "$host" ]] && args+=(--name "$host" --name "${host%%.*}")
    python3 "$HERE/tools/scrub-paths.py" "${mode[@]}" "${args[@]}" "$@" \
        || echo "   ! (above) this machine's folder paths may still be in ${*##*/}: the title works the same; say so with a build you post"
    return 0
}

# --- 1b. the web helper (V11) --------------------------------------------------------------------------
# web/r5web.c -> build/web/r5web.elf: the payload Ruffle5 sends to the console's payload loader when
# a web game is chosen (src/web.rs). Built before the long part, so a problem with it shows in the
# first seconds. It is linked as the SDK's samples are (prospero-clang; libSceSystemService and
# libSceUserService for opening a title); if the SDK's headers lack the process list, once more
# without it (-DR5WEB_NO_PS: only a list in its log is lost).
WEBDIR="$BUILD/web"; WEB_ELF="$WEBDIR/r5web.elf"; WEB_LOG="$BUILD/r5web-build.log"
rm -rf "$WEBDIR"; mkdir -p "$WEBDIR"; : > "$WEB_LOG"
if [[ "${R5WEB_SKIP:-0}" == 1 ]]; then
    echo "   ! R5WEB_SKIP=1: the web helper is not built; web games will say that it is missing"
else
    log "the web helper (web/r5web.c: the hand-off to the web engine and back)"
    need "$HERE/web/r5web.c" "web/r5web.c is missing (the 1.000.039 update puts it there)"
    web_cc() { "$TCC" -O1 -Wall "$@" -o "$WEB_ELF" "$HERE/web/r5web.c" -lSceSystemService -lSceUserService; }
    if web_cc >> "$WEB_LOG" 2>&1; then
        :
    elif echo "--- again, without the process list (-DR5WEB_NO_PS) ---" >> "$WEB_LOG"; web_cc -DR5WEB_NO_PS >> "$WEB_LOG" 2>&1; then
        echo "   ! the web helper built only without the process list (-DR5WEB_NO_PS): it works the same; send me build/r5web-build.log"
    else
        tail -40 "$WEB_LOG" | sed 's/^/     /'
        die "the web helper did not build — send me the lines above (build/r5web-build.log). To build Ruffle5 without it meanwhile: R5WEB_SKIP=1 ./build-title.sh --ruffle --bg"
    fi
    [[ -s "$WEB_ELF" && "$(head -c 4 "$WEB_ELF" | od -An -c | tr -d ' \n')" == '177ELF' ]] || die "build/web/r5web.elf is not an ELF file"
    { "$NM" -u "$WEB_ELF" 2>/dev/null; "$NM" -D -u "$WEB_ELF" 2>/dev/null; } | grep -oE '\bsce[A-Za-z0-9_]+' | sort -u | tr '\n' ' ' > "$BUILD/r5web-imports.txt" || true
    for sym in sceSystemServiceLaunchApp sceSystemServiceGetAppIdOfRunningBigApp sceUserServiceGetForegroundUser sceKernelSendNotificationRequest; do
        grep -qw "$sym" "$BUILD/r5web-imports.txt" || echo "   ! $sym is not among r5web.elf's imports as llvm-nm lists them (it linked, so this may only be how they are listed): send me this line"
    done
    scrub_paths "$WEB_ELF"
    ok "$(stat -c %s "$WEB_ELF") bytes r5web.elf (imports: $(cat "$BUILD/r5web-imports.txt"))"
fi

# --- 2. the Rust library -----------------------------------------------------------------------------
# 2a. the toolchain, as milestone 1's build.sh prepares it: nightly + rust-src, and std's one-cast
# patch for the FreeBSD-11 dirent (re-applied after every rustup update).
command -v rustup >/dev/null || die "rustup not found (milestone 1: ruffle-ps5-m1/build.sh --get-rust)"
CARGO=(cargo)
if rustup run nightly cargo --version >/dev/null 2>&1; then CARGO=(cargo +nightly); TC=nightly
else TC="$(rustup show active-toolchain | awk '{print $1}')"; export RUSTC_BOOTSTRAP=1; log "no nightly toolchain: using $TC with RUSTC_BOOTSTRAP=1"; fi
rustup component list --toolchain "$TC" --installed 2>/dev/null | grep -q '^rust-src' || rustup component add rust-src --toolchain "$TC"
STDFS="$(rustup run "$TC" rustc --print sysroot)/lib/rustlib/src/rust/library/std/src/sys/fs/unix.rs"
if [[ -f "$STDFS" ]] && grep -q 'd_ino: (\*entry_ptr)\.d_fileno,' "$STDFS"; then
    sed -i.ps5bak 's/d_ino: (\*entry_ptr)\.d_fileno,/d_ino: (*entry_ptr).d_fileno as u64,/' "$STDFS"
    ok "patched std for the FreeBSD-11 dirent"
fi
ok "rust: $("${CARGO[@]}" --version)"

# 2b. wgpu v30.0.1 for the surface patch (Cargo.toml [patch.crates-io] points at vendor/wgpu).
# Fetched by explicit tag ref (this server's git rejects tag clones) and patched once.
fetch_rev() {   # fetch_rev DIR URL REV(tag name or commit sha)
    local dir="$1" url="$2" rev="$3" ref="$3"
    [[ "$rev" =~ ^[0-9a-f]{40}$ ]] || ref="refs/tags/$rev"
    if [[ -f "$dir/.fetched-rev" && "$(<"$dir/.fetched-rev")" == "$rev" ]]; then return 0; fi
    rm -rf "$dir"; mkdir -p "$dir"
    git -C "$dir" init -q
    git -C "$dir" remote add origin "$url"
    git -C "$dir" fetch -q --no-tags --depth 1 origin "$ref" || die "git fetch $url $ref failed"
    git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD || die "git checkout of $ref failed"
    printf '%s\n' "$rev" > "$dir/.fetched-rev"
}
log "wgpu v30.0.1 sources (vendor/wgpu) + the surface patch"
fetch_rev "$HERE/vendor/wgpu" https://github.com/gfx-rs/wgpu.git v30.0.1
if ! grep -q PS5_RUFFLE_WGPU_HAL_PATCH_V1 "$HERE/vendor/wgpu/wgpu-hal/src/vulkan/instance.rs"; then
    git -C "$HERE/vendor/wgpu" apply --check "$HERE/tools/wgpu-hal-ps5-surface.patch" || die "tools/wgpu-hal-ps5-surface.patch does not apply to wgpu v30.0.1"
    git -C "$HERE/vendor/wgpu" apply "$HERE/tools/wgpu-hal-ps5-surface.patch"
fi
grep -q PS5_RUFFLE_WGPU_HAL_PATCH_V1 "$HERE/vendor/wgpu/wgpu-hal/src/vulkan/instance.rs" || die "the wgpu-hal patch is not in place"
ok "wgpu-hal patched (PS5_RUFFLE_WGPU_HAL_PATCH_V1)"
# 2b'. DirPlayer for Director / Shockwave games (src/shockwave.rs): its VM at a pinned commit plus
# tools/dirplayer-native.patch. Cargo.toml names it as a path dependency, so it is fetched for 3a too.
bash "$HERE/tools/fetch-dirplayer.sh" "$HERE/vendor/dirplayer" || die "DirPlayer could not be fetched or patched"
# 2b''. 1.000.036: Ruffle's crates for the Director Flash patch (Cargo.toml [patch] points at
# vendor/ruffle; it is named for 3a too).
bash "$HERE/tools/fetch-ruffle.sh" "$HERE/vendor/ruffle" || die "Ruffle could not be put in vendor/ruffle or patched"

# 2c. cargo: this crate to a staticlib. Same target and shim as milestone 1; std from source
# (.cargo/config.toml). -Zgit=shallow-deps: the pinned Ruffle revision is fetched shallow, not with
# its whole history. Capped at $JOBS rustc processes: the build box is shared.
CARGO_ARGS=(build --release -j "$JOBS" -Zgit=shallow-deps)
[[ $RUFFLE == 1 ]] && CARGO_ARGS+=(--features ruffle)
log "cargo ${CARGO_ARGS[*]} (first build compiles std + wgpu: several minutes at $JOBS jobs)"
"${NICE[@]}" "${CARGO[@]}" "${CARGO_ARGS[@]}"
RUST_A="$HERE/target/x86_64-sie-ps5/release/libruffle_ps5.a"
need "$RUST_A" "cargo finished but $RUST_A is missing"
# the shim in title mode (-DPS5_TITLE): libkernel-backed bodies for the POSIX calls the SDK's libc.a
# implements with raw syscalls, the FBSD_1.0 symver wrappers std binds, --wrap=ioctl's SO_NBIO body
"$TCC" -O2 -Wall -DPS5_TITLE "${TFLAGS[@]}" -c "$M1/shim/ps5_shim.c" -o "$BUILD/obj/ps5_shim_title.o"
"$TCC" -O2 -Wall "${TFLAGS[@]}" -c "$M1/shim/execinfo_stub.c" -o "$BUILD/obj/execinfo_stub.o"
"$TCC" -std=gnu11 -O2 -Wall "${TFLAGS[@]}" -c "$HERE/shell/dl_stubs.c" -o "$BUILD/obj/dl_stubs.o"
"$AR" rcs "$BUILD/obj/libps5shim_title.a" "$BUILD/obj/ps5_shim_title.o" "$BUILD/obj/execinfo_stub.o" "$BUILD/obj/dl_stubs.o"
RUST_LIBS=("$RUST_A" "$BUILD/obj/libps5shim_title.a")
ok "$(du -h "$RUST_A" | cut -f1) ${RUST_A##*/} + the shim in title mode"

# --- 3. the shell and the runtime pieces ---------------------------------------------------------------
# The CRT and C++ runtime are PS5_Vulkan's copies (tooling/native: the ones RADV titles ship with —
# the CRT sets the IEEE floating-point state); the converter, linker script, stubs and libc.prx are
# the kit's (the same BlackBearReloaded tail, hardware-validated with Rust std).
log "compiling the shell and the native-app runtime"
"$TCC" -std=gnu11 -O2 -Wall "${TFLAGS[@]}" -c "$HERE/shell/main.c" -o "$BUILD/obj/main.o"
"$TCC" -std=gnu11 -O2 -Wall "${TFLAGS[@]}" -c "$HERE/shell/pad.c" -o "$BUILD/obj/pad.o"
"$TCC" -std=gnu11 -O2 -Wall "${TFLAGS[@]}" -c "$HERE/shell/libc_fixes.c" -o "$BUILD/obj/libc_fixes.o"
# USB keyboard + mouse (src/hid.rs) and the import lookup src/cpu.rs uses; imports libSceSysmodule only
"$TCC" -std=gnu11 -O2 -Wall "${TFLAGS[@]}" -c "$HERE/shell/hid.c" -o "$BUILD/obj/hid.o"
VKNATIVE="$VK/tooling/native"; [[ -f "$VKNATIVE/app_crt.cpp" ]] || VKNATIVE="$NATIVE"
"$TCXX" -std=c++20 -O2 -fno-exceptions -fno-rtti "${TFLAGS[@]}" -c "$VKNATIVE/app_crt.cpp" -o "$BUILD/obj/app_crt.o"
"$TCXX" -std=c++20 -O2 -fno-exceptions -fno-rtti "${TFLAGS[@]}" -c "$VKNATIVE/app_cpp_runtime.cpp" -o "$BUILD/obj/app_cpp_runtime.o"
# libunwind.a names "pthread" as a dependent library; the console's pthreads come from libkernel.
"$AR" rcs "$BUILD/obj/libpthread.a" "$BUILD/obj/app_cpp_runtime.o"
"$TCC" -std=gnu11 -O2 -w "${TFLAGS[@]}" -c "$NATIVE/stubs/libc_ext.c" -o "$BUILD/obj/libc_ext.o"
"$TCC" -std=gnu11 -O2 -w "${TFLAGS[@]}" -c "$NATIVE/stubs/evo_dns.c" -o "$BUILD/obj/evo_dns.o"
"$TCC" -std=gnu11 -O2 -w "${TFLAGS[@]}" -c "$NATIVE/stubs/malloc_shim.c" -o "$BUILD/obj/malloc_shim.o"
# malloc_shim first as in the kit; with the platform's --wrap=malloc it is only the __real_ fallback
RUNTIME_OBJS=("$BUILD/obj/malloc_shim.o" "$BUILD/obj/app_crt.o" "$BUILD/obj/app_cpp_runtime.o"
              "$BUILD/obj/libc_ext.o" "$BUILD/obj/evo_dns.o")
# (evo_dns.c's log, evo_boot_log, is shell/main.c's since V10: into ruffle.log, not the kit's boot.log)
OBJS=("$BUILD/obj/main.o" "$BUILD/obj/pad.o" "$BUILD/obj/hid.o" "$BUILD/obj/libc_fixes.o")

# --- 4. the RADV link recipe (PS5_Vulkan tools/radv-link.sh) ----------------------------------------
export PS5_CLANG="$LLVM_BIN/clang"        # for Clang's builtins archive (__emutls_get_address)
# The recipe names the builtins by their classic path (lib/linux/libclang_rt.builtins-x86_64.a, as
# Debian's clang lays them out); the LLVM release tarball uses the per-target layout. Same archive.
RES="$("$PS5_CLANG" --print-resource-dir)"
if [[ ! -f "$RES/lib/linux/libclang_rt.builtins-x86_64.a" && -f "$RES/lib/x86_64-unknown-linux-gnu/libclang_rt.builtins.a" ]]; then
    mkdir -p "$RES/lib/linux"
    ln -sf ../x86_64-unknown-linux-gnu/libclang_rt.builtins.a "$RES/lib/linux/libclang_rt.builtins-x86_64.a"
    ok "builtins: the tarball's per-target libclang_rt.builtins.a linked under the name radv-link.sh expects"
fi
# shellcheck source=/dev/null
source "$VK/tools/radv-link.sh"
radv_link_recipe "$VK" "$SDK" "$RADV_ARCHIVE" || die "radv_link_recipe failed (missing input above)"
# V10: not the platform layer's name lookups. Its ps5_getaddrinfo answers EAI_FAIL whatever it is
# asked (SDK fork platform/src/libc.c), and the recipe's --defsym bound getaddrinfo to it over the
# console-resolver one evo_dns.o defines: every lookup the title made failed. The recipe's local map
# keeps naming these two, so evo_dns.o's definitions stay local (never exported) as before.
dns_bound=(); kept_flags=()
for f in "${radv_link_flags[@]}"; do
    case "$f" in
        --defsym=getaddrinfo=*|--defsym=freeaddrinfo=*|--defsym=getnameinfo=*|--defsym=gai_strerror=*) dns_bound+=("$f") ;;
        *) kept_flags+=("$f") ;;
    esac
done
radv_link_flags=("${kept_flags[@]}")
if [[ ${#dns_bound[@]} -gt 0 ]]; then ok "name lookups: the console's resolver (evo_dns.c), not the recipe's ${dns_bound[*]}"; fi
PLATFORM="$SDK/target/lib/libps5platform.a"
ok "RADV link: ${#radv_link_inputs[@]} inputs, ${#radv_link_flags[@]} flags (wraps + ps5_* bindings)"

# --- 5. PRX import stubs for system modules the SDK has no link stub for -----------------------------
# AGC: RADV's command processor imports (libSceAgc / libSceAgcDriver), as PS5_Vulkan's titles stub them.
UNDEF="$BUILD/obj-undef.txt"
for o in "${OBJS[@]}" "${RUNTIME_OBJS[@]}" "${RUST_LIBS[@]}" "$RADV_ARCHIVE" "$PLATFORM"; do
    "$NM" -u "$o" 2>/dev/null | grep -oE '\bsce[A-Za-z0-9_]+' || true
done | sort -u > "$UNDEF"
PRX_STUB_SOS=()
# libSceKeyboard / libSceMouse (1.000.023, shell/hid.c V3): imported directly, as Ruffle-Flash-PS5
# and ProsperoLight do; the SDK's own stub is used when it has one (it has libSceKeyboard, not
# libSceMouse).
for base in libSceVideodec2 libSceAudiodec libSceAgc libSceAgcDriver libSceCommonDialog libSceWebBrowserDialog \
            libSceKeyboard libSceMouse; do
    case "$base" in libSceKeyboard|libSceMouse) [[ -f "$STUBDIR/$base.so" ]] && continue ;; esac
    csrc="$BUILD/stubs/$base.c"; : > "$csrc"
    while read -r s; do
        case "$base" in
            libSceKeyboard) [[ "$s" == sceKeyboard* ]] || continue ;;
            libSceMouse)    [[ "$s" == sceMouse* ]] || continue ;;
            libSceAgcDriver) [[ "$s" == sceAgcDriver* ]] || continue ;;
            libSceAgc)       [[ "$s" == sceAgc* && "$s" != sceAgcDriver* ]] || continue ;;
            libSceVideodec2) [[ "$s" == sceVideodec2* ]] || continue ;;
            libSceAudiodec)  [[ "$s" == sceAudiodec* ]] || continue ;;
            libSceCommonDialog) [[ "$s" == sceCommonDialog* ]] || continue ;;
            libSceWebBrowserDialog) [[ "$s" == sceWebBrowserDialog* ]] || continue ;;
        esac
        echo "void $s(void){}" >> "$csrc"
    done < "$UNDEF"
    [[ -s "$csrc" ]] || continue
    so="$BUILD/stubs/$base.so"
    "$TCC" -shared -nostdlib -nodefaultlibs -fPIC -Wl,-soname,"$base.sprx" -o "$so" "$csrc"
    PRX_STUB_SOS+=("$so")
    printf '   %-28s %s syms\n' "$base.sprx" "$(wc -l < "$csrc")"
done
ok "sce* imports: $(wc -l < "$UNDEF") ($(tr '\n' ' ' < "$UNDEF"))"

# --- 6. link (the kit's line + the RADV recipe) ---------------------------------------------------------
log "linking"
CXX_RUNTIME=("$SYSROOT/lib/libc++.a" "$SYSROOT/lib/libc++abi.a" "$SYSROOT/lib/libunwind.a")
# SDK link stubs, minus the WebKit-process and system-process kernel variants: apps import libkernel only.
SDK_STUBS=()
for so in "$STUBDIR"/*.so; do
    case "$(basename "$so")" in libkernel_web.so|libScePosixForWebKit.so|libkernel_sys.so) continue ;; esac
    SDK_STUBS+=("$so")
done
# libc.a without its raw-syscall members (a title may not execute the syscall instruction)
LIBC_TITLE="$BUILD/obj/libc_title.a"
rm -rf "$BUILD/libc-title"; mkdir -p "$BUILD/libc-title"
(cd "$BUILD/libc-title" && "$AR" x "$SYSROOT/lib/libc.a" && rm -f mman.o mount.o syscalls.o && "$AR" rcs "$LIBC_TITLE" ./*.o)
LINK_LOG="$BUILD/link.log"
printf 'int ps5_import_count(void) { return 0; }\nconst char *ps5_import_null(int i) { (void)i; return 0; }\n' > "$BUILD/obj/import_check0.c"
"$TCC" -std=gnu11 -O1 -fPIC -w "${TFLAGS[@]}" -c "$BUILD/obj/import_check0.c" -o "$BUILD/obj/import_check0.o"
link_app() {
    # The kit's line (--allow-multiple-definition for evo_dns's resolver names; --wrap=ioctl for
    # std's set_nonblocking → SO_NBIO) with the RADV recipe's wraps/bindings and inputs spliced in:
    # the archive whole, then libc++/libc++abi/libunwind + builtins + the platform layer as a group.
    # --no-dynamic-linker (+ -z nodynamic-undefined-weak, the name newer lld gives the same rule):
    # Mesa's dispatch tables name every Vulkan entry point through a weak reference, hundreds of
    # which nothing defines (vk_common_*, wsi_*); without this lld exports each as a dynamic import
    # and the converter refuses them. With it they resolve to 0 at link time, as PS5_Vulkan's and
    # PS5_RetroArch's titles link (tools/check-driver.sh, build-title.sh). std's weak references
    # (posix_spawn_file_actions_addchdir_np) resolve the same way.
    "$LLD" -T "$NATIVE/ps5-pie.ld" --eh-frame-hdr --allow-multiple-definition \
        --no-dynamic-linker -z nodynamic-undefined-weak \
        --wrap=ioctl "${radv_link_flags[@]}" \
        --version-script "$NATIVE/app-symbols.map" --exclude-libs=ALL --error-limit=0 \
        -L "$BUILD/obj" -e _start -o "$BUILD/llvm-pie.elf" \
        "${RUNTIME_OBJS[@]}" "${OBJS[@]}" "$@" "${PRX_STUB_SOS[@]}" \
        --start-group "${RUST_LIBS[@]}" --end-group "${CXX_RUNTIME[@]}" \
        "${radv_link_inputs[@]}" \
        --as-needed "${SDK_STUBS[@]}" "${PRX_STUB_SOS[@]}" \
        --start-group "$LIBC_TITLE" --end-group \
        2> "$LINK_LOG"
}
if ! link_app "$BUILD/obj/import_check0.o"; then
    grep -oE "undefined symbol: .*" "$LINK_LOG" | sed 's/^undefined symbol: //' | sort -u > "$BUILD/undefined-symbols.txt" || true
    if [[ -s "$BUILD/undefined-symbols.txt" ]]; then
        echo "   $(wc -l < "$BUILD/undefined-symbols.txt") undefined symbols (build/undefined-symbols.txt):"
        head -60 "$BUILD/undefined-symbols.txt" | sed 's/^/     /'
    else tail -30 "$LINK_LOG"; fi
    die "link failed — send me build/undefined-symbols.txt or the lines above"
fi
# Runtime import check: the loader binds an import the console does not export to NULL, silently.
# Relink with a table of every import; the shell can toast the NULL ones at start. The imports are
# what the converter sees: the undefined entries of the dynamic symbol table (not nm's static
# table, where Mesa's unresolved weak entry points still appear as 'w').
IMPORTS="$BUILD/imports.txt"
"$READELF" --dyn-syms "$BUILD/llvm-pie.elf" | awk '$7=="UND" && $8!="" {print $8}' | sed 's/@.*//' | sort -u > "$IMPORTS"
python3 - "$IMPORTS" "$BUILD/obj/import_check.c" <<'PY'
import sys
names = [n for n in open(sys.argv[1]).read().split() if n and not n.startswith("ps5_import")]
c = ["/* generated by build-title.sh: every import of the eboot */"]
c += ["extern void %s(void) __asm__(\"%s\") __attribute__((weak));" % (n.replace('@','_').replace('.','_'), n) for n in names]
c += ["static const void *const s_addr[] = {"] + ["    (const void *)&%s," % n.replace('@','_').replace('.','_') for n in names] + ["};"]
c += ["static const char *const s_name[] = {"] + ['    "%s",' % n for n in names] + ["};"]
c += ["int ps5_import_count(void) { return %d; }" % len(names),
      "const char *ps5_import_null(int i) { return s_addr[i] ? 0 : s_name[i]; }"]
open(sys.argv[2], "w").write("\n".join(c) + "\n")
PY
"$TCC" -std=gnu11 -O1 -fPIC -w "${TFLAGS[@]}" -c "$BUILD/obj/import_check.c" -o "$BUILD/obj/import_check.o"
link_app "$BUILD/obj/import_check.o" || { tail -30 "$LINK_LOG"; die "relink with the import check failed"; }
ok "linked $(stat -c %s "$BUILD/llvm-pie.elf") bytes, $(wc -l < "$IMPORTS") imports"
# V10: getaddrinfo is evo_dns.c's (it imports the console's resolver), not the platform's stand-in.
SYMS="$("$NM" "$BUILD/llvm-pie.elf" 2>/dev/null || true)"
gai_at="$(awk '$3=="getaddrinfo"{print $1; exit}' <<<"$SYMS")"
p5_gai_at="$(awk '$3=="ps5_getaddrinfo"{print $1; exit}' <<<"$SYMS")"
[[ -n "$gai_at" ]] || die "the image has no getaddrinfo"
[[ "$gai_at" != "$p5_gai_at" ]] || die "getaddrinfo is the platform layer's ps5_getaddrinfo: every name lookup would fail"
grep -qx sceNetResolverStartNtoa "$IMPORTS" || die "the image does not import sceNetResolverStartNtoa: the console resolver (evo_dns.c) is not linked"
ok "getaddrinfo at 0x$gai_at is the console resolver's (imports sceNetResolverStartNtoa)"
if "$READELF" -d "$BUILD/llvm-pie.elf" | grep NEEDED | grep -E 'libkernel_|PosixForWebKit'; then
    die "the app imports a kernel variant (above): it would die before main"
fi
"$READELF" -d "$BUILD/llvm-pie.elf" | grep NEEDED | sed 's/^ */   /'
if "$READELF" -l "$BUILD/llvm-pie.elf" | grep -q 'TLS'; then die "the ELF has a TLS segment"; fi
# every import must be something a library THIS title links exports: the SDK stubs (minus the
# kernel variants) and the generated AGC stubs
"$NM" -D --defined-only "${SDK_STUBS[@]}" "${PRX_STUB_SOS[@]}" 2>/dev/null | awk 'NF==3{print $3}' | sort -u > "$BUILD/sdk-exports.txt"
if missing=$(comm -23 "$IMPORTS" "$BUILD/sdk-exports.txt" | grep -v '^ps5_import'); [[ -n "$missing" ]]; then
    echo "   imports no linked library exports (the loader would bind them to NULL):"; echo "$missing" | sed 's/^/     /'
    die "unexported imports — send me the list above"
fi
ok "import check: all $(wc -l < "$IMPORTS") imports are exported by the title's libraries"
# No raw syscalls: a title that executes the syscall instruction dies (SYSTEM_ILLEGAL_FUNCTION_CALL).
if [[ -x "$OBJDUMP" ]]; then
    rawfns=$("$OBJDUMP" -d --no-show-raw-insn "$BUILD/llvm-pie.elf" | awk '/^[0-9a-f]+ <.*>:$/{f=$2} /[[:space:]](syscall|sysenter)$/{print f}' | sort -u | tr '\n' ' ')
    if [[ -n "$rawfns" ]]; then
        echo "   functions that execute a raw syscall (illegal in a title): $rawfns"
        die "raw syscalls in the image — send me the function names above"
    fi
    ok "no raw syscall instructions in the image"
fi

# --- 7. convert, sign, assemble --------------------------------------------------------------------------
log "this machine's folder paths out of the linked title (tools/scrub-paths.py; R5_KEEP_PATHS=1 leaves them)"
scrub_paths "$BUILD/llvm-pie.elf"
log "converting + signing"
CONV_STUB_ARGS=(); for so in "${PRX_STUB_SOS[@]}"; do CONV_STUB_ARGS+=(--stub "$so"); done
"$TOOL" link --in "$BUILD/llvm-pie.elf" --out "$BUILD/eboot.elf" \
    --stub-dir "$STUBDIR" "${CONV_STUB_ARGS[@]}" \
    --module-sdk "$MODULE_SDK" --companion-sdk "$COMPANION_SDK" --file-name eboot.elf
scrub_paths --check "$BUILD/eboot.elf"     # what is signed next: looked at only, not changed
rm -rf -- "$APPDIR"; mkdir -p "$APPDIR/sce_sys" "$APPDIR/sce_module"
"$TOOL" self --sign --in "$BUILD/eboot.elf" --out "$APPDIR/eboot.bin" --magic "$FSELF_MAGIC"
cp "$PARAM" "$APPDIR/sce_sys/param.json"
cp "$LIBC_PRX" "$APPDIR/sce_module/libc.prx"
for asset in icon0.png pic0.png pic1.png pic0.dds pic1.dds; do
    [[ -f "$HERE/sce_sys/$asset" ]] && cp "$HERE/sce_sys/$asset" "$APPDIR/sce_sys/"
done
cp "$HERE/controls.txt" "$APPDIR/controls.txt"   # the defaults' notes (all comments: no effect until edited)
# Custom Mappings: the shipped presets (dadnme), and on the console every mapping the controls editor
# writes (shell/main.c MAPPINGS_DIR = /data/homebrew/<id>/Custom Mappings, which is this folder)
mkdir -p "$APPDIR/Custom Mappings"
cp "$HERE/Custom Mappings"/*.controls.txt "$APPDIR/Custom Mappings/"
grep -q "/data/homebrew/$TITLE_ID/Custom Mappings" "$HERE/shell/main.c" || die "shell/main.c MAPPINGS_DIR is not /data/homebrew/$TITLE_ID/Custom Mappings"
mkdir -p "$APPDIR/games"                          # where the menu looks (shell/main.c GAMES_DIR); yours on the console
cp "$HERE/games-README.txt" "$APPDIR/games/README.txt"
grep -q "\"titleId\": \"$TITLE_ID\"" "$PARAM" || die "param.json titleId is not $TITLE_ID"
grep -q "/data/homebrew/$TITLE_ID/games" "$HERE/shell/main.c" || die "shell/main.c GAMES_DIR is not /data/homebrew/$TITLE_ID/games"
# V11: the web helper beside the eboot (src/web.rs reads /app0/web/r5web.elf, or the folder's full path)
if [[ -s "$WEB_ELF" ]]; then
    mkdir -p "$APPDIR/web"
    cp "$WEB_ELF" "$APPDIR/web/r5web.elf"
    grep -q "/data/homebrew/$TITLE_ID/web/r5web.elf" "$HERE/src/web.rs" || die "src/web.rs does not look for the helper in /data/homebrew/$TITLE_ID/web"
fi
"$TOOL" self --inspect --file "$APPDIR/eboot.bin" | grep -E "integrity|digest" | sed 's/^/   /' || true
ZIP="$BUILD/app/Ruffle5-$TITLE_ID.zip"; rm -f "$ZIP"
(cd "$BUILD/app" && zip -qrX "$ZIP" "$TITLE_ID")    # -X: without the owner's ids
log "done: $APPDIR"
echo "   $(du -sh "$APPDIR/eboot.bin" | cut -f1) eboot.bin · zip: $ZIP"
echo "   install: copy the $TITLE_ID folder to /data/homebrew/ on the console (FTP), so that"
echo "   /data/homebrew/$TITLE_ID/eboot.bin exists; a 'Ruffle5' tile appears under Games."
echo "   UPDATING: copy eboot.bin, sce_sys/ and web/ over the old ones -- do not delete the folder first:"
echo "   games/ holds your games and Custom Mappings/ your controls (copy a shipped preset again only"
echo "   if you want it back as it ships: it replaces your edits to that game's mapping)."
if [[ $RUFFLE == 1 ]]; then
    echo "   3b: Ruffle5 opens on its menu: /data/homebrew/$TITLE_ID/games/ (*.swf, or one game per"
    echo "       sub-folder with a cover.png) and a ruffle5/ folder on a USB drive. Cross plays, Triangle"
    echo "       on a game = its controls editor, Settings = the all-games controls, 4K output, player"
    echo "       options. In a game: hold OPTIONS = quick menu (resume, restart, volume, controls, cover,"
    echo "       FPS, back to the menu), L2 = on-screen keyboard. test-swf/bounce.swf is a known-good game."
    echo "       Mappings: /data/homebrew/$TITLE_ID/Custom Mappings/ (presets shipped:"
    echo "       $(for f in "$HERE/Custom Mappings"/*.controls.txt; do b="${f##*/}"; printf '%s ' "${b%.controls.txt}"; done)). Log: /data/ruffle5/ruffle.log"
    echo "       (a [Game] ms per loop line every 5 s while a game plays)"
    echo "       Web games (1.000.039): a .url file with a web address in games/ plays in the web engine,"
    echo "       BrowserPS5 RN (PPSA97024, installed separately), through web/r5web.elf. Its log:"
    echo "       /data/ruffle5/web/r5web.log"
else
    echo "   3a: the screen should cycle through colours for 8 s, with toasts. Log: /data/ruffle5/ruffle.log"
fi
