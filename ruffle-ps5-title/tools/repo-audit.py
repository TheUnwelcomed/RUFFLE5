#!/usr/bin/env python3
# repo-audit.py — PS5_RUFFLE_AUDIT_V1 — what this build server holds that the repository does not.
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Ruffle5 is built on one server, and a tool or a fix that exists only there is lost with it. This
# looks at the server and writes down, for sending:
#   0. the folder's own git checkout, if it is one: commits, branches and stashes that were never
#      pushed, and what is changed and not committed;
#   1. the project's folders against the repository's branch, file by file: what differs, what is
#      only here (small text files of that kind are copied along, so they can go into the
#      repository), what is only there;
#   2. helper files in the home folder whose names say they belong to this project;
#   3. the toolchain as it is: Rust, LLVM, the SDK, the RADV archive, every git checkout beside
#      PS5_Vulkan with its commit, and the changes made by hand in them, as patches;
#   4. sizes: what a fresh server would have to fetch or build again.
#
#   bash tools/repo-audit.sh          then send ~/ruffle5-audit.zip
#
# It only looks. It writes ~/ruffle5-audit/ and ~/ruffle5-audit.zip and nothing else; git is asked
# without its optional locks, so no checkout is touched. No root.
#
# What is NOT taken along: anything outside the project's folders and the checkouts named above
# (the home folder is not listed); build output (build/, target/, vendor/, .deps/, .git/); files
# whose name or text looks like a key, a token or a password (they are named in the report as
# "not copied"); binary files and files over 400 KB (named with their size).
# Nothing in the zip identifies the server: ~ stands for the home folder, <account> and <host> for
# the account's and the host's names, addresses lose any "user:password@", and the zip carries no
# owner's ids. Read ~/ruffle5-audit/report.txt before you send it, if you like.
#
#   R5_AUDIT_BRANCH=name   the branch to compare with (default: shockwave)
#   R5_AUDIT_REPO=folder   a copy of the repository already here (then nothing is fetched)
import difflib
import hashlib
import os
import re
import shutil
import subprocess
import sys
import zipfile

VERSION = "2"
REPO_URL = os.environ.get("R5_AUDIT_URL", "https://github.com/TheUnwelcomed/RUFFLE5.git")
BRANCH = os.environ.get("R5_AUDIT_BRANCH", "shockwave")
HOME = os.path.expanduser("~").rstrip("/") or "/"
OUT = os.path.join(HOME, "ruffle5-audit")
ZIP = OUT + ".zip"
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))     # the title's folder
PROJ = os.path.dirname(HERE)                                           # what holds the project's folders

SKIP_DIRS = {".git", "build", "target", "vendor", "__pycache__", "node_modules", ".deps"}
NOISE = re.compile(r"(\.before-[^/]*|\.ps5bak|\.orig|\.rej|~|\.log|\.tar\.gz|\.tgz|\.zip|\.o|\.a|\.pyc|\.swp|\.part\d+)$")
PRIVATE_NAME = re.compile(r"(?i)(id_rsa|id_dsa|id_ecdsa|id_ed25519|\.pem$|\.key$|\.p12$|\.pfx$|\.env$|token|secret|passw|credential"
                          r"|\.netrc$|\.git-credentials$|\.npmrc$|\.pypirc$|known_hosts$|authorized_keys$)")
PRIVATE_TEXT = re.compile(r"(-----BEGIN [A-Z ]*PRIVATE KEY-----|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}"
                          r"|(?im:^\s*(export\s+)?[A-Z0-9_]*(PASSWORD|PASSWD|API_?KEY|SECRET|TOKEN)[A-Z0-9_]*\s*=\s*\S{6,}))")
HOME_HELPER = re.compile(r"(?i)(ruffle|ps5|radv|dcr[-_]?probe|crayon|r5web|shockwave)")
MAX_FILE, MAX_TOTAL, MAX_PATCH = 400_000, 30_000_000, 3_000_000

report = []
copied_bytes = 0


def say(line=""):
    report.append(line)


def head(title):
    say()
    say("== {} ==".format(title))


def run(cmd, timeout=60, cwd=None):
    """A command's output as text; a note in brackets if it is not there or takes too long. Never raises."""
    env = dict(os.environ, GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1", LC_ALL="C")
    try:
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout, cwd=cwd, env=env,
                           stdin=subprocess.DEVNULL)
        return p.stdout.decode("utf-8", "replace").strip("\n").rstrip()
    except subprocess.TimeoutExpired:
        return "({}: no answer in {} s)".format(cmd[0], timeout)
    except OSError:
        return "({}: not there)".format(cmd[0])


def first_line(text):
    return text.splitlines()[0] if text else ""


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def is_text(path):
    try:
        with open(path, "rb") as f:
            return b"\0" not in f.read(8192)
    except OSError:
        return False


def read_text(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def why_not_copied(path, size):
    """None if a file may be taken along, else the reason it is only named."""
    if PRIVATE_NAME.search(os.path.basename(path)):
        return "not copied: its name looks private"
    if size > MAX_FILE:
        return "not copied: {} KB".format(size // 1000)
    if not is_text(path):
        return "not copied: not text"
    try:
        if PRIVATE_TEXT.search(read_text(path)):
            return "not copied: its text may hold a key or a password"
    except OSError:
        return "not copied: cannot be read"
    if copied_bytes + size > MAX_TOTAL:
        return "not copied: enough is already in the zip"
    return None


def take(path, into, rel):
    """Copy a file into the audit folder under into/rel; returns the note for the list."""
    global copied_bytes
    try:
        size = os.path.getsize(path)
    except OSError:
        return "cannot be read"
    why = why_not_copied(path, size)
    if why:
        return why
    dest = os.path.join(OUT, into, rel)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    shutil.copyfile(path, dest)
    copied_bytes += size
    return "copied to {}/".format(into)


def walk(root):
    """{relative path: full path} of a tree's files, without build output and git's own folders."""
    found = {}
    for folder, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS and not os.path.islink(os.path.join(folder, d)))
        for name in files:
            full = os.path.join(folder, name)
            if os.path.isfile(full) and not os.path.islink(full):
                found[os.path.relpath(full, root)] = full
    return found


# --- 1. the repository's branch -------------------------------------------------------------------
def fetch_repo():
    given = os.environ.get("R5_AUDIT_REPO")
    if given:
        if os.path.isdir(given):
            say("the repository: the copy named by R5_AUDIT_REPO (nothing fetched)")
            return given
        say("R5_AUDIT_REPO names a folder that is not there: nothing to compare with")
        return None
    dest = os.path.join(OUT, ".repo")
    os.makedirs(dest)
    # init + fetch of one ref, as build-radv-server.sh does it: plain clones stop on this server
    for step in (["git", "init", "-q"], ["git", "remote", "add", "origin", REPO_URL],
                 ["git", "fetch", "-q", "--no-tags", "--depth", "1", "origin", BRANCH],
                 ["git", "-c", "advice.detachedHead=false", "checkout", "-q", "FETCH_HEAD"]):
        try:
            p = subprocess.run(step, cwd=dest, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600,
                               stdin=subprocess.DEVNULL, env=dict(os.environ, GIT_TERMINAL_PROMPT="0"))
        except (OSError, subprocess.TimeoutExpired):
            say("the repository could not be fetched ({}): nothing to compare with; the rest is still here".format(step[1]))
            return None
        if p.returncode:
            say("the repository could not be fetched ({}: {}): nothing to compare with; the rest is still here".format(
                step[1], first_line(p.stdout.decode("utf-8", "replace"))))
            return None
    say("the repository: {} at {}, commit {}".format(REPO_URL, BRANCH, run(["git", "-C", dest, "log", "-1", "--format=%h %ad %s", "--date=short"])[:110]))
    return dest


# --- 1b. the folder's own git checkout: what was never pushed ---------------------------------------
def own_checkout():
    head("0. this folder's own git checkout: what was never pushed")
    top = run(["git", "-C", PROJ, "rev-parse", "--show-toplevel"])
    if not top or top.startswith(("(", "fatal", "error")):
        say("  {} is not a git checkout (it was copied or unzipped there): section 1 compares its files instead".format(PROJ))
        return
    origin = run(["git", "-C", top, "remote", "get-url", "origin"])
    say("  checkout: {}".format(top))
    say("  origin:   {}".format("(none)" if origin.startswith(("error", "fatal")) else origin))
    say("  on:       {} at {}".format(run(["git", "-C", top, "rev-parse", "--abbrev-ref", "HEAD"]),
                                     run(["git", "-C", top, "log", "-1", "--format=%h %ad %s", "--date=short"])[:120]))
    for line in run(["git", "-C", top, "for-each-ref", "--format=%(refname:short) %(objectname:short) -> %(upstream:short) %(upstream:track)", "refs/heads"]).splitlines():
        say("  branch:   {}".format(line.strip()))
    only = [x for x in run(["git", "-C", top, "log", "--oneline", "--branches", "--not", "--remotes", "-n", "40"]).splitlines() if x.strip()]
    say("  commits that are on no remote branch (as last fetched): {}".format(len(only) if only else "none"))
    for x in only:
        say("    " + x[:120])
    stashes = [x for x in run(["git", "-C", top, "stash", "list"]).splitlines() if x.strip()]
    say("  stashes: {}".format(len(stashes) if stashes else "none"))
    for x in stashes[:10]:
        say("    " + x[:120])
    status = [x for x in run(["git", "-C", top, "status", "--porcelain", "--untracked-files=normal"], timeout=300).splitlines() if x.strip()]
    tracked = [x for x in status if not x.startswith("?? ")]
    fresh = [x[3:] for x in status if x.startswith("?? ")]
    say("  changed and not committed: {} tracked file(s); {} name(s) not tracked".format(len(tracked), len(fresh)))
    for x in tracked[:80]:
        say("    " + x)
    if len(tracked) > 80:
        say("    ... {} more".format(len(tracked) - 80))
    for x in fresh[:60]:
        say("    ?? " + x)
    if len(fresh) > 60:
        say("    ... {} more".format(len(fresh) - 60))


# --- 2. the project's folders against it ------------------------------------------------------------
def compare(repo):
    head("1. the project's folders against the repository")
    say("here: {}".format(PROJ))
    version = re.search(r'APP_VERSION: &str = "([^"]*)"', read_text(os.path.join(HERE, "src", "lib.rs")) if os.path.isfile(os.path.join(HERE, "src", "lib.rs")) else "")
    say("Ruffle5 here: {}".format(version.group(1) if version else "?"))
    if not repo:
        # nothing to compare with: the files are listed with their hashes, to be compared elsewhere
        listed = 0
        with open(os.path.join(OUT, "files.tsv"), "w", encoding="utf-8") as f:
            f.write("what\tbytes\tsha256 (start)\tpath\tnote\n")
            for top in ("ruffle-ps5-title", "ps5-rust-title", "ruffle-ps5-m1", "dcr-probe", "crayon-probe", "ps5-gl-probe", "docs"):
                for rel, full in sorted(walk(os.path.join(PROJ, top)).items()) if os.path.isdir(os.path.join(PROJ, top)) else []:
                    try:
                        f.write("listed\t{}\t{}\t{}\t\n".format(os.path.getsize(full), sha256(full)[:16], os.path.join(top, rel)))
                        listed += 1
                    except OSError:
                        pass
        say("  {} file(s) listed with their hashes in files.tsv (nothing copied)".format(listed))
        return
    there_version = None
    lib = os.path.join(repo, "ruffle-ps5-title", "src", "lib.rs")
    if os.path.isfile(lib):
        there_version = re.search(r'APP_VERSION: &str = "([^"]*)"', read_text(lib))
    say("Ruffle5 in the repository: {}".format(there_version.group(1) if there_version else "?"))
    if version and there_version and version.group(1) != there_version.group(1):
        say("(the versions differ: the title's files that changed between them are listed as \"differs\")")
    repo_top = sorted(n for n in os.listdir(repo) if n != ".git" and os.path.isdir(os.path.join(repo, n)))
    rows = []      # (status, size, sha, path, note)
    same = 0
    for top in repo_top:
        mine = os.path.join(PROJ, top)
        if not os.path.isdir(mine):
            say("  {}/: not on this server".format(top))
            continue
        here, there = walk(mine), walk(os.path.join(repo, top))
        counts = {"same": 0, "differs": 0, "only here": 0, "only in the repository": 0}
        for rel in sorted(set(here) | set(there)):
            path = os.path.join(top, rel)
            if rel in here and rel in there:
                try:
                    a, b = sha256(here[rel]), sha256(there[rel])
                except OSError:
                    rows.append(("cannot be read", 0, "", path, ""))
                    continue
                if a == b:
                    counts["same"] += 1
                    same += 1
                    continue
                counts["differs"] += 1
                note = take(here[rel], "server-files", path)
                if note.startswith("copied") and is_text(there[rel]):
                    diff = list(difflib.unified_diff(read_text(there[rel]).splitlines(), read_text(here[rel]).splitlines(),
                                                     "repository/" + path, "server/" + path, lineterm="", n=2))
                    dest = os.path.join(OUT, "diffs", path + ".diff")
                    os.makedirs(os.path.dirname(dest), exist_ok=True)
                    with open(dest, "w", encoding="utf-8") as f:
                        f.write("\n".join(diff[:4000]) + ("\n... ({} more lines)\n".format(len(diff) - 4000) if len(diff) > 4000 else "\n"))
                rows.append(("differs", os.path.getsize(here[rel]), a[:16], path, note))
            elif rel in here:
                counts["only here"] += 1
                size = os.path.getsize(here[rel])
                if NOISE.search(rel):
                    rows.append(("only here (a leftover by its name)", size, "", path, "not copied"))
                else:
                    rows.append(("only here", size, sha256(here[rel])[:16], path, take(here[rel], "server-files", path)))
            else:
                counts["only in the repository"] += 1
                rows.append(("only in the repository", os.path.getsize(there[rel]), "", path, ""))
        say("  {}/: {}".format(top, ", ".join("{} {}".format(v, k) for k, v in counts.items())))
    # the files beside those folders, and folders the repository does not have
    if os.path.realpath(PROJ) != os.path.realpath(HOME):
        for name in sorted(os.listdir(PROJ)):
            full = os.path.join(PROJ, name)
            if name in repo_top or name in SKIP_DIRS or os.path.islink(full):      # .git is section 0's
                continue
            if os.path.isdir(full):
                files = walk(full)
                rows.append(("a folder only here", sum(os.path.getsize(p) for p in files.values()), "", name + "/",
                             "{} file(s) outside build output; not copied: tell me if it matters".format(len(files))))
            elif os.path.isfile(full):
                in_repo = os.path.isfile(os.path.join(repo, name))
                if in_repo and sha256(full) == sha256(os.path.join(repo, name)):
                    same += 1
                    continue
                size = os.path.getsize(full)
                if NOISE.search(name):
                    rows.append(("only here (a leftover by its name)", size, "", name, "not copied"))
                else:
                    rows.append(("differs" if in_repo else "only here", size, sha256(full)[:16], name, take(full, "server-files", name)))
    else:
        say("  (the project's folders are in the home folder itself: nothing else of it is looked at)")
    say("  {} file(s) are the same in both.".format(same))
    with open(os.path.join(OUT, "files.tsv"), "w", encoding="utf-8") as f:
        f.write("what\tbytes\tsha256 (start)\tpath\tnote\n")
        for row in rows:
            f.write("\t".join(str(x) for x in row) + "\n")
    shown = [r for r in rows if r[0] != "only in the repository"]
    say("  {} line(s) in files.tsv; those not about the repository's own files:".format(len(rows)))
    for what, size, _, path, note in shown[:120]:
        say("    {:<34} {:>9}  {}{}".format(what, size, path, "  [" + note + "]" if note else ""))
    if len(shown) > 120:
        say("    ... {} more in files.tsv".format(len(shown) - 120))


# --- 3. helper files in the home folder ---------------------------------------------------------------
def home_helpers(repo):
    head("2. files in the home folder named for this project")
    say("(only names with ruffle, ps5, radv, dcr-probe, crayon, r5web or shockwave in them; nothing else of the home folder is looked at)")
    status_in_repo = os.path.join(repo, "ruffle-ps5-title", "tools", "ruffle5-status.sh") if repo else None
    try:
        names = sorted(os.listdir(HOME))
    except OSError:
        names = []
    for name in names:
        full = os.path.join(HOME, name)
        if not HOME_HELPER.search(name) or os.path.islink(full) or name.startswith("ruffle5-audit"):
            continue
        if os.path.isdir(full):
            say("  {}/  (a folder)".format(name))
            continue
        size = os.path.getsize(full)
        if NOISE.search(name):
            say("  {:<44} {:>10}  [not copied: a log, an archive or a leftover by its name]".format(name, size))
        elif name == "ruffle5-status.sh" and status_in_repo and os.path.isfile(status_in_repo) and sha256(full) == sha256(status_in_repo):
            say("  {:<44} {:>10}  [the same as tools/ruffle5-status.sh in the repository]".format(name, size))
        else:
            say("  {:<44} {:>10}  [{}]".format(name, size, take(full, "home-files", name)))


# --- 4. the toolchain ---------------------------------------------------------------------------------
def checkout(path, label):
    """One git checkout: where it is from, which commit, and what was changed in it by hand."""
    say("  {}".format(path))
    origin = run(["git", "-C", path, "remote", "get-url", "origin"])
    say("    from:   {}".format("(no origin: made here, or its remote was removed)" if origin.startswith(("error", "fatal")) else origin))
    say("    commit: {}".format(run(["git", "-C", path, "log", "-1", "--format=%H %ad %s", "--date=short"])[:150]))
    say("    branch: {}".format(run(["git", "-C", path, "rev-parse", "--abbrev-ref", "HEAD"])))
    # what differs in a file's content, apart from files whose executable bit alone was set
    # (build-radv-server.sh sets it on the repositories' scripts: git then lists each as changed)
    changed = run(["git", "-C", path, "-c", "core.fileMode=false", "status", "--porcelain", "--untracked-files=no"], timeout=180)
    lines = [x for x in changed.splitlines() if x.strip()]
    with_modes = [x for x in run(["git", "-C", path, "status", "--porcelain", "--untracked-files=no"], timeout=180).splitlines() if x.strip()]
    bits = len(with_modes) - len(lines) if not changed.startswith("(") else 0
    if bits > 0:
        say("    executable bit set on {} script(s) (no content changed in them)".format(bits))
    if not lines:
        say("    changed by hand: nothing (the content of tracked files is as the commit has it)")
    elif changed.startswith("("):
        say("    changed by hand: {}".format(changed))
    else:
        say("    changed by hand: {} tracked file(s):".format(len(lines)))
        for x in lines[:60]:
            say("      " + x)
        if len(lines) > 60:
            say("      ... {} more".format(len(lines) - 60))
        diff = run(["git", "-C", path, "-c", "core.fileMode=false", "diff", "HEAD"], timeout=300)
        if len(diff.encode("utf-8", "replace")) > MAX_PATCH:
            say("    (the changes are {} KB as a patch: not taken along)".format(len(diff) // 1000))
        elif PRIVATE_TEXT.search(diff):
            say("    (the changes may hold a key or a password: not taken along)")
        elif diff and not diff.startswith("(git:"):
            os.makedirs(os.path.join(OUT, "patches"), exist_ok=True)
            with open(os.path.join(OUT, "patches", label + ".diff"), "w", encoding="utf-8") as f:
                f.write(diff + "\n")
            say("    -> patches/{}.diff (git diff HEAD: what a fresh checkout of that commit lacks)".format(label))
    new = run(["git", "-C", path, "status", "--porcelain", "--untracked-files=normal"], timeout=300)
    fresh = [x[3:] for x in new.splitlines() if x.startswith("?? ")]
    if fresh:
        say("    not tracked: {} name(s) (build output mostly; named, not copied): {}".format(len(fresh), ", ".join(fresh[:25]) + (" ..." if len(fresh) > 25 else "")))


def toolchain():
    head("3. the toolchain as it is on this server")
    say(first_line(run(["sh", "-c", ". /etc/os-release 2>/dev/null; echo \"$PRETTY_NAME\""])) + "; " + run(["uname", "-srm"]) + "; " + first_line(run(["ldd", "--version"])))
    say("cores: {}".format(run(["nproc"])))
    say()
    say("-- Rust --")
    say("rustup: {}".format(first_line(run(["rustup", "--version"]))))
    for line in run(["rustup", "toolchain", "list"]).splitlines():
        say("  toolchain: " + line)
    tc = "nightly" if not run(["rustup", "run", "nightly", "rustc", "-V"]).startswith(("(", "error")) else ""
    rustc = ["rustup", "run", tc, "rustc"] if tc else ["rustc"]
    for line in run(rustc + ["-Vv"]).splitlines():
        say("  " + line)
    say("  " + first_line(run((["rustup", "run", tc] if tc else []) + ["cargo", "-V"])))
    src = "rust-src" in run(["rustup", "component", "list", "--installed"] + (["--toolchain", tc] if tc else []))
    say("  rust-src installed: {}".format("yes" if src else "no"))
    sysroot = run(rustc + ["--print", "sysroot"])
    unix_rs = os.path.join(sysroot, "lib/rustlib/src/rust/library/std/src/sys/fs/unix.rs")
    if os.path.isfile(unix_rs):
        say("  std's dirent cast for the console (d_fileno as u64): {}".format("in place" if "d_ino: (*entry_ptr).d_fileno as u64" in read_text(unix_rs) else "NOT in place"))
    say("  to get this one again: rustup toolchain install nightly-<the day after the commit-date above> --component rust-src")
    say()
    say("-- LLVM, the SDK, RADV --")
    env_file = os.path.join(HOME, ".ruffle-radv-env")
    if os.path.isfile(env_file):
        say("~/.ruffle-radv-env:")
        for line in read_text(env_file).splitlines():
            say("    " + line)
    llvm_config = os.environ.get("LLVM_CONFIG") or os.path.join(HOME, "llvm18/bin/llvm-config")
    say("LLVM_CONFIG: {} -> {}".format(llvm_config, first_line(run([llvm_config, "--version"]))))
    vk = os.environ.get("PS5_VULKAN_DIR") or os.path.join(HOME, "ps5gpu/PS5_Vulkan")
    sdk = os.environ.get("PS5_PAYLOAD_SDK") or os.path.join(vk, ".deps/native/ps5-payload-sdk")
    say("SDK: {}".format(sdk))
    if os.path.isdir(sdk):
        say("  prospero-clang: {}".format(first_line(run([os.path.join(sdk, "bin/prospero-clang"), "--version"]))))
        say("  top level: {}".format(" ".join(sorted(os.listdir(sdk)))[:300]))
        revision = os.path.join(sdk, ".ps5-sdk-revision")
        if os.path.isfile(revision) and is_text(revision):
            say("  .ps5-sdk-revision: {}".format(" | ".join(read_text(revision).split("\n")[:4]).strip(" |")[:200]))
        for rel in ("target/lib/libps5platform.a", "target/lib/libkernel_web.so", "target/lib/libSceSystemService.so"):
            p = os.path.join(sdk, rel)
            say("  {}: {}".format(rel, "{} bytes, sha256 {}".format(os.path.getsize(p), sha256(p)[:16]) if os.path.isfile(p) else "not there"))
        stub = os.path.join(sdk, "target/lib")
        if os.path.isdir(stub):
            say("  target/lib: {} file(s)".format(len(os.listdir(stub))))
        say("  size: {}".format(run(["du", "-sh", sdk], timeout=180).split("\t")[0]))
    else:
        say("  (not there)")
    radv = os.environ.get("RADV_ARCHIVE") or os.path.join(vk, ".deps/native/radv-release/lib/libvulkan_radeon.ps5.a")
    if os.path.isfile(radv):
        say("RADV archive: {}: {} bytes, sha256 {}".format(radv, os.path.getsize(radv), sha256(radv)))
    else:
        say("RADV archive: {} is not there".format(radv))
    for found in run(["find", os.path.join(vk, ".deps"), "-maxdepth", "4", "-name", ".revision"], timeout=120).splitlines():
        if os.path.isfile(found):
            say("  {}: {}".format(found, read_text(found).strip()[:80]))
    say()
    say("-- git checkouts beside PS5_Vulkan (the three repositories build-radv-server.sh clones, and any other) --")
    base = os.path.dirname(vk.rstrip("/"))
    seen = []
    if os.path.isdir(base) and os.path.realpath(base) != os.path.realpath(HOME):
        for folder, dirs, _ in os.walk(base):
            depth = os.path.relpath(folder, base).count(os.sep) + (0 if folder == base else 1)
            if ".git" in dirs or os.path.isfile(os.path.join(folder, ".git")):
                seen.append(folder)
                dirs[:] = []
                continue
            dirs[:] = [] if depth >= 3 else sorted(d for d in dirs if not os.path.islink(os.path.join(folder, d)))
            if len(seen) >= 30:
                break
    elif os.path.isdir(os.path.join(vk, ".git")):
        seen.append(vk)
    for path in list(seen):        # and checkouts a repository keeps under its .deps/ (not tracked by it)
        deps = os.path.join(path, ".deps")
        for folder, dirs, _ in os.walk(deps) if os.path.isdir(deps) else []:
            if ".git" in dirs or os.path.isfile(os.path.join(folder, ".git")):
                seen.append(folder)
                dirs[:] = []
            elif os.path.relpath(folder, deps).count(os.sep) >= 2:
                dirs[:] = []
            else:
                dirs[:] = sorted(d for d in dirs if not os.path.islink(os.path.join(folder, d)))
    if not seen:
        say("  (none found under {})".format(base))
    for path in seen:
        checkout(path, os.path.relpath(path, base).replace(os.sep, "_"))
    say()
    say("-- what the title's build fetched (vendor/) --")
    for name in ("wgpu", "dirplayer", "ruffle"):
        d = os.path.join(HERE, "vendor", name)
        rev = os.path.join(d, ".fetched-rev")
        sha = os.path.join(d, ".patch-sha")
        say("  vendor/{}: {}{}".format(name, read_text(rev).strip() if os.path.isfile(rev) else "not there",
                                     "; patch " + read_text(sha).strip()[:16] if os.path.isfile(sha) else ""))
    lock = os.path.join(HERE, "Cargo.lock")
    if os.path.isfile(lock):
        text = read_text(lock)
        say("  Cargo.lock: {} packages ({} from crates.io), sha256 {}".format(text.count("[[package]]"), text.count('source = "registry+'), sha256(lock)[:16]))
    cargo_home = os.environ.get("CARGO_HOME") or os.path.join(HOME, ".cargo")
    cache = os.path.join(cargo_home, "registry", "cache")
    crates = sum(len([f for f in files if f.endswith(".crate")]) for _, _, files in os.walk(cache)) if os.path.isdir(cache) else 0
    say("  cargo's cache: {} .crate file(s) (tools/pack-crates.sh packs the ones Cargo.lock names)".format(crates))
    say()
    say("-- other tools --")
    for tool, arg in (("git", "--version"), ("python3", "--version"), ("zip", "-v"), ("unzip", "-v"), ("cmake", "--version"), ("meson", "--version"),
                      ("ninja", "--version"), ("make", "--version"), ("gcc", "--version"), ("clang", "--version"), ("curl", "--version"),
                      ("google-chrome", "--version"), ("flock", "--version")):
        where = shutil.which(tool)
        line = first_line(run([tool, arg])) if where else "not on PATH"
        if tool in ("zip", "unzip") and where:
            line = next((x.strip() for x in run([tool, arg]).splitlines() if "Zip" in x and ("Info-ZIP" in x or "by" in x)), line)
        say("  {:<14} {}{}".format(tool, line[:90], "  [{}]".format(where) if where else ""))
    head("4. sizes: what a fresh server fetches or builds again")
    for d in [os.path.join(PROJ, n) for n in sorted(os.listdir(PROJ))] if os.path.realpath(PROJ) != os.path.realpath(HOME) else [HERE]:
        if os.path.isdir(d) and not os.path.islink(d):
            say("  {:>8}  {}".format(run(["du", "-sh", d], timeout=240).split("\t")[0], d))
    for d in (base if os.path.realpath(base) != os.path.realpath(HOME) else vk, cargo_home, os.environ.get("RUSTUP_HOME") or os.path.join(HOME, ".rustup"),
              os.path.join(HOME, "llvm18"), os.path.join(HOME, "crayon-probe-tools")):
        if os.path.isdir(d):
            say("  {:>8}  {}".format(run(["du", "-sh", d], timeout=240).split("\t")[0], d))


# --- 5. nothing that identifies the server ------------------------------------------------------------
def tidy_all():
    homes = sorted({h for h in (HOME, os.path.realpath(HOME)) if h.count("/") >= 2}, key=len, reverse=True)
    host = run(["hostname"])
    words = []
    for word, mark in ((host, "<host>"), (host.split(".")[0], "<host>"), (run(["id", "-un"]), "<account>")):
        if len(word) >= 4 and not word.startswith("(") and re.fullmatch(r"[A-Za-z0-9._-]+", word):
            words.append((re.compile(r"(?<![A-Za-z0-9_])" + re.escape(word) + r"(?![A-Za-z0-9_])"), mark))
    creds = re.compile(r"\b([a-z][a-z0-9+.-]*://)[^/\s@:]+(:[^/\s@]*)?@")

    def tidy(text):
        for h in homes:
            text = text.replace(h, "~")
        text = creds.sub(r"\1", text)
        for pattern, mark in words:
            text = pattern.sub(mark, text)
        return text

    for folder, _, files in os.walk(OUT):
        for name in files:
            path = os.path.join(folder, name)
            if not is_text(path):
                continue
            try:
                with open(path, encoding="utf-8", errors="surrogateescape") as f:
                    text = f.read()
                new = tidy(text)
                if new != text:
                    with open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
                        f.write(new)
            except OSError:
                pass
    return tidy


def main():
    if os.path.realpath(HOME) in ("/", ""):
        sys.exit("error: no home folder to write into")
    shutil.rmtree(OUT, ignore_errors=True)
    if os.path.exists(ZIP):
        os.remove(ZIP)
    os.makedirs(OUT)
    os.environ["PATH"] = os.path.join(HOME, ".cargo", "bin") + os.pathsep + os.environ.get("PATH", "")
    say("repo-audit {} — what this server holds that the repository does not".format(VERSION))
    say(run(["date", "-u", "+%Y-%m-%d %H:%M UTC"]))
    say("Nothing here names the server: ~ is the home folder, <account> and <host> its account and host.")
    say()
    repo = fetch_repo()
    for part in (own_checkout, lambda: compare(repo), lambda: home_helpers(repo), toolchain):
        try:
            part()
        except Exception as e:      # one part failing does not lose the others
            say("(this part stopped: {}: {})".format(type(e).__name__, e))
    with open(os.path.join(OUT, "report.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(report) + "\n")
    if repo and repo.startswith(OUT):
        shutil.rmtree(repo, ignore_errors=True)
    tidy = tidy_all()
    with zipfile.ZipFile(ZIP, "w", zipfile.ZIP_DEFLATED) as z:       # zipfile writes no owner's ids
        for folder, _, files in sorted(os.walk(OUT)):
            for name in sorted(files):
                path = os.path.join(folder, name)
                z.write(path, os.path.join("ruffle5-audit", os.path.relpath(path, OUT)))
    for line in read_text(os.path.join(OUT, "report.txt")).splitlines():
        if line.startswith("==") or line.startswith("  ") and "/: " in line and "same" in line:
            print(line)
    print()
    print(tidy("read {} if you like, then send me {} ({} KB)".format(os.path.join(OUT, "report.txt"), ZIP, os.path.getsize(ZIP) // 1000 + 1)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
