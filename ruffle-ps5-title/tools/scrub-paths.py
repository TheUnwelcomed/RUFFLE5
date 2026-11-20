#!/usr/bin/env python3
# scrub-paths.py — PS5_RUFFLE_SCRUB_V1 — take the build machine's folder paths out of a linked program.
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Why (1.000.041). Compilers write the path of each source file into the program: Rust for the
# place a panic names (".../.cargo/registry/src/.../naga-x.y.z/src/lib.rs:123"), C for __FILE__. On
# this project's build server those paths start with the builder's home folder, which holds the
# account's name, and the program is what gets shared. build-title.sh runs this on the linked title
# and on the web helper before they are converted, signed and packed.
#
# What it does. Every place the given prefix stands in the file is overwritten with a neutral text
# of the SAME length ("/builder" and underscores), so nothing in the file moves: a panic still
# names its crate, file and line. One part of an ELF file is left alone: the string table the
# dynamic section uses (library names, run paths), because the title's converter reads it; what is
# left there is counted and said. Nothing else of the file is read as anything but bytes.
#
#   scrub-paths.py --prefix "$HOME" [--prefix DIR ...] [--name WORD ...] FILE [FILE ...]
#   scrub-paths.py --check --prefix "$HOME" FILE ...      look only; exit 3 if a path is in a file
#
# --name WORD: a word to count afterwards (the account's name, the host's name). It is only
# counted, never changed, and never printed: such a word can be the program's own.
# Exit: 0 done; 2 a file could not be read or written; 3 with --check, a path is there.
import argparse
import bisect
import mmap
import os
import struct
import sys

SHT_DYNAMIC, SHT_DYNSYM = 6, 11
PT_LOAD, PT_DYNAMIC = 1, 2
DT_NULL, DT_STRTAB, DT_STRSZ = 0, 5, 10


def neutral(n):
    """The text that takes a prefix's place: the same length, no name in it."""
    return b"/builder" + b"_" * (n - 8) if n >= 8 else b"/" + b"_" * (n - 1)


def usable(prefixes):
    """Prefixes worth looking for: at least two folders deep (/home/name, not /root or /), longest first."""
    out = []
    for p in prefixes:
        b = os.fsencode(p).rstrip(b"/")
        if b.startswith(b"/") and b.count(b"/") >= 2 and len(b) >= 6 and b not in out:
            out.append(b)
    return sorted(out, key=len, reverse=True)


def dynamic_strings(m):
    """The file ranges [(start, end)] of an ELF64 file's dynamic string table(s); [] for any other
    file. Raises ValueError for an ELF64 file whose tables do not make sense."""
    size = len(m)
    if size < 0x40 or m[:4] != b"\x7fELF":
        return []
    if m[4] != 2 or m[5] != 1:
        raise ValueError("an ELF file that is not 64-bit little-endian")
    e_phoff, e_shoff = struct.unpack_from("<QQ", m, 0x20)
    e_phentsize, e_phnum, e_shentsize, e_shnum = struct.unpack_from("<HHHH", m, 0x36)
    ranges = []

    def add(off, length):
        if off < 0 or length < 0 or off + length > size:
            raise ValueError("a string table that runs past the end of the file")
        if length and (off, off + length) not in ranges:
            ranges.append((off, off + length))

    sections = []
    if e_shoff and e_shnum:
        if e_shentsize < 0x40 or e_shoff + e_shnum * e_shentsize > size:
            raise ValueError("section headers that run past the end of the file")
        for i in range(e_shnum):
            at = e_shoff + i * e_shentsize
            sh_type, = struct.unpack_from("<I", m, at + 4)
            sh_offset, sh_size, sh_link = struct.unpack_from("<QQI", m, at + 0x18)
            sections.append((sh_type, sh_offset, sh_size, sh_link))
        for sh_type, _, _, sh_link in sections:
            if sh_type in (SHT_DYNAMIC, SHT_DYNSYM):
                if sh_link >= len(sections):
                    raise ValueError("a dynamic section whose string table is not there")
                _, off, length, _ = sections[sh_link]
                add(off, length)
    # the same table as the loader finds it (a file without section headers has only this)
    if e_phoff and e_phnum:
        if e_phentsize < 0x38 or e_phoff + e_phnum * e_phentsize > size:
            raise ValueError("program headers that run past the end of the file")
        loads, dyn = [], None
        for i in range(e_phnum):
            at = e_phoff + i * e_phentsize
            p_type, = struct.unpack_from("<I", m, at)
            p_offset, p_vaddr, _, p_filesz = struct.unpack_from("<QQQQ", m, at + 8)
            if p_type == PT_LOAD:
                loads.append((p_vaddr, p_offset, p_filesz))
            elif p_type == PT_DYNAMIC:
                dyn = (p_offset, p_filesz)
        if dyn:
            off, length = dyn
            if off + length > size:
                raise ValueError("a dynamic segment that runs past the end of the file")
            strtab = strsz = None
            for at in range(off, off + length - 15, 16):
                tag, val = struct.unpack_from("<qQ", m, at)
                if tag == DT_NULL:
                    break
                if tag == DT_STRTAB:
                    strtab = val
                elif tag == DT_STRSZ:
                    strsz = val
            if strtab is not None and strsz:
                for vaddr, p_offset, p_filesz in loads:
                    if vaddr <= strtab < vaddr + p_filesz:
                        add(p_offset + (strtab - vaddr), min(strsz, p_filesz - (strtab - vaddr)))
                        break
    return ranges


def places(m, needle):
    at = m.find(needle)
    while at != -1:
        yield at
        at = m.find(needle, at + len(needle))


def scrub(path, prefixes, names, check):
    """Returns (changed or found, kept in the dynamic strings, {name: count})."""
    size = os.path.getsize(path)
    if size == 0:
        return 0, 0, {}
    with open(path, "rb" if check else "r+b") as f:
        m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ if check else mmap.ACCESS_WRITE)
        try:
            try:
                keep = dynamic_strings(m)
            except ValueError:
                if not check:
                    raise
                keep = []           # only looking: a file whose tables do not parse is read as plain bytes
            done = kept = 0
            spans = []          # where a prefix stands or stood: a name inside one is not "elsewhere"
            for p in prefixes:
                new = neutral(len(p))
                for at in places(m, p):
                    spans.append(at)
                    if any(a < at + len(p) and at < b for a, b in keep):
                        kept += 1
                    else:
                        done += 1
                        if not check:
                            m[at:at + len(p)] = new
            spans.sort()
            longest = max(len(p) for p in prefixes)

            def elsewhere(at):
                i = bisect.bisect_right(spans, at) - 1
                return i < 0 or at >= spans[i] + longest
            counts = {n: sum(1 for at in places(m, n) if elsewhere(at)) for n in names}
            if not check:
                m.flush()
            return done, kept, counts
        finally:
            m.close()


def main():
    ap = argparse.ArgumentParser(add_help=True, description="Take a build machine's folder paths out of a linked program.")
    ap.add_argument("--check", action="store_true", help="look only: change nothing; exit 3 if a path is in a file")
    ap.add_argument("--prefix", action="append", default=[], help="a folder path to look for (repeat)")
    ap.add_argument("--name", action="append", default=[], help="a word to count afterwards (repeat)")
    ap.add_argument("files", nargs="+")
    a = ap.parse_args()
    prefixes = usable(a.prefix)
    names = []
    for n in a.name:
        b = os.fsencode(n.strip())
        if len(b) >= 4 and b not in names:
            names.append(b)
    if not prefixes:
        print("   - scrub-paths: no folder path to look for (a home folder like /root has no name in it)")
        return 0
    status = 0
    for path in a.files:
        label = os.path.basename(path)
        try:
            done, kept, counts = scrub(path, prefixes, names, a.check)
        except (OSError, ValueError) as e:
            why = e.strerror if isinstance(e, OSError) and e.strerror else str(e)
            print("   ! scrub-paths: {}: {} (the file is as it was)".format(label, why))
            status = 2
            continue
        if a.check:
            if done:
                print("   ! {}: this machine's folder path stands in it in {} place(s)".format(label, done))
                status = status or 3
            else:
                print("   ✓ {}: this machine's folder paths are not in it".format(label))
        elif done:
            print("   ✓ {}: {} place(s) that named this machine's folders now read {} (same length: nothing moved)".format(
                label, done, neutral(len(prefixes[0])).decode()))
        else:
            print("   ✓ {}: this machine's folder paths are not in it".format(label))
        if kept:
            print("   ! {}: {} more in its list of library names and paths, which is not touched (the converter reads it)".format(label, kept))
        seen = sum(counts.values())
        if seen:
            print("   ! {}: the account's or the host's name occurs {} time(s) elsewhere in it (only counted: it can be a word of the program's own)".format(label, seen))
    return status


if __name__ == "__main__":
    sys.exit(main())
