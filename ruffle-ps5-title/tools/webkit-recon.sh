#!/usr/bin/env bash
# webkit-recon.sh — what this server has for building the web engine itself (WebKit's PlayStation
# port, the way BrowserPS5 builds it), should Ruffle5 ever carry its own. It only looks: it installs
# nothing, builds nothing and changes nothing but the one file it writes, ~/webkit-recon.txt.
# 1.000.039. SPDX-License-Identifier: GPL-3.0-or-later
# 1.000.041: the file does not identify the server: no host name, ~ for the home folder, <account>
# for the account's name (a quota line names it), <host> should a command print the host's name.
#
#   bash tools/webkit-recon.sh        then send ~/webkit-recon.txt
#
# Why it is asked: BrowserPS5's build wants clang 19 or newer and a newer libc++ installed into the
# SDK (the SDK Ruffle5 builds with has clang 18, and must not be changed: the engine would get a
# copy), libraries for the console some of which have no recipe yet (cairo, pixman, brotli, libwpe),
# FFmpeg, GStreamer, Mesa's zink and WebKit itself: hours of compiling at 4 jobs and a lot of disk.
# This says whether the server can.
set -u
OUT="$HOME/webkit-recon.txt"
[[ -f "$HOME/.ruffle-radv-env" ]] && source "$HOME/.ruffle-radv-env" 2>/dev/null
say() { echo "$*" >> "$OUT"; }
run() { say ""; say "\$ $*"; ( timeout 60 "$@" 2>&1 | head -40 ) >> "$OUT" 2>&1; }
: > "$OUT"
say "webkit-recon $(date -u '+%Y-%m-%d %H:%M') UTC"
run uname -srm
say ""; say "$(grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release 2>/dev/null)"
say ""; say "cores: $(nproc 2>/dev/null) (allowed to this account: $(python3 -c 'import os; print(len(os.sched_getaffinity(0)))' 2>/dev/null))"
run uptime
say ""; say "$(grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree):' /proc/meminfo 2>/dev/null)"
run df -h "$HOME" /tmp
run df -i "$HOME"
command -v quota >/dev/null 2>&1 && run quota -s
say ""; say "limits (ulimit -a):"; ( ulimit -a 2>&1 | grep -E 'file size|open files|max user processes|virtual memory|max memory|cpu time' ) >> "$OUT"

say ""; say "== tools on PATH =="
for t in cmake ninja make clang clang++ clang-18 clang-19 clang-20 clang-21 ld.lld lld gcc g++ ruby perl python3 gperf bison flex git pkg-config unzip zstd xz curl wget rsync ccache meson patch; do
    p="$(command -v "$t" 2>/dev/null || true)"
    if [[ -n "$p" ]]; then say "$(printf '%-11s %s  [%s]' "$t" "$( ("$t" --version 2>&1 || true) | head -1 | cut -c1-70)" "$p")"; else say "$(printf '%-11s -' "$t")"; fi
done
say ""; say "== LLVM in the home folder =="
for d in "$HOME"/llvm* "$HOME"/clang*; do
    [[ -x "$d/bin/clang" ]] && say "$d: $("$d/bin/clang" --version 2>&1 | head -1)"
done
say ""; say "== Rust =="
[[ -f "$HOME/.cargo/env" ]] && source "$HOME/.cargo/env" 2>/dev/null
say "$(cargo --version 2>&1 | head -1); $(rustc --version 2>&1 | head -1)"

say ""; say "== the SDK Ruffle5 builds with (not to be changed) =="
SDK="${PS5_PAYLOAD_SDK:-$HOME/ps5gpu/PS5_Vulkan/.deps/native/ps5-payload-sdk}"
say "PS5_PAYLOAD_SDK=$SDK"
if [[ -x "$SDK/bin/prospero-clang" ]]; then
    say "$("$SDK/bin/prospero-clang" --version 2>&1 | head -1)"
    say "toolchain files: $(ls "$SDK/toolchain" 2>/dev/null | tr '\n' ' ')"
    say "libc++: $(grep -rhoE '_LIBCPP_VERSION +[0-9]+' "$SDK/target/include/c++/v1/__config" "$SDK/target/include/c++/v1/__config_site" 2>/dev/null | head -1)"
    say "target/lib: $(ls "$SDK/target/lib" 2>/dev/null | wc -l) files; the .a ones: $(ls "$SDK/target/lib" 2>/dev/null | grep -c '\.a$')"
    say "libraries for the console already there (a few names): $(ls "$SDK/target/lib" 2>/dev/null | grep -E 'libz|libpng|libjpeg|libfreetype|libcurl|libssl|libxml2|libsqlite|libicu|libcairo|libpixman|libharfbuzz|libwebp|libbrotli' | tr '\n' ' ')"
    say "size: $(timeout 60 du -sh "$SDK" 2>/dev/null | cut -f1)"
else
    say "(no prospero-clang there)"
fi
VK="${PS5_VULKAN_DIR:-$HOME/ps5gpu/PS5_Vulkan}"
say ""; say "== PS5_Vulkan ($VK) =="
if [[ -d "$VK" ]]; then
    say "commit: $(git -C "$VK" log -1 --format='%h %ad %s' --date=short 2>/dev/null | cut -c1-100)"
    say ".deps/native: $(ls "$VK/.deps/native" 2>/dev/null | tr '\n' ' ')"
    say "RADV archive: $(ls -la "$VK/.deps/native/radv-release/lib/libvulkan_radeon.ps5.a" 2>/dev/null | awk '{print $5, $6, $7, $8}')"
    # zink (OpenGL on Vulkan) is what an engine's WebGL would draw through: is Mesa's source here to build it from?
    say "Mesa source: $(ls -d "$VK"/.deps/*mesa* "$VK"/.deps/native/*mesa* "$VK"/mesa* 2>/dev/null | tr '\n' ' ')"
    say "size: $(timeout 90 du -sh "$VK" 2>/dev/null | cut -f1)"
else
    say "(not there)"
fi
say ""; say "== sizes in the home folder =="
for d in "$HOME/ruffle-ps5" "$HOME/.cargo" "$HOME/.rustup" "$HOME/crayon-probe-tools"; do
    [[ -d "$d" ]] && say "$(timeout 90 du -sh "$d" 2>/dev/null | cut -f1)  $d"
done
say ""; say "== can it reach what a build fetches? (status of one request each) =="
for u in https://github.com/WebKit/WebKit https://github.com/ramalhoboss/BrowserPS5 https://github.com/llvm/llvm-project/releases https://storage.googleapis.com/chrome-for-testing-public/; do
    say "$(curl -s -o /dev/null -m 15 -w '%{http_code}' "$u" 2>/dev/null || echo fail)  $u"
done
# what identifies the server, out of the file (bash only: no other tool is assumed here)
ME="$(id -un 2>/dev/null || true)"; HOST="$(hostname 2>/dev/null || true)"; REAL="$(cd "$HOME" 2>/dev/null && pwd -P || true)"
SHORT="${HOST%%.*}"; T='~'; A='<account>'; H='<host>'
: > "$OUT.tmp"
while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line//"$HOME"/$T}"
    [[ -n "$REAL" && "$REAL" != "$HOME" ]] && line="${line//"$REAL"/$T}"
    [[ ${#HOST} -ge 4 ]] && line="${line//"$HOST"/$H}"
    [[ ${#SHORT} -ge 4 ]] && line="${line//"$SHORT"/$H}"
    [[ ${#ME} -ge 4 ]] && line="${line//"$ME"/$A}"
    printf '%s\n' "$line" >> "$OUT.tmp"
done < "$OUT"
mv "$OUT.tmp" "$OUT"
echo "wrote ~/webkit-recon.txt ($(wc -l < "$OUT") lines) — send me that file"
