/* PS5_RUFFLE_SHELL_V9 — the C shell of the Ruffle PS5 title.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Small on purpose: it does the few things that must happen from the title executable itself,
 * then hands control to Rust.
 *   1. ps5_fp_ieee(): a title starts with flush-to-zero/denormals-are-zero on (MXCSR 0x9fe0); the
 *      platform layer resets the IEEE state every other system starts in (ps5platform/fp.h).
 *      Threads inherit it through the platform's pthread_create wrap.
 *   2. sceAgcInit(8) from here, before any Vulkan. RADV's PS5 winsys calls it again from the
 *      archive; a second call is tolerated (PS5_Vulkan docs/M5_PHASE_B.md). Logged, not fatal.
 *   3. sceSystemServiceHideSplashScreen(): the system's splash sits over the frame the title is
 *      about to present into (PS5_RetroArch src/display.cpp, PS5_Vulkan src/demo_renderer.cpp).
 *   4. Expose the RADV archive's ICD entry (vk_icdGetInstanceProcAddr) to Rust, which builds ash's
 *      Entry from it (src/gpu.rs). PS5_RetroArch resolves the whole API through this symbol.
 *   5. A toast and a /data/ruffle5/ruffle.log for progress, since a title has no stdout anyone sees.
 * V4: Ruffle5's own data folder, /data/ruffle5 (the other Flash player for the PS5 uses /data/ruffle:
 * the two no longer overwrite each other's log), the "Custom Mappings" folder beside games/, and the
 * console's local hour (badges).
 * V5 (1.000.022): the USB keyboard and mouse system modules load first thing in main(), before the
 * title opens /data or touches the GPU (shell/hid.c V2), and their answers are logged.
 * V6 (1.000.027): ps5_net_init(), sceNetInit once, for the Online tab's first socket.
 * V7 (1.000.029): evo_boot_log() — the console resolver's own log (the kit's evo_dns.c, which
 * answers the title's name lookups) goes into ruffle.log as "dns: ..." lines, in place of the kit's
 * shell/boot_log.c (a folder of the kit's hello app, which this title does not have).
 * V8 (1.000.032): ruffle.log keeps the runs before this one. Each run is added after a line with the
 * console's date and time; past 1 MB the file is cut to its last 512 KB at a line start. Until now
 * every start emptied it, so a game that hung, then a restart, left nothing of the hang.
 * V9 (1.000.040): the way out. The system showed its error for the game each time the title was
 * closed with Circle held. What the title did there: it returned from main(), and the runtime's
 * exit() ran the static destructors while RADV's, the sound's and the workers' threads were still
 * at work (the likeliest cause; the console's own record of the crash was not seen). Now the
 * system is asked to end the title (ps5_exit_to_home: sceSystemServiceLoadExec("exit", NULL)), and
 * the title waits to be ended from outside. It is the call BrowserPS5's title ends with (its
 * poc/browser/title/title.cpp: "Returning from main() ran exit(), and ... a destructor crashed
 * there"; with LoadExec "the app left with the front free"), and what PS4 homebrew does. The Rust
 * side asks while everything is still open (src/lib.rs, leave()), as when the title is closed from
 * the home screen; main() asks too, for the ends that come back here (a start that failed).
 */
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

/* ---- platform layer (libps5platform.a, the SDK fork PS5_Vulkan builds against) ---- */
void ps5_fp_ieee(void);

/* ---- system modules ---- */
int32_t sceAgcInit(uint32_t version);
int sceSystemServiceHideSplashScreen(void);

/* ---- the RADV archive's ICD entry (linked whole by build-title.sh) ---- */
void *vk_icdGetInstanceProcAddr(void *instance, const char *name);
const void *ps5_vk_get_instance_proc_addr(void)
{
    return (const void *)vk_icdGetInstanceProcAddr;
}

/* ---- a toast on the TV ---- */
typedef struct notify_request { char useless1[45]; char message[3075]; } notify_request_t;
int sceKernelSendNotificationRequest(int, notify_request_t *, size_t, int);
void ps5_notify(const char *msg)
{
    notify_request_t req;
    memset(&req, 0, sizeof req);
    strncpy(req.message, msg, sizeof req.message - 1);
    sceKernelSendNotificationRequest(0, &req, sizeof req, 0);
}

/* ---- a log in the title's data folder (FTP: /data/ruffle5/ruffle.log) ---- */
#define DATA_DIR "/data/ruffle5"
#define LOG_PATH DATA_DIR "/ruffle.log"
/* V8: the runs before this one are kept; past LOG_MAX bytes the file is cut to its last LOG_KEEP. */
#define LOG_MAX (1024L * 1024L)
#define LOG_KEEP (512L * 1024L)
/* Where the menu looks for games, and where every controls mapping lives: the title's own folder
 * (PPSA99620 is sce_sys/param.json's titleId; build-title.sh checks the two agree). */
#define GAMES_DIR "/data/homebrew/PPSA99620/games"
#define MAPPINGS_DIR "/data/homebrew/PPSA99620/Custom Mappings"
static FILE *g_log;

/* The log's size, or -1 (stdio only: fseek/ftell). */
static long log_size(void)
{
    FILE *f = fopen(LOG_PATH, "rb");
    if (!f)
        return -1;
    long size = -1;
    if (fseek(f, 0, SEEK_END) == 0)
        size = ftell(f);
    fclose(f);
    return size;
}

/* Past LOG_MAX: keep the last LOG_KEEP bytes from the first whole line in them (written beside,
 * then renamed over). Returns how many bytes were dropped (0: nothing done). */
static long trim_log(void)
{
    const long size = log_size();
    if (size <= LOG_MAX)
        return 0;
    FILE *in = fopen(LOG_PATH, "rb");
    if (!in)
        return 0;
    static char keep[LOG_KEEP];
    long got = 0;
    if (fseek(in, size - LOG_KEEP, SEEK_SET) == 0)
        got = (long)fread(keep, 1, sizeof keep, in);
    fclose(in);
    long start = 0;
    while (start < got && keep[start] != '\n')
        start++;
    if (start < got)
        start++;
    FILE *out = fopen(DATA_DIR "/ruffle.log.tmp", "wb");
    if (!out)
        return 0;
    fprintf(out, "(older runs cut: the log keeps about its last %ld KB)\n", LOG_KEEP / 1024);
    fwrite(keep + start, 1, (size_t)(got - start), out);
    fclose(out);
    if (rename(DATA_DIR "/ruffle.log.tmp", LOG_PATH) != 0)
        return 0;
    return size - (got - start);
}

/* The console's date and time, "2026-10-25 11:30:00" (or "time unknown"). */
static void local_time_text(char *out, size_t size)
{
    time_t now = time(NULL);
    struct tm tm;
    if (now == (time_t)-1 || !localtime_r(&now, &tm)) {
        snprintf(out, size, "time unknown");
        return;
    }
    snprintf(out, size, "%04d-%02d-%02d %02d:%02d:%02d", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
             tm.tm_hour, tm.tm_min, tm.tm_sec);
}

void ps5_log(const char *msg)
{
    if (g_log) { fprintf(g_log, "%s\n", msg); fflush(g_log); }
    fprintf(stderr, "%s\n", msg);
}

/* The console resolver (evo_dns.c: getaddrinfo over sceNetResolver*) logs every lookup it makes,
 * what it answered and how long it took, through this (a weak reference there). */
void evo_boot_log(const char *fmt, ...)
{
    char line[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    ps5_log(line);
}

/* The console's local hour, 0-23 (-1 if the clock cannot be read). */
int ps5_local_hour(void)
{
    time_t now = time(NULL);
    struct tm tm;
    if (now == (time_t)-1 || !localtime_r(&now, &tm))
        return -1;
    return tm.tm_hour;
}

/* The network library, before the first socket: a title's BSD sockets answer EACCES until the
 * process has done sceNetInit (measured, see the repository README). The Online tab (src/online.rs)
 * calls this when it starts; once. -1000: the import is not bound on this console. */
int sceNetInit(void);
int ps5_import_missing(const char *name);
int ps5_net_init(void)
{
    static int done = 0, rc = 0;
    if (!done) {
        int (*volatile f)(void) = sceNetInit;
        rc = (!f || ps5_import_missing("sceNetInit")) ? -1000 : f();
        done = 1;
    }
    return rc;
}

/* USB keyboard and mouse system modules (shell/hid.c). */
void ps5_hid_preload(void);
int32_t ps5_hid_sysmodule_rc(int which);

/* V9: asks the system to end the title and come back to the home screen. The system's answer, or
 * -1000 when the console (or the SDK the title was linked with) does not have the call; the caller
 * then waits: the process is ended from outside. Weak, as shell/hid.c's optional import is: with an
 * SDK whose libSceSystemService stub lacked it the link still succeeds and this answers -1000. */
__attribute__((weak)) int sceSystemServiceLoadExec(const char *path, char *const argv[]);
static int g_exit_asked;
int ps5_exit_to_home(void)
{
    int (*volatile f)(const char *, char *const[]) = sceSystemServiceLoadExec;
    if (!f || ps5_import_missing("sceSystemServiceLoadExec"))
        return -1000;
    g_exit_asked = 1;
    if (g_log)
        fflush(g_log);
    return f("exit", NULL);
}

/* Rust entry (src/lib.rs). */
int ruffle_ps5_main(const char *data_dir, const char *games_dir, const char *mappings_dir);

int main(int argc, char **argv)
{
    (void)argc; (void)argv;
    ps5_fp_ieee();
    /* before /data and the GPU: see shell/hid.c */
    ps5_hid_preload();
    mkdir(DATA_DIR, 0777);
    const long dropped = trim_log();
    g_log = fopen(LOG_PATH, "a");
    char line[160];
    char when[40];
    local_time_text(when, sizeof when);
    snprintf(line, sizeof line, "\n==== Ruffle5 started %s ====", when);
    ps5_log(line);
    ps5_log("ruffle-ps5 shell (PS5_RUFFLE_SHELL_V9) up");
    if (dropped > 0) {
        snprintf(line, sizeof line, "log: %ld KB of older runs cut (it keeps about %ld KB)", dropped / 1024, LOG_KEEP / 1024);
        ps5_log(line);
    }

    snprintf(line, sizeof line, "usb: sysmodule keyboard 0x0106 = 0x%08x, mouse 0x00a9 = 0x%08x (loaded first)",
             (unsigned)ps5_hid_sysmodule_rc(0), (unsigned)ps5_hid_sysmodule_rc(1));
    ps5_log(line);
    int32_t agc = sceAgcInit(8);
    snprintf(line, sizeof line, "sceAgcInit(8) from the title executable = 0x%08x", (unsigned)agc);
    ps5_log(line);
    if (agc != 0) {
        snprintf(line, sizeof line, "ruffle-ps5: sceAgcInit failed 0x%08x", (unsigned)agc);
        ps5_notify(line);
        /* carry on: RADV calls it again and the real reason, if any, surfaces there */
    }

    int hidden = sceSystemServiceHideSplashScreen();
    snprintf(line, sizeof line, "sceSystemServiceHideSplashScreen = 0x%08x", (unsigned)hidden);
    ps5_log(line);

    mkdir(GAMES_DIR, 0777);
    mkdir(MAPPINGS_DIR, 0777);
    int failures = ruffle_ps5_main(DATA_DIR, GAMES_DIR, MAPPINGS_DIR);
    snprintf(line, sizeof line, "ruffle-ps5 returned %d", failures);
    ps5_log(line);
    /* V9: not exit() and its destructors, if the system will end the title instead. (Where the
     * Rust side asked already and is back here, the system did not: the old end follows.) */
    if (!g_exit_asked) {
        int rc = ps5_exit_to_home();
        snprintf(line, sizeof line, "exit: sceSystemServiceLoadExec(\"exit\") = 0x%08x (asked by the shell)%s", (unsigned)rc,
                 rc == -1000 ? ": not bound on this console, exit() follows" : "; waiting for the system to end the title");
        ps5_log(line);
        if (rc != -1000) {
            const struct timespec tenth = {0, 100000000L};
            for (int i = 0; i < 100; i++)
                nanosleep(&tenth, NULL);
            ps5_log("exit: still running 10 s after that: exit() follows (the system may show its error)");
        }
    }
    if (g_log) fclose(g_log);
    return failures;
}
