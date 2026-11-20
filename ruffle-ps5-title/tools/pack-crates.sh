#!/usr/bin/env bash
# pack-crates.sh — the Rust crates Ruffle5 builds with, packed for sending: the .crate files cargo
# already downloaded on this server (from its cache; nothing is fetched) and Cargo.lock, as parts of
# at most 20 MB. With them the title can be compiled and its tests run before a build reaches you;
# without them the Rust is compiled for the first time on this server. No root, nothing changed but
# the files it writes in your home folder. 1.000.040 (dcr-probe/run-probe.sh did this as its step 4).
# 1.000.041: the archive is written without the owner's names and ids (tar --owner=0 --group=0
# --numeric-owner): the account's and its group's names were in every entry, and the parts may go
# to a public branch. Parts made before that carry them: make them again before publishing them.
# SPDX-License-Identifier: GPL-3.0-or-later
#
#   bash tools/pack-crates.sh         then send every ~/ruffle5-crates.tar.partNN (it says how)
#
# Why they are not in the repository: they are other people's libraries (several hundred), which
# cargo downloads from crates.io by the versions Cargo.lock names; the repository holds Ruffle5's
# own source. Git dependencies (Ruffle, wgpu, DirPlayer, rustls-rustcrypto) are left out here: they
# come from GitHub at the other end. So are the Windows import-library crates (tens of MB, never used).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
die() { echo "error: $*" >&2; exit 1; }
[[ -f "$HERE/Cargo.lock" ]] || die "$HERE/Cargo.lock is not there: build the title once first (./build-title.sh --ruffle --bg)"
V="$HOME/ruffle5-crates"
rm -rf "$V"; mkdir -p "$V/crates"
cp "$HERE/Cargo.lock" "$V/ruffle-ps5-title.Cargo.lock"
if [[ -f "$HERE/../dcr-probe/Cargo.lock" ]]; then cp "$HERE/../dcr-probe/Cargo.lock" "$V/dcr-probe.Cargo.lock"; fi
sed -n 's/^pub const APP_VERSION: &str = "\(.*\)";/\1/p' "$HERE/src/lib.rs" > "$V/version.txt"
[[ -f "$HOME/.cargo/env" ]] && source "$HOME/.cargo/env"
{ cargo --version 2>&1 || true; rustc --version 2>&1 || true; rustup run nightly rustc --version 2>&1 || true; } > "$V/toolchain.txt"
echo "==> collecting the crates from cargo's cache"
python3 - "$V" "${CARGO_HOME:-$HOME/.cargo}" <<'PY'
import glob, os, re, shutil, sys
v, cargo_home = sys.argv[1], sys.argv[2]
want, skipped = {}, []
for lock in glob.glob(os.path.join(v, "*.Cargo.lock")):
    for block in open(lock).read().split("[[package]]")[1:]:
        name = re.search(r'^name = "([^"]+)"', block, re.M)
        ver = re.search(r'^version = "([^"]+)"', block, re.M)
        src = re.search(r'^source = "([^"]+)"', block, re.M)
        if not (name and ver and src) or not src.group(1).startswith("registry+"):
            continue
        n, x = name.group(1), ver.group(1)
        if re.match(r"windows_(x86_64|i686|aarch64)_(gnu|gnullvm|msvc)$", n) or re.match(r"winapi-.*-pc-windows-gnu$", n):
            skipped.append(f"{n}-{x}")
            continue
        want[(n, x)] = True
if not want:
    sys.exit("error: no registry crates are named in Cargo.lock")
caches = glob.glob(os.path.join(cargo_home, "registry", "cache", "*"))
missing, total = [], 0
for (n, x) in sorted(want):
    found = None
    for c in caches:
        p = os.path.join(c, f"{n}-{x}.crate")
        if os.path.isfile(p):
            found = p
            break
    if found:
        shutil.copy2(found, os.path.join(v, "crates"))
        total += os.path.getsize(found)
    else:
        missing.append(f"{n}-{x}")
open(os.path.join(v, "skipped.txt"), "w").write("\n".join(skipped) + "\n")
open(os.path.join(v, "missing.txt"), "w").write("\n".join(missing) + "\n")
print(f"   {len(want) - len(missing)} crates, {total / 1e6:.0f} MB; {len(missing)} not in the cache; {len(skipped)} Windows library crates left out")
PY
(cd "$HOME" && rm -f ruffle5-crates.tar ruffle5-crates.tar.part* && tar --owner=0 --group=0 --numeric-owner -cf ruffle5-crates.tar ruffle5-crates \
    && split -b 20m -d ruffle5-crates.tar ruffle5-crates.tar.part && rm -f ruffle5-crates.tar)
parts="$(ls "$HOME"/ruffle5-crates.tar.part* | wc -l)"
echo "   -> $parts parts of at most 20 MB (no owner's name or id in them):"
ls -l "$HOME"/ruffle5-crates.tar.part* | awk '{sub(".*/", "~/", $9); printf "      %s  %s\n", $5, $9}'
remote="$(git -C "$HERE" remote get-url origin 2>/dev/null || true)"
[[ -n "$remote" ]] || remote="git@github.com:TheUnwelcomed/RUFFLE5.git"
version="$(cat "$V/version.txt")"
echo
echo "==> two ways to get them to me (either one):"
echo "  a) attach every ~/ruffle5-crates.tar.partNN file to the chat; or"
echo "  b) put them on a branch of their own in the repository (I can read GitHub, not this server)."
echo "     These lines make a small repository of only the parts and push it as \"crates-cache\";"
echo "     the last one needs this server to be able to push to GitHub as you:"
echo "       rm -rf ~/crates-push && mkdir ~/crates-push && cd ~/crates-push && git init -q"
echo "       cp ~/ruffle5-crates.tar.part* . && git add ."
echo "       git -c user.name=ruffle5 -c user.email=ruffle5@localhost commit -qm \"crates from cargo's cache for Ruffle5 $version (not source)\""
echo "       git push -f $remote HEAD:refs/heads/crates-cache"
echo "     Tell me when it is there. Afterwards it can go again: git push $remote :crates-cache"
