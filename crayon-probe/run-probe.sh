#!/usr/bin/env bash
# run-probe.sh — crayon-probe on the build server, the way dcr-probe's run-probe.sh works: no root,
# what it needs goes under ~/crayon-probe-tools, the box is shared (nice, at most JOBS cores), and
# what it found is zipped for sending.
# SPDX-License-Identifier: GPL-3.0-or-later
#
#   ./run-probe.sh --selftest                the probe's own page: shows that a browser runs here
#   ./run-probe.sh <folder | file.html | address> [seconds] [script] [--every S] [--size WxH]
#
#   seconds   how long the game runs (default 30)
#   script    timed input: "5 click 960 540; 8 key Enter; 10 down Right; 14 up Right; 18 snap menu"
#
# A game of your own: put its files (index.html and what it loads) in a folder and name the folder.
# An address on usecrayon.ai is refused unless you add --i-have-permission: Crayon's terms do not
# allow automated access Crayon has not approved (crayon_probe.py says more).
#
#   JOBS=n                       cores the browser may use (default 4: the idlest ones at that moment)
#   CRAYON_PROBE_NICE=n          its niceness (default 10; at 19, on a box with a load of 45, the
#                                browser of the first run here needed 11 s to draw its first frame)
#   CRAYON_PROBE_BROWSER=path    a Chrome or Chromium to use (default: one on PATH, else Chrome for
#                                Testing fetched once into ~/crayon-probe-tools, about 170 MB)
#   CRAYON_PROBE_FETCH=1         do not use a browser on PATH: fetch Chrome for Testing
#   CRAYON_PROBE_NO_SANDBOX=1    run the browser without its sandbox (only if it cannot start with
#                                it, and only for pages you trust)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS="${CRAYON_PROBE_TOOLS:-$HOME/crayon-probe-tools}"
OUT="${CRAYON_PROBE_OUT:-$HOME/crayon-probe-out}"
ZIP="${OUT%/}.zip"
# what is printed says ~ for the home folder: a terminal gets pasted on, and need not carry the
# account's name (crayon_probe.py does the same in everything it writes)
TILDE='~'; brief() { printf '%s' "${1/#"$HOME"/$TILDE}"; }
JOBS="${JOBS:-4}"
log() { echo "==> $*"; }
ok()  { echo "   ✓ $*"; }
die() { echo "error: $*" >&2; exit 1; }

[[ $# -ge 1 ]] || { sed -n '2,23p' "$0"; exit 1; }
case "$1" in -h|--help) sed -n '2,23p' "$0"; exit 0 ;; esac
if [[ "$1" == "--selftest" ]]; then
    shift
    [[ $# -eq 0 ]] && set -- 12 "3 click 960 540; 4 down Right; 6 up Right; 7 down Space; 8 snap lit; 8.5 up Space; 9 eval window.selftest.state()"
    set -- "$HERE/selftest" "$@"
fi
TARGET="$1"; shift

# --- 1. Python ---------------------------------------------------------------------------------------
command -v python3 >/dev/null || die "python3 is not on PATH"
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' || die "python3 is older than 3.8 ($(python3 --version 2>&1))"
fetch() {   # fetch URL FILE
    if command -v curl >/dev/null; then curl -fsSL --retry 2 -o "$2" "$1"
    elif command -v wget >/dev/null; then wget -q -O "$2" "$1"
    else python3 -c 'import sys, urllib.request; urllib.request.urlretrieve(sys.argv[1], sys.argv[2])' "$1" "$2"; fi
}

# --- 2. a browser --------------------------------------------------------------------------------------
is_browser() {   # a real program, not Ubuntu's chromium-browser script that only asks for the snap
    [[ -n "$1" && -f "$1" && -x "$1" ]] || return 1
    [[ $(stat -c %s "$1") -gt 100000 ]] && return 0
    ! head -c 400 "$1" | grep -q snap
}
BROWSER=""
CANDIDATES=("${CRAYON_PROBE_BROWSER:-}" "$TOOLS/chrome-linux64/chrome")
[[ "${CRAYON_PROBE_FETCH:-0}" == 1 ]] || CANDIDATES+=(google-chrome google-chrome-stable chromium chrome)
for c in "${CANDIDATES[@]}"; do
    [[ -n "$c" ]] || continue
    p="$c"; [[ "$c" == */* ]] || p="$(command -v "$c" 2>/dev/null || true)"
    if is_browser "$p"; then BROWSER="$p"; break; fi
done
if [[ -z "$BROWSER" ]]; then
    log "no Chrome or Chromium here: fetching Chrome for Testing into $(brief "$TOOLS") (about 170 MB, once)"
    mkdir -p "$TOOLS"
    fetch https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json "$TOOLS/cft.json" \
        || die "could not ask for Chrome for Testing's list (is the network reachable from here?)"
    URL="$(python3 - "$TOOLS/cft.json" <<'PY'
import json, sys
stable = json.load(open(sys.argv[1]))["channels"]["Stable"]
print([d["url"] for d in stable["downloads"]["chrome"] if d["platform"] == "linux64"][0])
PY
)" || die "Chrome for Testing's list is not as expected (send me $(brief "$TOOLS")/cft.json)"
    case "$URL" in https://storage.googleapis.com/chrome-for-testing-public/*/linux64/chrome-linux64.zip) ;; *) die "an address this does not expect for Chrome for Testing: $URL" ;; esac
    fetch "$URL" "$TOOLS/chrome-linux64.zip" || die "could not fetch $URL"
    rm -rf "$TOOLS/chrome-linux64"
    if command -v unzip >/dev/null; then (cd "$TOOLS" && unzip -q -o chrome-linux64.zip)
    else python3 - "$TOOLS/chrome-linux64.zip" "$TOOLS" <<'PY'
import os, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    for info in z.infolist():
        path = z.extract(info, sys.argv[2])
        mode = (info.external_attr >> 16) & 0o777
        if mode:
            os.chmod(path, mode)
PY
    fi
    rm -f "$TOOLS/chrome-linux64.zip"
    BROWSER="$TOOLS/chrome-linux64/chrome"
    is_browser "$BROWSER" || die "$(brief "$BROWSER") is not there after unpacking"
    ok "fetched $(basename "$URL") from $(echo "$URL" | cut -d/ -f5)"
fi

# --- 3. the libraries it needs, without root ----------------------------------------------------------
# A build server has no desktop: the browser's libraries (NSS, ATK, GBM, ...) may be missing. Their
# Ubuntu packages are downloaded (apt-get download needs no root) and unpacked under $TOOLS/root.
ROOT="$TOOLS/root"
libdirs() { echo "$ROOT/usr/lib/x86_64-linux-gnu:$ROOT/lib/x86_64-linux-gnu:$ROOT/usr/lib"; }
missing() {   # the libraries the browser, and what was unpacked for it, do not find
    { LD_LIBRARY_PATH="$(libdirs)${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd "$BROWSER" 2>/dev/null
      if [[ -d "$ROOT" ]]; then
          find "$ROOT" -name '*.so*' -type f 2>/dev/null | while read -r so; do
              LD_LIBRARY_PATH="$(libdirs)${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd "$so" 2>/dev/null || true
          done
      fi
    } | awk '/not found/ {print $1}' | sort -u
}
package_of() {   # the Ubuntu package of a library
    case "$1" in
        libnss3.so|libnssutil3.so|libsmime3.so|libssl3.so) echo libnss3 ;;
        libnspr4.so|libplc4.so|libplds4.so) echo libnspr4 ;;
        libatk-1.0.so.0) echo libatk1.0-0 ;;
        libatk-bridge-2.0.so.0) echo libatk-bridge2.0-0 ;;
        libatspi.so.0) echo libatspi2.0-0 ;;
        libcups.so.2) echo libcups2 ;;
        libdrm.so.2) echo libdrm2 ;;
        libxkbcommon.so.0) echo libxkbcommon0 ;;
        libXcomposite.so.1) echo libxcomposite1 ;;
        libXdamage.so.1) echo libxdamage1 ;;
        libXfixes.so.3) echo libxfixes3 ;;
        libXrandr.so.2) echo libxrandr2 ;;
        libXrender.so.1) echo libxrender1 ;;
        libXext.so.6) echo libxext6 ;;
        libXi.so.6) echo libxi6 ;;
        libX11.so.6) echo libx11-6 ;;
        libX11-xcb.so.1) echo libx11-xcb1 ;;
        libxcb.so.1) echo libxcb1 ;;
        libxcb-render.so.0) echo libxcb-render0 ;;
        libxcb-shm.so.0) echo libxcb-shm0 ;;
        libXau.so.6) echo libxau6 ;;
        libXdmcp.so.6) echo libxdmcp6 ;;
        libgbm.so.1) echo libgbm1 ;;
        libwayland-server.so.0) echo libwayland-server0 ;;
        libwayland-client.so.0) echo libwayland-client0 ;;
        libpango-1.0.so.0) echo libpango-1.0-0 ;;
        libpangocairo-1.0.so.0) echo libpangocairo-1.0-0 ;;
        libpangoft2-1.0.so.0) echo libpangoft2-1.0-0 ;;
        libcairo.so.2) echo libcairo2 ;;
        libpixman-1.so.0) echo libpixman-1-0 ;;
        libasound.so.2) echo libasound2 ;;
        libdbus-1.so.3) echo libdbus-1-3 ;;
        libexpat.so.1) echo libexpat1 ;;
        libglib-2.0.so.0|libgobject-2.0.so.0|libgio-2.0.so.0|libgmodule-2.0.so.0) echo libglib2.0-0 ;;
        libavahi-common.so.3) echo libavahi-common3 ;;
        libavahi-client.so.3) echo libavahi-client3 ;;
        libfontconfig.so.1) echo libfontconfig1 ;;
        libfreetype.so.6) echo libfreetype6 ;;
        libfribidi.so.0) echo libfribidi0 ;;
        libthai.so.0) echo libthai0 ;;
        libdatrie.so.1) echo libdatrie1 ;;
        libharfbuzz.so.0) echo libharfbuzz0b ;;
        libgraphite2.so.3) echo libgraphite2-3 ;;
        libpng16.so.16) echo libpng16-16 ;;
        libbsd.so.0) echo libbsd0 ;;
        libmd.so.0) echo libmd0 ;;
        libudev.so.1) echo libudev1 ;;
        libsystemd.so.0) echo libsystemd0 ;;
        *) echo "" ;;
    esac
}
tried=" "
for round in 1 2 3 4 5 6; do
    need="$(missing)"
    [[ -z "$need" ]] && break
    [[ $round == 1 ]] && log "the browser lacks $(echo "$need" | wc -l) librar(y/ies) here: getting their packages into $(brief "$ROOT") (no root needed)"
    command -v apt-get >/dev/null && command -v dpkg-deb >/dev/null || die "the browser needs these libraries and there is no apt-get / dpkg-deb to get them: $(echo $need)"
    got=0
    for lib in $need; do
        pkg="$(package_of "$lib")"
        [[ -n "$pkg" ]] || continue
        case "$tried" in *" $pkg "*) continue ;; esac
        tried="$tried$pkg "
        mkdir -p "$TOOLS/debs" "$ROOT"
        if (cd "$TOOLS/debs" && apt-get download "$pkg" >/dev/null 2>&1); then
            deb="$(ls -t "$TOOLS/debs/${pkg}"_*.deb 2>/dev/null | head -1)"
            [[ -n "$deb" ]] && dpkg-deb -x "$deb" "$ROOT" && { echo "   + $pkg ($lib)"; got=1; }
        else
            echo "   ! apt-get download $pkg failed ($lib)"
        fi
    done
    [[ $got == 1 ]] || break
done
need="$(missing)"
if [[ -n "$need" ]]; then
    echo "   still not found: $(echo $need)"
    die "the browser cannot start without those libraries — send me the line above"
fi
export LD_LIBRARY_PATH="$(libdirs)${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

# Fonts: with none, a page's text is boxes. Liberation's are unpacked beside the libraries if the
# machine has no font at all, and fontconfig is told where they are.
if ! { command -v fc-list >/dev/null && [[ -n "$(fc-list 2>/dev/null | head -1)" ]]; } && ! ls /usr/share/fonts/*/*/*.ttf >/dev/null 2>&1; then
    if ! ls "$ROOT"/usr/share/fonts/truetype/liberation/*.ttf >/dev/null 2>&1; then
        mkdir -p "$TOOLS/debs" "$ROOT"
        if command -v apt-get >/dev/null && (cd "$TOOLS/debs" && apt-get download fonts-liberation >/dev/null 2>&1); then
            dpkg-deb -x "$(ls -t "$TOOLS/debs"/fonts-liberation_*.deb | head -1)" "$ROOT" && echo "   + fonts-liberation (this machine has no fonts)"
        else
            echo "   ! this machine has no fonts and fonts-liberation could not be fetched: text in the pictures may be boxes"
        fi
    fi
    if ls "$ROOT"/usr/share/fonts/truetype/liberation/*.ttf >/dev/null 2>&1; then
        cat > "$TOOLS/fonts.conf" <<EOF
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <dir>$ROOT/usr/share/fonts</dir>
  <dir>/usr/share/fonts</dir>
  <cachedir>$TOOLS/fontconfig-cache</cachedir>
</fontconfig>
EOF
        export FONTCONFIG_FILE="$TOOLS/fonts.conf"
    fi
fi
ok "browser: $("$BROWSER" --version 2>/dev/null || brief "$BROWSER")"

# --- 4. run it, gently ---------------------------------------------------------------------------------
NICE=(nice -n "${CRAYON_PROBE_NICE:-10}"); command -v ionice >/dev/null 2>&1 && NICE+=(ionice -c 2 -n 7)
CPUS=""
if command -v taskset >/dev/null 2>&1; then
    # the JOBS cores that are idlest over half a second, of those this account may use
    CPUS="$(python3 - "$JOBS" <<'PY'
import os, sys, time
def snap():
    out = {}
    with open("/proc/stat") as f:
        for line in f:
            p = line.split()
            if p[0].startswith("cpu") and p[0][3:].isdigit():
                v = [int(x) for x in p[1:9]]
                out[int(p[0][3:])] = (v[3] + v[4], sum(v))
    return out
allowed = sorted(os.sched_getaffinity(0))
n = max(1, int(sys.argv[1]))
try:
    a = snap(); time.sleep(0.5); b = snap()
    idle = {c: (b[c][0] - a[c][0]) / float(max(1, b[c][1] - a[c][1])) for c in allowed if c in a and c in b}
    best = sorted(idle, key=lambda c: -idle[c])[:n] or allowed[:n]
except Exception:
    best = allowed[:n]
print(",".join(str(c) for c in sorted(best)))
PY
)" || CPUS=""
    [[ -n "$CPUS" ]] && NICE+=(taskset -c "$CPUS")
fi
EXTRA=()
[[ "${CRAYON_PROBE_NO_SANDBOX:-0}" == 1 ]] && EXTRA+=(--no-sandbox)
log "probing $(brief "$TARGET") (out: $(brief "$OUT"); cores ${CPUS:-any}, nice ${CRAYON_PROBE_NICE:-10}; load now: $(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null))"
mkdir -p "$OUT"
set +e
"${NICE[@]}" python3 "$HERE/crayon_probe.py" "$TARGET" "$OUT" "$@" --browser "$BROWSER" "${EXTRA[@]}"
rc=$?
set -e

# --- 5. pack what it found -----------------------------------------------------------------------------
rm -f "$ZIP"
if command -v zip >/dev/null; then (cd "$(dirname "$OUT")" && zip -qrX "$ZIP" "$(basename "$OUT")" -x '*/browser-profile/*')   # -X: without the owner's ids
else python3 - "$OUT" "$ZIP" <<'PY'
import os, sys, zipfile
out, target = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as z:
    for folder, _, files in os.walk(out):
        if "browser-profile" in folder:
            continue
        for name in files:
            path = os.path.join(folder, name)
            z.write(path, os.path.relpath(path, os.path.dirname(out)))
PY
fi
echo
if [[ $rc == 0 ]]; then
    echo "done. Read $(brief "$OUT")/report.txt; the pictures are beside it."
else
    echo "the probe ended with an error (above; $(brief "$OUT")/probe.log and error.txt have it too)."
fi
echo "send me: $(brief "$ZIP") ($(du -h "$ZIP" | cut -f1))"
exit $rc
