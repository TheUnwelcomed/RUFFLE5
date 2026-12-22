/* PS5_RUFFLE_WEB_HELPER_V1 — r5web.elf: Ruffle5's hand-off to the web engine, and the way back.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * A web game (a Crayon game, any page that needs WebGL 2, Web Audio and a JavaScript JIT) cannot run
 * inside Ruffle5's own process: the only engine that has those on a jailbroken PS5 is BrowserPS5 RN
 * (github.com/ramalhoboss/BrowserPS5, GPL-3.0-or-later), a title of its own (PPSA97024) whose
 * interface and network process are payloads. And a title can neither start another program nor
 * see /user, where that engine keeps its settings. So Ruffle5 (src/web.rs) writes what it wants to
 * /data/ruffle5/web/request.txt, sends this small payload to the console's payload loader (elfldr,
 * 127.0.0.1:9021 — the loader the engine itself needs at every start), waits for the answer in
 * ack.txt and closes. This payload then:
 *
 *   1. waits until Ruffle5 is gone and the system has had no app in front for 2 s, then 2 s more;
 *   2. writes down what it is about to change (restore.txt), then points the engine at the game:
 *      in its settings.txt the home page becomes the game's address and the start is "home"; the
 *      site gets "Controller as keyboard" (padkeys.txt) the first time; a user script that asks for
 *      the whole screen at the first press is put in its extensions;
 *   3. asks the system for the engine's title (sceSystemServiceLaunchApp);
 *   4. sleeps while the engine is open (its title's heartbeat, the system's running app);
 *   5. once it has been gone for a while, puts the engine's files back exactly as they were;
 *   6. asks the system for Ruffle5 again (unless another app is in front by then, or
 *      /data/ruffle5/web/no-return exists).
 *
 * Why the waits: BrowserPS5's own "Play" asked for a title while its processes were still there and
 * the console went down twice (its poc/play_after/main.c, whose pattern this follows: leave first,
 * ask from a payload once the system is quiet). Nothing here spins: it sleeps between looks.
 *
 * Everything it does goes to /data/ruffle5/web/r5web.log (the run before: r5web.log.1).
 * NOT YET RUN ON A CONSOLE (1.000.039): the file work below is tested on a PC (web/r5web_test.c);
 * the system calls are the ones play_after makes.
 *
 * Build: build-title.sh does it ($PS5_PAYLOAD_SDK/bin/prospero-clang -O1 -o r5web.elf r5web.c
 * -lSceSystemService -lSceUserService). -DR5WEB_NO_PS leaves the process list out of the log (for an
 * SDK whose headers lack it); -DR5WEB_HOST_TEST is the PC test.
 */
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/types.h>

#define R5WEB_VERSION "1"
#define ENGINE_TITLE "PPSA97024" /* BrowserPS5 RN */
#define RUFFLE_TITLE "PPSA99620" /* Ruffle5 */

/* Where things are. Variables, so the PC test can point them at a folder of its own. */
static const char *R5_DIR = "/data/ruffle5/web";                      /* Ruffle5's side */
static const char *ENGINE_HOME = "/user/homebrew/browserps5-rn";      /* release.txt, update/ */
static const char *ENGINE_DATA = "/user/homebrew/browserps5-rn/data"; /* settings.txt, ... */
static const char *ENGINE_APP = "/data/homebrew/" ENGINE_TITLE;       /* its title's folder */

/* The times, in ms. */
#define LOOK_MS 250          /* between looks */
#define QUIET_MS 2000        /* no app in front, in a row */
#define LEAVE_MS 45000       /* for Ruffle5 to be gone */
#define APPEAR_MS 60000      /* for the engine's title to be there after it was asked for */
#define SETTLE_MS 6000       /* after the engine is gone, before its files are touched */
#define VERIFY_MS 1500       /* after putting the files back: still as put? */
#define FRESH_S 120          /* a request older than this is not acted on */

/* ---------------------------------------------------------------------------------------------
 * The platform: the clock, the system's answers. PS5 bodies at the end; the PC test has its own. */
static double plat_now_ms(void);
static void plat_sleep_ms(int ms);
static int plat_big_app(void);                /* > 0: the app id of the running app */
static int plat_engine_beat(void);            /* 1: the engine's title beats; 0: not; -1: no answer */
static int plat_launch(const char *title_id); /* the system's answer (> 0: an app id) */
static void plat_notify(const char *text);
static void plat_ps(const char *why);         /* the process list, into the log */

/* ---------------------------------------------------------------------------------------------
 * The log. */
static int log_fd = -1;
static double start_ms;

__attribute__((format(printf, 1, 2))) static void say(const char *fmt, ...)
{
    char line[1400];
    va_list args;
    int n = snprintf(line, sizeof line, "%8.0f ms: ", plat_now_ms() - start_ms);
    va_start(args, fmt);
    vsnprintf(line + n, sizeof line - (size_t)n - 1, fmt, args);
    va_end(args);
    size_t len = strlen(line);
    line[len++] = '\n';
    if (log_fd >= 0 && write(log_fd, line, len) > 0)
        fsync(log_fd);
}

/* A path under one of the folders. */
static const char *in(const char *dir, const char *name)
{
    static char slots[32][1100];
    static unsigned at;
    char *out = slots[at++ % 32];
    snprintf(out, sizeof slots[0], "%s/%s", dir, name);
    return out;
}

/* ---------------------------------------------------------------------------------------------
 * Files, whole. */
static int file_exists(const char *path)
{
    struct stat st;
    return stat(path, &st) == 0;
}

/* The file, malloc'd, with a 0 after it; NULL when it is not there or over max. */
static char *read_whole(const char *path, size_t max, size_t *len)
{
    int fd = open(path, O_RDONLY);
    if (fd < 0)
        return NULL;
    struct stat st;
    if (fstat(fd, &st) || st.st_size < 0 || (size_t)st.st_size > max) {
        close(fd);
        return NULL;
    }
    size_t size = (size_t)st.st_size, got = 0;
    char *text = malloc(size + 1);
    while (text && got < size) {
        ssize_t n = read(fd, text + got, size - got);
        if (n <= 0)
            break;
        got += (size_t)n;
    }
    close(fd);
    if (!text)
        return NULL;
    text[got] = 0;
    if (len)
        *len = got;
    return text;
}

/* Through a new file renamed over it: a reader sees the old file or the new one. 0 when done. */
static int write_whole(const char *path, const char *text, size_t len)
{
    char fresh[1200];
    if ((size_t)snprintf(fresh, sizeof fresh, "%s.r5new", path) >= sizeof fresh)
        return -1;
    int fd = open(fresh, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fd < 0)
        return -1;
    size_t done = 0;
    while (done < len) {
        ssize_t n = write(fd, text + done, len - done);
        if (n <= 0)
            break;
        done += (size_t)n;
    }
    int ok = done == len && fsync(fd) == 0;
    fchmod(fd, 0666);
    ok &= close(fd) == 0;
    if (!ok || rename(fresh, path)) {
        unlink(fresh);
        return -1;
    }
    return 0;
}

static int write_text(const char *path, const char *text)
{
    return write_whole(path, text, strlen(text));
}

/* ---------------------------------------------------------------------------------------------
 * key=value text, a pair a line: the engine's settings.txt (its settings.c: a line that starts
 * with # is a note, the key is everything before the first =, nothing is trimmed), the request
 * and the list of what to put back. */

/* The value of key, at out: 1, or 0 when no line has it (the last such line counts, as the
 * engine reads them in order). */
static int kv_get(const char *text, const char *key, char *out, size_t size)
{
    size_t klen = strlen(key);
    int found = 0;
    for (const char *line = text; line && *line;) {
        const char *end = strchr(line, '\n');
        size_t len = end ? (size_t)(end - line) : strlen(line);
        if (len > klen && line[0] != '#' && !strncmp(line, key, klen) && line[klen] == '=') {
            size_t vlen = len - klen - 1;
            if (vlen && line[klen + vlen] == '\r')
                vlen--;
            if (vlen >= size)
                vlen = size - 1;
            memcpy(out, line + klen + 1, vlen);
            out[vlen] = 0;
            found = 1;
        }
        line = end ? end + 1 : NULL;
    }
    if (!found && size)
        out[0] = 0;
    return found;
}

/* The text with key set to value (in the place of its first line; any later line of that key
 * goes), or without the key when value is NULL. Every other line stays as it is. malloc'd. */
static char *kv_set(const char *text, const char *key, const char *value)
{
    size_t klen = strlen(key), tlen = strlen(text);
    char *out = malloc(tlen + klen + (value ? strlen(value) : 0) + 4);
    if (!out)
        return NULL;
    size_t n = 0;
    int put = 0;
    for (const char *line = text; *line;) {
        const char *end = strchr(line, '\n');
        size_t len = end ? (size_t)(end - line) + 1 : strlen(line);
        int is_key = len > klen && line[0] != '#' && !strncmp(line, key, klen) && line[klen] == '=';
        if (!is_key) {
            memcpy(out + n, line, len);
            n += len;
            if (!end)
                out[n++] = '\n'; /* a last line without its end gets one */
        } else if (value && !put) {
            n += (size_t)sprintf(out + n, "%s=%s\n", key, value);
            put = 1;
        }
        line += len;
    }
    if (value && !put)
        n += (size_t)sprintf(out + n, "%s=%s\n", key, value);
    out[n] = 0;
    return out;
}

/* ---------------------------------------------------------------------------------------------
 * Addresses. */

/* An address the engine's settings take as a home page (settings.c: http or https, under 1024
 * bytes, one line) and that names a host: 1. */
static int url_ok(const char *url)
{
    size_t len = strlen(url);
    size_t scheme = !strncmp(url, "https://", 8) ? 8 : !strncmp(url, "http://", 7) ? 7 : 0;
    if (!scheme || len >= 1000)
        return 0;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)url[i];
        if (c <= 0x20 || c == 0x7f || c == '"' || c == '<' || c == '>' || c == '\\')
            return 0;
    }
    const char *host = url + scheme;
    size_t hlen = strcspn(host, "/?#");
    if (!hlen || memchr(host, '@', hlen))
        return 0;
    return isalnum((unsigned char)host[0]) != 0;
}

/* The address's host, lower case, without a port: 0, or -1. */
static int url_host(const char *url, char *out, size_t size)
{
    if (!url_ok(url) || !size)
        return -1;
    const char *host = strstr(url, "://") + 3;
    size_t len = strcspn(host, "/?#:");
    if (!len || len >= size || len > 253)
        return -1;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)host[i];
        if (!isalnum(c) && c != '.' && c != '-')
            return -1;
        out[i] = (char)tolower(c);
    }
    out[len] = 0;
    return 0;
}

/* ---------------------------------------------------------------------------------------------
 * The request (src/web.rs writes it). */
typedef struct request {
    char nonce[32];
    char url[1024];
    char host[256];
    char name[128];
    int keys;       /* 0: leave the site's keys alone; 1: arrows; 2: W A S D (the engine's presets) */
    int fullscreen; /* the user script that asks for the whole screen at the first press */
    int back;       /* open Ruffle5 again afterwards */
} request_t;

/* 0, or why not (a text for the log and for Ruffle5). */
static const char *request_parse(const char *text, request_t *rq)
{
    char v[64];
    memset(rq, 0, sizeof *rq);
    if (!kv_get(text, "r5web", v, sizeof v) || strcmp(v, "1"))
        return "not a request this helper knows (r5web=1 is not in it)";
    if (!kv_get(text, "nonce", rq->nonce, sizeof rq->nonce) || !rq->nonce[0])
        return "the request has no nonce";
    for (const char *c = rq->nonce; *c; c++) {
        if (!isalnum((unsigned char)*c))
            return "the request's nonce is not letters and digits";
    }
    if (!kv_get(text, "url", rq->url, sizeof rq->url) || !url_ok(rq->url))
        return "the address is not one the web engine takes (http:// or https://, one line, under 1000 bytes)";
    if (url_host(rq->url, rq->host, sizeof rq->host))
        return "the address has no host name";
    kv_get(text, "name", rq->name, sizeof rq->name);
    for (char *c = rq->name; *c; c++) {
        if ((unsigned char)*c < 0x20)
            *c = ' ';
    }
    if (!rq->name[0])
        snprintf(rq->name, sizeof rq->name, "%.120s", rq->host);
    rq->keys = 1;
    if (kv_get(text, "keys", v, sizeof v))
        rq->keys = !strcmp(v, "wasd") ? 2 : !strcmp(v, "off") ? 0 : 1;
    rq->fullscreen = !(kv_get(text, "fullscreen", v, sizeof v) && !strcmp(v, "0"));
    rq->back = !(kv_get(text, "return", v, sizeof v) && !strcmp(v, "0"));
    return NULL;
}

/* ---------------------------------------------------------------------------------------------
 * The engine's files: what is changed for one game, and put back after it.
 *
 * restore.txt (the journal) is written BEFORE anything is changed, so a console that loses power
 * with the engine open still has its settings put back by the next hand-off. Its lines:
 *   set.<key>=<value>     the engine's settings.txt had this
 *   unset.<key>=          ... had no such line
 *   tabs=1|0              last-tabs.txt was there (kept in last-tabs.bak) or was not
 *   ext=<id>              the user script put in extensions/ (0: none)
 *   ours.home_url=<url>   what this hand-off wrote
 * After the files are back it is kept as restore.done.txt: should the engine write its settings
 * once more after that (it saves all of them at once), the next hand-off finds our address still
 * in them and takes the true values from there, not from the file. */
static const char *const SAVED_KEYS[] = {"startup", "home_kind", "home_url", "last_url", "fullscreen", "gamepad"};
#define SAVED (sizeof SAVED_KEYS / sizeof *SAVED_KEYS)
#define EXT_MARK "R5WEB-FULL-SCREEN"

/* The user script (the engine runs Greasemonkey scripts: its settings.c, ext_parse()). The engine's
 * WebKit takes a page's requestFullscreen() only right after a press, and gives the page the whole
 * screen for it (its main.cpp, view_enter_fullscreen): so the first press on the game's page asks.
 * The game may sit in a frame inside the page, where the page itself never sees the press: frames
 * of the page's own site are listened to from the top, and a frame of another site (it runs this
 * script too, and does nothing unless the page on top is the game's) tells the top one. */
static const char EXT_SOURCE[] =
    "// ==UserScript==\n"
    "// @name        Ruffle5 web games: full screen\n"
    "// @description Put here by Ruffle5 while one of its web games is open (" EXT_MARK "); taken out afterwards.\n"
    "// @version     " R5WEB_VERSION "\n"
    "// @match       *://*/*\n"
    "// @run-at      document-start\n"
    "// ==/UserScript==\n"
    "(function () {\n"
    "  'use strict';\n"
    "  var HOST = '%s';\n"
    "  if (window.__r5webFull) return;\n"
    "  window.__r5webFull = true;\n"
    "  var isTop = window.top === window;\n"
    "  function topHost() {\n"
    "    try {\n"
    "      if (isTop) return location.hostname;\n"
    "      var a = location.ancestorOrigins;\n"
    "      if (a && a.length) return new URL(a[a.length - 1]).hostname;\n"
    "      return window.top.location.hostname;\n"
    "    } catch (err) { return ''; }\n"
    "  }\n"
    "  if (topHost() !== HOST) return;\n"
    "  var done = false;\n"
    "  function full() {\n"
    "    if (done) return;\n"
    "    if (document.fullscreenElement) { done = true; return; }\n"
    "    var root = document.documentElement;\n"
    "    if (!root || typeof root.requestFullscreen !== 'function') return;\n"
    "    try {\n"
    "      var p = root.requestFullscreen();\n"
    "      if (p && p.then) p.then(function () { done = true; }, function () {});\n"
    "    } catch (err) {}\n"
    "  }\n"
    "  function press(e) {\n"
    "    if (done || !e.isTrusted) return;\n"
    "    if (isTop) { full(); return; }\n"
    "    try { window.top.postMessage({__r5web: 'press'}, '*'); } catch (err) {}\n"
    "  }\n"
    "  var TYPES = ['pointerdown', 'mousedown', 'keydown', 'touchstart'];\n"
    "  function hook(win, depth) {\n"
    "    try {\n"
    "      if (!win.__r5webHooked) {\n"
    "        win.__r5webHooked = true;\n"
    "        TYPES.forEach(function (type) { win.addEventListener(type, press, true); });\n"
    "      }\n"
    "      if (depth < 4) for (var i = 0; i < win.frames.length; i++) hook(win.frames[i], depth + 1);\n"
    "    } catch (err) {}\n"
    "  }\n"
    "  hook(window, 0);\n"
    "  if (isTop) {\n"
    "    window.addEventListener('message', function (e) {\n"
    "      if (e.data && e.data.__r5web === 'press') full();\n"
    "    });\n"
    "    var looks = 0;\n"
    "    var timer = setInterval(function () {\n"
    "      hook(window, 0);\n"
    "      if (done || ++looks > 900) clearInterval(timer);\n"
    "    }, 1000);\n"
    "  }\n"
    "})();\n";

/* The first id no script in index.tsv has ("<id>\t<on>" a line, the engine's ext_save()). */
static int ext_free_id(const char *index)
{
    int id = 1;
    for (const char *line = index; line && *line;) {
        int have = 0, on = 0;
        if (sscanf(line, "%d\t%d", &have, &on) == 2 && have >= id)
            id = have + 1;
        line = strchr(line, '\n');
        line = line ? line + 1 : NULL;
    }
    return id;
}

static int ext_count(const char *index)
{
    int count = 0;
    for (const char *line = index; line && *line;) {
        int have = 0, on = 0;
        count += sscanf(line, "%d\t%d", &have, &on) == 2 && have > 0;
        line = strchr(line, '\n');
        line = line ? line + 1 : NULL;
    }
    return count;
}

/* index.tsv without the line of id. malloc'd. */
static char *ext_without(const char *index, int id)
{
    char *out = malloc(strlen(index) + 2);
    size_t n = 0;
    for (const char *line = index; out && *line;) {
        const char *end = strchr(line, '\n');
        size_t len = end ? (size_t)(end - line) + 1 : strlen(line);
        int have = 0, on = 0;
        if (!(sscanf(line, "%d\t%d", &have, &on) == 2 && have == id)) {
            memcpy(out + n, line, len);
            n += len;
        }
        line += len;
    }
    if (out)
        out[n] = 0;
    return out;
}

static void ext_remove(int id)
{
    char name[64];
    snprintf(name, sizeof name, "extensions/%d.user.js", id);
    const char *source_path = in(ENGINE_DATA, name);
    char *source = read_whole(source_path, 256 * 1024, NULL);
    if (!source) {
        say("extension %d: its script is not there (taken out by hand?)", id);
    } else if (!strstr(source, EXT_MARK)) {
        say("extension %d is not Ruffle5's script any more: left alone", id);
        free(source);
        return;
    } else {
        unlink(source_path);
    }
    free(source);
    const char *index_path = in(ENGINE_DATA, "extensions/index.tsv");
    char *index = read_whole(index_path, 64 * 1024, NULL);
    if (index) {
        char *fresh = ext_without(index, id);
        if (fresh && strcmp(fresh, index)) {
            int err = write_text(index_path, fresh);
            say("extension %d taken out of the engine's list%s", id, err ? " (FAILED to write the list)" : "");
        }
        free(fresh);
        free(index);
    }
}

/* "Controller as keyboard" for the site, the first time Ruffle5 opens it (and again only when the
 * link asks for other keys): the engine keeps "<host> <1|2>" lines in padkeys.txt (its main.cpp,
 * padkeys_load()), at most 64, and its own menu changes or removes them, which is then left alone. */
static void padkeys_first_time(const request_t *rq)
{
    char line[300], had[16];
    if (!rq->keys)
        return;
    const char *mine_path = in(R5_DIR, "padkeys-set.txt");
    char *mine = read_whole(mine_path, 64 * 1024, NULL);
    snprintf(line, sizeof line, "%d", rq->keys);
    if (mine && kv_get(mine, rq->host, had, sizeof had) && !strcmp(had, line)) {
        free(mine);
        return; /* given before: what the user made of it since stays */
    }
    const char *path = in(ENGINE_DATA, "padkeys.txt");
    char *text = read_whole(path, 64 * 1024, NULL);
    const char *old = text ? text : "";
    char *fresh = malloc(strlen(old) + sizeof line + 2);
    size_t n = 0;
    int lines = 0;
    for (const char *l = old; fresh && *l;) {
        const char *end = strchr(l, '\n');
        size_t len = end ? (size_t)(end - l) + 1 : strlen(l);
        char host[128];
        int preset = 0;
        if (!(sscanf(l, "%127s %d", host, &preset) == 2 && !strcmp(host, rq->host))) {
            memcpy(fresh + n, l, len);
            n += len;
            if (!end)
                fresh[n++] = '\n';
            lines++;
        }
        l += len;
    }
    if (fresh && lines < 64 && strlen(rq->host) < 128) {
        n += (size_t)sprintf(fresh + n, "%s %d\n", rq->host, rq->keys);
        int err = write_whole(path, fresh, n);
        say("controller as keyboard: %s gets the %s%s", rq->host, rq->keys == 2 ? "W A S D keys" : "arrow keys",
            err ? " (FAILED to write padkeys.txt)" : " (the touch pad's click gives the controller to the game)");
        char *noted = kv_set(mine ? mine : "", rq->host, line);
        if (noted && !err)
            write_text(mine_path, noted);
        free(noted);
    } else {
        say("controller as keyboard: not set for %s (the engine's list is full)", rq->host);
    }
    free(fresh);
    free(text);
    free(mine);
}

/* The journal's line for one settings key, as the engine's file has it now. */
static void journal_key(char **journal, const char *settings, const char *done, const char *ours, const char *key)
{
    char value[2100], line[2200], now[2100];
    int have = kv_get(settings, key, value, sizeof value);
    /* Our own address still in the engine's settings, as the home page a start goes to (it wrote
     * its settings once more after the last hand-off had put them back): what was there before
     * that is in restore.done.txt. */
    char kind[16], startup[16];
    if (done && ours[0] && kv_get(settings, "home_url", now, sizeof now) && !strcmp(now, ours)
        && kv_get(settings, "home_kind", kind, sizeof kind) && !strcmp(kind, "url")
        && kv_get(settings, "startup", startup, sizeof startup) && !strcmp(startup, "home")) {
        snprintf(line, sizeof line, "set.%s", key);
        have = kv_get(done, line, value, sizeof value);
    }
    snprintf(line, sizeof line, "%s.%s", have ? "set" : "unset", key);
    char *next = kv_set(*journal, line, have ? value : "");
    if (next) {
        free(*journal);
        *journal = next;
    }
}

/* Points the engine at the game. 0, or -1 with nothing of the engine's changed. */
static int engine_prepare(const request_t *rq)
{
    mkdir(ENGINE_DATA, 0777);
    const char *settings_path = in(ENGINE_DATA, "settings.txt");
    char *settings = read_whole(settings_path, 256 * 1024, NULL);
    if (!settings && file_exists(settings_path)) {
        say("the engine's settings.txt cannot be read (or is over 256 KB): nothing changed");
        return -1;
    }
    const char *had = settings ? settings : "";
    char *done = read_whole(in(R5_DIR, "restore.done.txt"), 64 * 1024, NULL);
    char ours[1024] = "";
    if (done)
        kv_get(done, "ours.home_url", ours, sizeof ours);

    /* 1. what to put back, written first */
    char *journal = strdup("r5web_journal=" R5WEB_VERSION "\n");
    if (!journal)
        return -1;
    for (size_t i = 0; i < SAVED; i++)
        journal_key(&journal, had, done, ours, SAVED_KEYS[i]);
    free(done);
    char v[32];
    const char *tabs_path = in(ENGINE_DATA, "last-tabs.txt");
    size_t tabs_len = 0;
    char *tabs = read_whole(tabs_path, 1024 * 1024, &tabs_len);
    int ext_id = 0;
    char *index = NULL;
    if (rq->fullscreen) {
        index = read_whole(in(ENGINE_DATA, "extensions/index.tsv"), 64 * 1024, NULL);
        if (ext_count(index ? index : "") < 60)
            ext_id = ext_free_id(index ? index : "");
        else
            say("the engine has 60 extensions or more: the full screen script is not added");
    }
    char *j2 = kv_set(journal, "tabs", tabs ? "1" : "0");
    snprintf(v, sizeof v, "%d", ext_id);
    char *j3 = j2 ? kv_set(j2, "ext", v) : NULL;
    char *j4 = j3 ? kv_set(j3, "ours.home_url", rq->url) : NULL;
    free(journal);
    free(j2);
    free(j3);
    int err = !j4;
    if (!err && tabs)
        err = write_whole(in(R5_DIR, "last-tabs.bak"), tabs, tabs_len);
    if (!err)
        err = write_text(in(R5_DIR, "restore.txt"), j4);
    free(j4);
    free(tabs);
    if (err) {
        say("what to put back could not be written to %s: nothing of the engine's changed", R5_DIR);
        unlink(in(R5_DIR, "restore.txt"));
        free(settings);
        free(index);
        return -1;
    }

    /* 2. the settings: the game is the home page, and the start goes to the home page */
    static const char *const SET[][2] = {
        {"startup", "home"}, {"home_kind", "url"}, {"home_url", NULL}, {"fullscreen", "1"}, {"gamepad", "1"},
    };
    char *text = strdup(had);
    for (size_t i = 0; text && i < sizeof SET / sizeof *SET; i++) {
        char *next = kv_set(text, SET[i][0], SET[i][1] ? SET[i][1] : rq->url);
        free(text);
        text = next;
    }
    free(settings);
    if (!text || write_text(settings_path, text)) {
        say("the engine's settings.txt could not be written: nothing else changed");
        free(text);
        free(index);
        return -1; /* the caller puts back (restore.txt is there) */
    }
    free(text);
    say("the engine's settings: startup=home, home_kind=url, home_url=%s (what was there: restore.txt)", rq->url);

    /* 3. the site's keys, the first time */
    padkeys_first_time(rq);

    /* 4. the full screen script */
    if (ext_id > 0) {
        char name[64], *source = malloc(sizeof EXT_SOURCE + sizeof rq->host);
        mkdir(in(ENGINE_DATA, "extensions"), 0777);
        snprintf(name, sizeof name, "extensions/%d.user.js", ext_id);
        const char *old = index ? index : "";
        size_t olen = strlen(old);
        char *fresh = malloc(olen + 40);
        if (source && fresh) {
            sprintf(source, EXT_SOURCE, rq->host);
            sprintf(fresh, "%s%s%d\t1\n", old, olen && old[olen - 1] != '\n' ? "\n" : "", ext_id);
            int bad = write_text(in(ENGINE_DATA, name), source) || write_text(in(ENGINE_DATA, "extensions/index.tsv"), fresh);
            say("full screen: user script %d for %s%s", ext_id, rq->host, bad ? " FAILED to write" : " (the first press on the page asks for the whole screen)");
        }
        free(source);
        free(fresh);
    }
    free(index);
    return 0;
}

/* Puts the engine's files back from restore.txt. 1 when there was something to put back. */
static int engine_restore(const char *why)
{
    const char *journal_path = in(R5_DIR, "restore.txt");
    char *journal = read_whole(journal_path, 64 * 1024, NULL);
    if (!journal)
        return 0;
    say("putting the engine's files back (%s)", why);
    const char *settings_path = in(ENGINE_DATA, "settings.txt");
    char *text = read_whole(settings_path, 256 * 1024, NULL);
    if (text) {
        char key[64], value[2100];
        for (size_t i = 0; text && i < SAVED; i++) {
            char *next;
            snprintf(key, sizeof key, "set.%s", SAVED_KEYS[i]);
            if (kv_get(journal, key, value, sizeof value)) {
                next = kv_set(text, SAVED_KEYS[i], value);
            } else {
                next = kv_set(text, SAVED_KEYS[i], NULL);
            }
            free(text);
            text = next;
        }
        int err = !text || write_text(settings_path, text);
        say("the engine's settings.txt: %s", err ? "FAILED to write (restore.txt is kept for the next time)" : "as before");
        free(text);
        if (err) {
            free(journal);
            return 1;
        }
    } else {
        say("the engine has no settings.txt now: nothing to put back in it");
    }
    char v[32];
    const char *bak = in(R5_DIR, "last-tabs.bak");
    const char *tabs_path = in(ENGINE_DATA, "last-tabs.txt");
    if (kv_get(journal, "tabs", v, sizeof v) && !strcmp(v, "1")) {
        size_t len = 0;
        char *tabs = read_whole(bak, 1024 * 1024, &len);
        if (tabs && !write_whole(tabs_path, tabs, len))
            say("the engine's tabs of the last time: as before");
        free(tabs);
    } else {
        unlink(tabs_path); /* it had none: the game's page is not one of "the tabs of the last time" */
        unlink(in(ENGINE_DATA, "last-tabs.open"));
    }
    unlink(bak);
    if (kv_get(journal, "ext", v, sizeof v) && atoi(v) > 0)
        ext_remove(atoi(v));
    free(journal);
    rename(journal_path, in(R5_DIR, "restore.done.txt"));
    return 1;
}

/* 1 when the keys restore.done.txt names are in the engine's settings as it says (the engine wrote
 * nothing over them since). */
static int engine_as_restored(void)
{
    char *done = read_whole(in(R5_DIR, "restore.done.txt"), 64 * 1024, NULL);
    char *text = read_whole(in(ENGINE_DATA, "settings.txt"), 256 * 1024, NULL);
    int same = 1;
    for (size_t i = 0; done && text && i < SAVED; i++) {
        char key[64], want[2100], have[2100];
        snprintf(key, sizeof key, "set.%s", SAVED_KEYS[i]);
        int wanted = kv_get(done, key, want, sizeof want);
        int there = kv_get(text, SAVED_KEYS[i], have, sizeof have);
        same &= wanted == there && (!wanted || !strcmp(want, have));
    }
    free(done);
    free(text);
    return same;
}

/* ---------------------------------------------------------------------------------------------
 * The answer to Ruffle5 (it waits for it before it closes), and the turn-taking. */
static void ack_write(const char *nonce, const char *why_not)
{
    char text[900];
    snprintf(text, sizeof text, "nonce=%s\nok=%d\nwhy=%s\n", nonce, why_not ? 0 : 1, why_not ? why_not : "");
    write_text(in(R5_DIR, "ack.txt"), text);
}

/* One helper at a time: r5web.pid names the one at work. A helper that is still watching when a
 * newer request appears stops by itself (newer_request()): Ruffle5 is open again, so the engine
 * is not. */
static int lock_take(void)
{
    const char *path = in(R5_DIR, "r5web.pid");
    for (int waited = 0;; waited += LOOK_MS) {
        char *text = read_whole(path, 64, NULL);
        int pid = text ? atoi(text) : 0;
        free(text);
        if (pid <= 1 || pid == (int)getpid() || (kill(pid, 0) && errno != EPERM))
            break;
        if (waited >= 8000) {
            say("helper %d is still at work after 8 s: carrying on beside it", pid);
            break;
        }
        plat_sleep_ms(LOOK_MS);
    }
    char mine[32];
    snprintf(mine, sizeof mine, "%d\n", (int)getpid());
    return write_text(path, mine);
}

static void lock_drop(void)
{
    const char *path = in(R5_DIR, "r5web.pid");
    char *text = read_whole(path, 64, NULL);
    if (text && atoi(text) == (int)getpid())
        unlink(path);
    free(text);
}

static int newer_request(void)
{
    return file_exists(in(R5_DIR, "request.txt"));
}

/* ---------------------------------------------------------------------------------------------
 * The waits. */

/* Until the system has had no app in front (and the engine's title no heartbeat) for QUIET_MS in a
 * row: 1. 0 when limit_ms passed first, -1 when a newer request came. */
static int wait_quiet(int limit_ms)
{
    const double from = plat_now_ms();
    double quiet = 0;
    for (;;) {
        const double now = plat_now_ms();
        if (plat_big_app() > 0 || plat_engine_beat() > 0) {
            quiet = 0;
        } else if (!quiet) {
            quiet = now;
        } else if (now - quiet >= QUIET_MS) {
            return 1;
        }
        if (now - from >= limit_ms)
            return 0;
        plat_sleep_ms(LOOK_MS);
    }
}

/* Asks for a title once the system is quiet. 1 when the system took it. */
static int open_title(const char *title_id)
{
    int err = plat_launch(title_id);
    say("sceSystemServiceLaunchApp(%s) = 0x%x", title_id, (unsigned)err);
    return err > 0;
}

/* Ruffle5 again, unless something else is in front or the user does not want it. */
static void back_to_ruffle5(const request_t *rq, const char *said)
{
    if (said)
        plat_notify(said);
    if (!rq->back || file_exists(in(R5_DIR, "no-return"))) {
        say("not opening Ruffle5 again: %s", rq->back ? "no-return is there" : "the request said return=0");
        return;
    }
    if (wait_quiet(8000) != 1) {
        say("an app is in front: Ruffle5 is not opened over it");
        return;
    }
    if (!open_title(RUFFLE_TITLE))
        plat_notify("Ruffle5: could not open Ruffle5 again. Start it from the home screen.");
}

/* ---------------------------------------------------------------------------------------------
 * All of it. */
static int r5web_run(void)
{
    signal(SIGPIPE, SIG_IGN); /* the loader's connection, this payload's stdout, closes with Ruffle5 */
    mkdir(R5_DIR, 0777);
    start_ms = plat_now_ms();
    rename(in(R5_DIR, "r5web.log"), in(R5_DIR, "r5web.log.1"));
    log_fd = open(in(R5_DIR, "r5web.log"), O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (log_fd >= 0)
        fchmod(log_fd, 0666);
    say("r5web " R5WEB_VERSION " (PS5_RUFFLE_WEB_HELPER_V1), pid %d", (int)getpid());
    lock_take();

    /* ---- the request, and what can be told before Ruffle5 closes ---- */
    request_t rq;
    const char *request_path = in(R5_DIR, "request.txt");
    struct stat st;
    char *text = read_whole(request_path, 16 * 1024, NULL);
    const time_t now = time(NULL);
    const int fresh = text && !stat(request_path, &st) && now - st.st_mtime < FRESH_S && st.st_mtime - now < 10;
    unlink(request_path); /* used once */
    if (!text || !fresh) {
        say("%s: nothing asked for", text ? "the request is old" : "no request.txt");
        free(text);
        if (engine_restore("left from a hand-off that did not finish"))
            say("(that was all)");
        lock_drop();
        return 1;
    }
    const char *why = request_parse(text, &rq);
    free(text);
    if (why) {
        say("request refused: %s", why);
        if (rq.nonce[0])
            ack_write(rq.nonce, why);
        lock_drop();
        return 1;
    }
    say("asked for: \"%s\" at %s (keys %d, full screen %d, back %d)", rq.name, rq.url, rq.keys, rq.fullscreen, rq.back);
    engine_restore("left from a hand-off that did not finish");
    if (!file_exists(in(ENGINE_APP, "eboot.bin")) || !file_exists(in(ENGINE_HOME, "release.txt"))) {
        why = "BrowserPS5 RN is not installed (PPSA97024). Web games play in it: github.com/ramalhoboss/BrowserPS5";
    } else if (file_exists(in(ENGINE_HOME, "update/ready.txt"))) {
        why = "BrowserPS5 RN has an update waiting. Open it once from the home screen, then start the web game again";
    }
    if (why) {
        say("not handed over: %s", why);
        ack_write(rq.nonce, why);
        lock_drop();
        return 1;
    }
    char *release = read_whole(in(ENGINE_HOME, "release.txt"), 4096, NULL);
    if (release)
        release[strcspn(release, "\r\n")] = 0;
    say("the engine: BrowserPS5 RN %s; app in front now: 0x%x; its title's heartbeat: %d", release ? release : "?",
        (unsigned)plat_big_app(), plat_engine_beat());
    free(release);
    ack_write(rq.nonce, NULL);

    /* ---- 1. Ruffle5 leaves ---- */
    if (wait_quiet(LEAVE_MS) != 1) {
        say("an app is still in front after %d s (Ruffle5 did not close?): nothing changed, nothing opened", LEAVE_MS / 1000);
        lock_drop();
        return 1;
    }
    say("no app in front for %d ms", QUIET_MS);
    plat_sleep_ms(2000);
    if (plat_big_app() > 0) {
        say("an app is in front now (the user's own?): nothing changed, nothing opened");
        lock_drop();
        return 0;
    }
    plat_ps("before the engine");

    /* ---- 2. the engine's files ---- */
    if (engine_prepare(&rq)) {
        engine_restore("the engine could not be pointed at the game");
        back_to_ruffle5(&rq, "Ruffle5: could not set the web engine up for this game (see /data/ruffle5/web/r5web.log)");
        lock_drop();
        return 1;
    }

    /* ---- 3. the engine ---- */
    char said[300];
    snprintf(said, sizeof said, "Ruffle5: opening %.120s in the web engine. Touch pad click: controller to the game", rq.name);
    plat_notify(said);
    const int took = open_title(ENGINE_TITLE);
    int engine_app = 0, seen = 0;
    for (double from = plat_now_ms(); plat_now_ms() - from < APPEAR_MS; plat_sleep_ms(LOOK_MS)) {
        const int app = plat_big_app(), beat = plat_engine_beat();
        if (app > 0 || beat > 0) {
            engine_app = app > 0 ? app : 0;
            seen = 1;
            say("the engine is there: app 0x%x, heartbeat %d, %.0f ms after it was asked for", (unsigned)app, beat, plat_now_ms() - from);
            break;
        }
    }
    if (!seen && took) {
        /* The system said yes, and neither its running app nor the engine's heartbeat shows it:
         * on this console the helper cannot tell whether the engine is open. So it must not put
         * the engine's files back under it, nor open Ruffle5 over it. restore.txt stays: the next
         * start of Ruffle5 sends the helper again, which puts things back then. */
        say("the system took the request, but for %d s neither an app id nor the engine's heartbeat was seen: the engine may be open all the same. "
            "Its settings are left as they are until Ruffle5 is started again; Ruffle5 is not opened by the helper", APPEAR_MS / 1000);
        lock_drop();
        return 1;
    }
    if (!seen) {
        say("the engine did not come up in %d s (the system refused the request)", APPEAR_MS / 1000);
        engine_restore("the engine did not start");
        back_to_ruffle5(&rq, "Ruffle5: the web engine (BrowserPS5 RN) did not start. Is the payload loader on port 9021 and ShadowMountPlus running?");
        lock_drop();
        return 1;
    }

    /* ---- 4. while it is open ---- */
    int other_app = 0, newer = 0, logged_ps = 0, back = 0;
    const double up = plat_now_ms();
    for (;;) {
        double gone = 0, other = 0;
        for (;;) {
            plat_sleep_ms(2 * LOOK_MS);
            const double t = plat_now_ms();
            const int app = plat_big_app(), beat = plat_engine_beat();
            if (!logged_ps && t - up > 15000) {
                plat_ps("with the engine open");
                logged_ps = 1;
            }
            if (newer_request()) {
                newer = 1;
                say("a newer request is there: Ruffle5 is open again, this watch ends");
                break;
            }
            if (beat > 0 && app > 0 && !engine_app)
                engine_app = app; /* the engine's app id, once its title beats */
            if (beat > 0 || (app > 0 && (!engine_app || app == engine_app))) {
                gone = other = 0; /* open (a title behind the home screen does not beat, but is the app) */
                if (!engine_app && app > 0)
                    engine_app = app;
            } else if (app > 0) { /* another app: the system closed the engine for it */
                gone = 0;
                if (!other) {
                    other = t;
                } else if (t - other >= 3000) {
                    other_app = 1;
                    say("another app is in front (0x%x, the engine was 0x%x): the engine is closed", (unsigned)app, (unsigned)engine_app);
                    break;
                }
            } else if (!gone) {
                gone = t;
            } else if (t - gone >= QUIET_MS) {
                say("the engine is gone (no app, no heartbeat for %d ms) after %.0f s", QUIET_MS, (t - up) / 1000);
                break;
            }
        }

        /* ---- 5. its files back, once its own processes have had time to write and end ---- */
        if (!newer) {
            for (int waited = 0; waited < SETTLE_MS && !newer_request(); waited += LOOK_MS)
                plat_sleep_ms(LOOK_MS);
            newer = newer_request(); /* Ruffle5 was opened by hand meanwhile, and asks again */
        }
        /* Not gone after all (the system's answers had only paused): nothing of its files is
         * touched while it is open, and Ruffle5 is not opened over it. */
        const int app = plat_big_app();
        if (!newer && !other_app && (plat_engine_beat() > 0 || (app > 0 && app == engine_app))) {
            say("the engine is there again (app 0x%x): it had only been quiet; watching on", (unsigned)app);
            continue;
        }
        back = !newer && !other_app && rq.back && !file_exists(in(R5_DIR, "no-return"));
        if (back)
            plat_notify("Ruffle5: back in a few seconds");
        break;
    }
    plat_ps("after the engine");
    engine_restore("the game is over");
    plat_sleep_ms(VERIFY_MS);
    if (!engine_as_restored()) {
        say("the engine wrote its settings once more: putting them back again");
        rename(in(R5_DIR, "restore.done.txt"), in(R5_DIR, "restore.txt"));
        engine_restore("again");
    }

    /* ---- 6. Ruffle5 again ---- */
    if (newer || other_app) {
        say("done (Ruffle5 is not opened: %s)", newer ? "it is open" : "another app is in front");
    } else {
        back_to_ruffle5(&rq, NULL);
        say("done");
    }
    lock_drop();
    return 0;
}

#ifndef R5WEB_HOST_TEST
/* ---------------------------------------------------------------------------------------------
 * The PS5. */
#include <sys/mman.h>

typedef struct app_launch_ctx {
    uint32_t structsize;
    uint32_t user_id;
    uint32_t app_opt;
    uint64_t crash_report;
    uint32_t check_flag;
} app_launch_ctx_t;

int sceUserServiceInitialize(void *);
int sceUserServiceGetForegroundUser(uint32_t *user_id);
int sceSystemServiceGetAppIdOfRunningBigApp(void);
int sceSystemServiceLaunchApp(const char *title_id, char **argv, app_launch_ctx_t *ctx);

typedef struct notify_request {
    char useless1[45];
    char message[3075];
} notify_request_t;
int sceKernelSendNotificationRequest(int, notify_request_t *, size_t, int);

static double plat_now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1000000.0;
}

static void plat_sleep_ms(int ms)
{
    struct timespec ts = {ms / 1000, (long)(ms % 1000) * 1000000L};
    nanosleep(&ts, NULL);
}

static int plat_big_app(void)
{
    return sceSystemServiceGetAppIdOfRunningBigApp();
}

/* The engine's title writes a heartbeat about every 0.1 s into shared memory (BrowserPS5's
 * poc/browser/title/link.h: LINK_TITLE_SHM "/bps5title", magic "BPS5" first, the CLOCK_MONOTONIC
 * time in ms at byte 16; fresh under 3 s). Read as its own play_after does. A layout this does not
 * know answers -1, and the system's running app alone decides. */
static int plat_engine_beat(void)
{
    int fd = shm_open("/bps5title", O_RDONLY, 0);
    if (fd < 0)
        return -1;
    void *memory = mmap(0, 4096, PROT_READ, MAP_SHARED, fd, 0);
    close(fd);
    if (memory == MAP_FAILED)
        return -1;
    uint32_t magic;
    uint64_t beat;
    memcpy(&magic, memory, sizeof magic);
    memcpy(&beat, (const char *)memory + 16, sizeof beat);
    munmap(memory, 4096);
    if (magic != 0x42505335u)
        return -1;
    const double age = plat_now_ms() - (double)beat;
    return age >= 0 && age < 3000;
}

static int plat_launch(const char *title_id)
{
    app_launch_ctx_t ctx;
    memset(&ctx, 0, sizeof ctx);
    sceUserServiceInitialize(0);
    int err = sceUserServiceGetForegroundUser(&ctx.user_id);
    if (err) {
        say("sceUserServiceGetForegroundUser = 0x%x: %s not asked for", (unsigned)err, title_id);
        return err < 0 ? err : -1;
    }
    ctx.structsize = sizeof ctx;
    say("asking the system for %s (user 0x%x)", title_id, ctx.user_id);
    return sceSystemServiceLaunchApp(title_id, 0, &ctx);
}

static void plat_notify(const char *text)
{
    notify_request_t req;
    memset(&req, 0, sizeof req);
    strncpy(req.message, text, sizeof req.message - 1);
    sceKernelSendNotificationRequest(0, &req, sizeof req, 0);
    say("on the screen: %s", text);
}

#ifndef R5WEB_NO_PS
/* The process list (the SDK's samples/ps), for the first runs on a console: which processes the
 * engine has, by name and title, so a later build can wait for exactly those. */
#include <sys/proc.h>
#include <sys/user.h>
#include <sys/sysctl.h>

typedef struct app_info {
    uint32_t app_id;
    uint64_t unknown1;
    uint32_t app_type;
    char title_id[10];
    char unknown2[0x3c];
} app_info_t;
int sceKernelGetAppInfo(pid_t pid, app_info_t *info);

static void plat_ps(const char *why)
{
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PROC, 0};
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0))
        return;
    size += 64 * 1024; /* room for those that start meanwhile */
    char *buf = malloc(size);
    if (!buf || sysctl(mib, 4, buf, &size, NULL, 0)) {
        free(buf);
        return;
    }
    say("processes %s:", why);
    for (char *p = buf; p + sizeof(int) <= buf + size;) {
        struct kinfo_proc *ki = (struct kinfo_proc *)p;
        if (ki->ki_structsize <= 0)
            break;
        p += ki->ki_structsize;
        app_info_t info;
        memset(&info, 0, sizeof info);
        if (sceKernelGetAppInfo(ki->ki_pid, &info))
            memset(&info, 0, sizeof info);
        info.title_id[sizeof info.title_id - 1] = 0;
        /* the system's own (no title, low pids) are left out: the list is for apps and payloads */
        if (info.title_id[0] || ki->ki_pid >= 80)
            say("  pid %d parent %d app 0x%x title %s: %s", (int)ki->ki_pid, (int)ki->ki_ppid, info.app_id,
                info.title_id[0] ? info.title_id : "-", ki->ki_comm);
    }
    free(buf);
}
#else
static void plat_ps(const char *why)
{
    (void)why;
}
#endif

int main(void)
{
    return r5web_run();
}
#endif /* !R5WEB_HOST_TEST */
