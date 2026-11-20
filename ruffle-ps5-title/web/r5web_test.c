/* r5web_test.c — r5web.c's file work and its waits, run on a PC with a pretend console.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 *   cc -std=gnu11 -Wall -Wextra -O1 -o /tmp/r5web_test r5web_test.c && /tmp/r5web_test
 *
 * The clock is a number that sleeping moves; the "console" is a list of things that happen at
 * given times (the app in front changes, the engine writes its settings, ...). */
#define R5WEB_HOST_TEST
#define _GNU_SOURCE
#include "r5web.c"
#include <sys/time.h>

/* ---- the pretend console ---- */
static double fake_now = 5000;
static int mock_app, mock_beat;
static char launched[8][16];
static int launches;
static char notices[16][400];
static int notice_count;

typedef struct event {
    double at;
    void (*run)(void);
    int done;
} event_t;
static event_t events[32];
static int event_count;

static void at_ms(double at, void (*run)(void))
{
    events[event_count++] = (event_t){at, run, 0};
}

static double plat_now_ms(void)
{
    return fake_now;
}

static void plat_sleep_ms(int ms)
{
    fake_now += ms;
    for (int i = 0; i < event_count; i++) {
        if (!events[i].done && events[i].at <= fake_now) {
            events[i].done = 1;
            events[i].run();
        }
    }
}

static int plat_big_app(void)
{
    return mock_app > 0 ? mock_app : (int)0x80aa000a;
}

static int plat_engine_beat(void)
{
    return mock_beat;
}

static void (*on_launch_engine)(void);
static int launch_answer = 0x60000001;

static int plat_launch(const char *title_id)
{
    snprintf(launched[launches++], sizeof launched[0], "%s", title_id);
    if (!strcmp(title_id, ENGINE_TITLE) && on_launch_engine)
        on_launch_engine();
    return launch_answer;
}

static void plat_notify(const char *text)
{
    snprintf(notices[notice_count++], sizeof notices[0], "%s", text);
}

static void plat_ps(const char *why)
{
    (void)why;
}

/* ---- the test's own tools ---- */
static int failures, checks;
#define CHECK(cond, ...) do { \
        checks++; \
        if (!(cond)) { failures++; printf("FAIL %s:%d: %s: ", __FILE__, __LINE__, #cond); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

static char root[200], r5[300], home[300], data[340], app[300];

static void put(const char *dir, const char *name, const char *text)
{
    char path[1200];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    FILE *f = fopen(path, "w");
    if (!f) {
        printf("cannot write %s\n", path);
        exit(2);
    }
    fputs(text, f);
    fclose(f);
}

static char *get(const char *dir, const char *name)
{
    char path[1200];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    char *text = read_whole(path, 1 << 20, NULL);
    return text ? text : strdup("<missing>");
}

static int has(const char *dir, const char *name)
{
    char path[1200];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    return file_exists(path);
}

static char *setting(const char *key)
{
    static char value[2100];
    char *text = get(data, "settings.txt");
    if (!kv_get(text, key, value, sizeof value))
        strcpy(value, "<unset>");
    free(text);
    return value;
}

#define GAME "https://app.usecrayon.ai/play/76dbd04f-0684-4486-8cc4-eae0585295e8"
#define USER_SETTINGS \
    "# BrowserPS5's settings (the settings page writes them).\n" \
    "theme=neon\nlang=en\nstartup=last\nhome_kind=start\nhome_url=\nsearch=google\nzoom=110\n" \
    "gamepad=0\ndpad=elements\nlast_url=https://example.org/x?a=1&b=2\nad_allow=\n"
#define USER_TABS "current 1\nhttps://example.org/a\nhttps://example.org/b\n"

/* A console with the engine installed and used, Ruffle5 in front, nothing asked yet. */
static void fresh_console(void)
{
    char cmd[4000];
    snprintf(cmd, sizeof cmd, "rm -rf '%s' && mkdir -p '%s' '%s/extensions' '%s/update' '%s'", root, r5, data, home, app);
    if (system(cmd)) {
        printf("cannot make %s\n", root);
        exit(2);
    }
    put(app, "eboot.bin", "x");
    put(home, "release.txt", "1.0.0-rc17\n2026-11-18\n");
    put(data, "settings.txt", USER_SETTINGS);
    put(data, "last-tabs.txt", USER_TABS);
    put(data, "extensions/index.tsv", "1\t1\n");
    put(data, "extensions/1.user.js", "// ==UserScript==\n// @name mine\n// ==/UserScript==\n");
    put(data, "padkeys.txt", "itch.io 2\n");
    fake_now += 100000;
    mock_app = 0x60000007; /* Ruffle5 */
    mock_beat = -1;        /* no engine, no shared memory */
    launches = notice_count = event_count = 0;
    on_launch_engine = NULL;
    launch_answer = 0x60000001;
    log_fd = -1;
}

static void ask(const char *more)
{
    char text[1600];
    snprintf(text, sizeof text, "r5web=1\nnonce=n123\nurl=" GAME "\nname=Goku: Four-Star Road\n%s", more);
    put(r5, "request.txt", text);
}

static void ruffle5_closes(void)
{
    mock_app = 0;
}

/* The engine as it is while the game is open: it reads its settings at the start, and writes all
 * of them back when anything changes (here: the last page). */
static char seen_home[1100], seen_startup[16], seen_kind[16], seen_index[200], seen_padkeys[400], seen_script[6000];
static void engine_starts(void)
{
    mock_app = 0x60000042;
    mock_beat = 1;
    snprintf(seen_home, sizeof seen_home, "%s", setting("home_url"));
    snprintf(seen_startup, sizeof seen_startup, "%s", setting("startup"));
    snprintf(seen_kind, sizeof seen_kind, "%s", setting("home_kind"));
    char *t = get(data, "extensions/index.tsv");
    snprintf(seen_index, sizeof seen_index, "%s", t);
    free(t);
    t = get(data, "padkeys.txt");
    snprintf(seen_padkeys, sizeof seen_padkeys, "%s", t);
    free(t);
    t = get(data, "extensions/2.user.js");
    snprintf(seen_script, sizeof seen_script, "%s", t);
    free(t);
}

static void engine_writes(void)
{
    /* every field, as settings_save() does: ours still in it, the last page the game's */
    put(data, "settings.txt",
        "# BrowserPS5's settings (the settings page writes them).\n"
        "theme=neon\nlang=en\nstartup=home\nhome_kind=url\nhome_url=" GAME "\nsearch=google\nzoom=125\n"
        "fullscreen=1\ngamepad=1\ndpad=elements\nlast_url=" GAME "\nad_allow=\n");
    put(data, "last-tabs.txt", "current 0\n" GAME "\n");
}

static void engine_goes_behind(void)
{
    mock_beat = 0; /* the PS button: the title sleeps, the app is still the engine */
}

static void engine_comes_back(void)
{
    mock_beat = 1;
}

static void engine_closes(void)
{
    mock_app = 0;
    mock_beat = 0;
}

static void another_game_starts(void)
{
    mock_app = 0x60000099;
    mock_beat = 0;
}

static void engine_session(void)
{
    at_ms(fake_now + 3000, engine_starts);
    at_ms(fake_now + 20000, engine_writes);
    at_ms(fake_now + 60000, engine_goes_behind);
    at_ms(fake_now + 90000, engine_comes_back);
    at_ms(fake_now + 600000, engine_closes);
    at_ms(fake_now + 600500, engine_writes); /* its interface, a payload, on its way out */
}

static void as_the_user_left_it(const char *what)
{
    CHECK(!strcmp(setting("startup"), "last"), "%s: startup is %s", what, setting("startup"));
    CHECK(!strcmp(setting("home_kind"), "start"), "%s: home_kind is %s", what, setting("home_kind"));
    CHECK(!strcmp(setting("home_url"), ""), "%s: home_url is %s", what, setting("home_url"));
    CHECK(!strcmp(setting("last_url"), "https://example.org/x?a=1&b=2"), "%s: last_url is %s", what, setting("last_url"));
    CHECK(!strcmp(setting("gamepad"), "0"), "%s: gamepad is %s", what, setting("gamepad"));
    CHECK(!strcmp(setting("fullscreen"), "<unset>"), "%s: fullscreen is %s", what, setting("fullscreen"));
    CHECK(!strcmp(setting("theme"), "neon"), "%s: theme is %s", what, setting("theme"));
    char *t = get(data, "last-tabs.txt");
    CHECK(!strcmp(t, USER_TABS), "%s: last-tabs.txt is %s", what, t);
    free(t);
    t = get(data, "extensions/index.tsv");
    CHECK(!strcmp(t, "1\t1\n"), "%s: index.tsv is %s", what, t);
    free(t);
    CHECK(!has(data, "extensions/2.user.js"), "%s: the script is still there", what);
    CHECK(has(data, "extensions/1.user.js"), "%s: the user's own script is gone", what);
    CHECK(!has(r5, "restore.txt"), "%s: restore.txt is still there", what);
    CHECK(!has(r5, "last-tabs.bak"), "%s: last-tabs.bak is still there", what);
    CHECK(!has(r5, "r5web.pid"), "%s: the lock is still there", what);
}

static void test_text(void)
{
    char v[64];
    const char *t = "# note=1\na=1\nbb=two words\r\nc=\na=3\nlast=x";
    CHECK(kv_get(t, "a", v, sizeof v) && !strcmp(v, "3"), "a is %s", v);
    CHECK(kv_get(t, "bb", v, sizeof v) && !strcmp(v, "two words"), "bb is '%s'", v);
    CHECK(kv_get(t, "c", v, sizeof v) && !strcmp(v, ""), "c is '%s'", v);
    CHECK(kv_get(t, "last", v, sizeof v) && !strcmp(v, "x"), "last is '%s'", v);
    CHECK(!kv_get(t, "note", v, sizeof v) && !kv_get(t, "# note", v, sizeof v), "a note was read as a key");
    CHECK(!kv_get(t, "b", v, sizeof v) && !kv_get(t, "la", v, sizeof v), "a part of a key matched");
    char *s = kv_set(t, "a", "9");
    CHECK(!strcmp(s, "# note=1\na=9\nbb=two words\r\nc=\nlast=x\n"), "set a: %s", s);
    free(s);
    s = kv_set(t, "new", "v=1");
    CHECK(!strcmp(s, "# note=1\na=1\nbb=two words\r\nc=\na=3\nlast=x\nnew=v=1\n"), "set new: %s", s);
    CHECK(kv_get(s, "new", v, sizeof v) && !strcmp(v, "v=1"), "new is %s", v);
    free(s);
    s = kv_set(t, "a", NULL);
    CHECK(!strcmp(s, "# note=1\nbb=two words\r\nc=\nlast=x\n"), "remove a: %s", s);
    free(s);
    s = kv_set("", "k", "v");
    CHECK(!strcmp(s, "k=v\n"), "set in nothing: %s", s);
    free(s);
    s = kv_set("k=v\n", "zz", NULL);
    CHECK(!strcmp(s, "k=v\n"), "remove what is not there: %s", s);
    free(s);

    CHECK(url_ok(GAME) && url_ok("http://a.b/") && url_ok("https://x.io"), "good addresses refused");
    CHECK(!url_ok("ftp://a.b/") && !url_ok("https://") && !url_ok("https:///x") && !url_ok("javascript:alert(1)"), "a bad scheme or no host taken");
    CHECK(!url_ok("https://a.b/x y") && !url_ok("https://a.b/\nhome_kind=start") && !url_ok("https://user@a.b/"), "a space, a line end or a user taken");
    CHECK(!url_ok("file:///etc/passwd") && !url_ok("browserps5:go?x") && !url_ok(""), "not a web address taken");
    char host[64];
    CHECK(!url_host("https://App.UseCrayon.ai:8443/play/x?y#z", host, sizeof host) && !strcmp(host, "app.usecrayon.ai"), "host is %s", host);
    CHECK(!url_host("http://127.0.0.1/", host, sizeof host) && !strcmp(host, "127.0.0.1"), "host is %s", host);
    CHECK(url_host("https://a_b.c/", host, sizeof host) == -1, "an underscore host taken");
    char longer[1200] = "https://a.b/";
    memset(longer + 12, 'x', 1000);
    CHECK(!url_ok(longer), "an address of over 1000 bytes taken");

    request_t rq;
    CHECK(!request_parse("r5web=1\nnonce=ab12\nurl=" GAME "\n", &rq), "a plain request refused");
    CHECK(rq.keys == 1 && rq.fullscreen == 1 && rq.back == 1 && !strcmp(rq.host, "app.usecrayon.ai") && !strcmp(rq.name, "app.usecrayon.ai"),
          "defaults: keys %d full %d back %d host %s name %s", rq.keys, rq.fullscreen, rq.back, rq.host, rq.name);
    CHECK(!request_parse("r5web=1\nnonce=ab12\nurl=" GAME "\nkeys=wasd\nfullscreen=0\nreturn=0\nname=A\tB\n", &rq), "a full request refused");
    CHECK(rq.keys == 2 && !rq.fullscreen && !rq.back && !strcmp(rq.name, "A B"), "keys %d full %d back %d name %s", rq.keys, rq.fullscreen, rq.back, rq.name);
    CHECK(!request_parse("r5web=1\nnonce=ab12\nurl=" GAME "\nkeys=off\n", &rq) && rq.keys == 0, "keys=off is %d", rq.keys);
    CHECK(request_parse("nonce=ab12\nurl=" GAME "\n", &rq) != NULL, "a request without r5web=1 taken");
    CHECK(request_parse("r5web=1\nurl=" GAME "\n", &rq) != NULL, "a request without a nonce taken");
    CHECK(request_parse("r5web=1\nnonce=../x\nurl=" GAME "\n", &rq) != NULL, "a nonce with a path taken");
    CHECK(request_parse("r5web=1\nnonce=a\nurl=file:///x\n", &rq) != NULL, "a file address taken");

    CHECK(ext_free_id("") == 1 && ext_free_id("1\t1\n") == 2 && ext_free_id("3\t0\n1\t1\nrubbish\n") == 4, "free ids");
    CHECK(ext_count("3\t0\n1\t1\nrubbish\n") == 2, "count");
    s = ext_without("3\t0\n1\t1\n12\t1\n", 1);
    CHECK(!strcmp(s, "3\t0\n12\t1\n"), "without 1: %s", s);
    free(s);
    char script[8000];
    snprintf(script, sizeof script, EXT_SOURCE, "app.usecrayon.ai");
    CHECK(strstr(script, "var HOST = 'app.usecrayon.ai';") && strstr(script, EXT_MARK) && !strstr(script, "%s"), "the script's host");
}

/* The whole way: Ruffle5 closes, the engine plays, writes its settings, closes; Ruffle5 again. */
static void test_there_and_back(void)
{
    fresh_console();
    ask("keys=arrows\n");
    at_ms(fake_now + 1500, ruffle5_closes);
    on_launch_engine = engine_session;
    const double from = fake_now;
    CHECK(r5web_run() == 0, "the run failed");
    char *ack = get(r5, "ack.txt");
    CHECK(!strcmp(ack, "nonce=n123\nok=1\nwhy=\n"), "ack is %s", ack);
    free(ack);
    CHECK(launches == 2 && !strcmp(launched[0], ENGINE_TITLE) && !strcmp(launched[1], RUFFLE_TITLE), "launched %d: %s %s", launches, launched[0], launched[1]);
    /* what the engine found when it started */
    CHECK(!strcmp(seen_home, GAME) && !strcmp(seen_startup, "home") && !strcmp(seen_kind, "url"), "the engine saw %s %s %s", seen_startup, seen_kind, seen_home);
    CHECK(!strcmp(seen_index, "1\t1\n2\t1\n"), "the engine's extensions: %s", seen_index);
    CHECK(strstr(seen_script, "var HOST = 'app.usecrayon.ai';") != NULL, "the script: %.80s", seen_script);
    CHECK(!strcmp(seen_padkeys, "itch.io 2\napp.usecrayon.ai 1\n"), "padkeys: %s", seen_padkeys);
    /* and afterwards */
    as_the_user_left_it("there and back");
    CHECK(!strcmp(setting("zoom"), "125"), "what the engine changed itself (zoom) is %s", setting("zoom"));
    char *t = get(data, "padkeys.txt");
    CHECK(!strcmp(t, "itch.io 2\napp.usecrayon.ai 1\n"), "padkeys afterwards: %s", t);
    free(t);
    CHECK(has(r5, "restore.done.txt") && has(r5, "r5web.log"), "restore.done.txt or the log is missing");
    /* the engine was asked for only once Ruffle5 had been gone 2 s + 2 s */
    char *log = get(r5, "r5web.log");
    CHECK(strstr(log, "the engine is gone") && strstr(log, "as before"), "the log: %s", log);
    free(log);
    CHECK(fake_now - from > 600000 + SETTLE_MS, "Ruffle5 was asked for %.0f ms after the start", fake_now - from);
    CHECK(notice_count == 2, "%d notices", notice_count);
}

static void test_before_ruffle5_closes(void)
{
    /* not installed */
    fresh_console();
    char path[800];
    snprintf(path, sizeof path, "%s/eboot.bin", app);
    unlink(path);
    ask("");
    CHECK(r5web_run() == 1, "ran without the engine");
    char *ack = get(r5, "ack.txt");
    CHECK(strstr(ack, "nonce=n123\nok=0\nwhy=BrowserPS5 RN is not installed") == ack, "ack is %s", ack);
    free(ack);
    CHECK(launches == 0 && !has(r5, "request.txt"), "something was launched, or the request is still there");
    char *s = get(data, "settings.txt");
    CHECK(!strcmp(s, USER_SETTINGS), "the settings changed");
    free(s);

    /* an update waits */
    fresh_console();
    put(home, "update/ready.txt", "1.0.0-rc18 115000000 abc\n");
    ask("");
    CHECK(r5web_run() == 1, "ran over a waiting update");
    ack = get(r5, "ack.txt");
    CHECK(strstr(ack, "ok=0\nwhy=BrowserPS5 RN has an update waiting") != NULL, "ack is %s", ack);
    free(ack);
    CHECK(launches == 0, "something was launched");

    /* a bad address */
    fresh_console();
    put(r5, "request.txt", "r5web=1\nnonce=n9\nurl=file:///data/x.html\n");
    CHECK(r5web_run() == 1, "ran a file address");
    ack = get(r5, "ack.txt");
    CHECK(strstr(ack, "nonce=n9\nok=0\nwhy=the address is not one") == ack, "ack is %s", ack);
    free(ack);

    /* an old request: nothing, not even an answer */
    fresh_console();
    ask("");
    snprintf(path, sizeof path, "%s/request.txt", r5);
    struct timeval old[2] = {{time(NULL) - 600, 0}, {time(NULL) - 600, 0}};
    utimes(path, old);
    CHECK(r5web_run() == 1 && !has(r5, "ack.txt") && launches == 0, "an old request was acted on");

    /* Ruffle5 does not close */
    fresh_console();
    ask("");
    CHECK(r5web_run() == 1 && launches == 0, "the engine was asked for over Ruffle5");
    s = get(data, "settings.txt");
    CHECK(!strcmp(s, USER_SETTINGS), "the settings changed although Ruffle5 stayed");
    free(s);
    CHECK(!has(r5, "r5web.pid"), "the lock is still there");
}

static void test_engine_does_not_start(void)
{
    fresh_console();
    ask("");
    at_ms(fake_now + 500, ruffle5_closes);
    launch_answer = (int)0x8094000f;
    CHECK(r5web_run() == 1, "a run without the engine ended well");
    CHECK(launches == 2 && !strcmp(launched[1], RUFFLE_TITLE), "launched %d (%s)", launches, launched[1]);
    as_the_user_left_it("the engine does not start");
    CHECK(notice_count >= 2 && strstr(notices[1], "did not start"), "said: %s", notices[1]);
}

/* The system takes the request, and nothing of the engine can be seen (a console where neither
 * answer works): the engine may be open, so nothing is put back or opened until Ruffle5 starts
 * again and sends the helper alone. */
static void test_taken_but_not_seen(void)
{
    fresh_console();
    ask("");
    at_ms(fake_now + 500, ruffle5_closes);
    CHECK(r5web_run() == 1, "a run that saw no engine ended well");
    CHECK(launches == 1 && !strcmp(launched[0], ENGINE_TITLE), "launched %d", launches);
    CHECK(has(r5, "restore.txt") && !strcmp(setting("home_url"), GAME), "the engine's files were put back under an engine that may be open");
    CHECK(!has(r5, "r5web.pid"), "the lock is still there");
    /* Ruffle5, started again by hand, finds restore.txt and sends the helper with no request */
    mock_app = 0x60000007;
    CHECK(r5web_run() == 1, "a run with no request");
    as_the_user_left_it("taken but not seen");
    CHECK(launches == 1, "something was launched");
}

static void session_then_another_game(void)
{
    at_ms(fake_now + 2000, engine_starts);
    at_ms(fake_now + 9000, engine_writes);
    at_ms(fake_now + 50000, another_game_starts);
}

static void test_another_app_in_front(void)
{
    fresh_console();
    ask("");
    at_ms(fake_now + 500, ruffle5_closes);
    on_launch_engine = session_then_another_game;
    CHECK(r5web_run() == 0, "the run failed");
    CHECK(launches == 1, "Ruffle5 was opened over another app (%d launches)", launches);
    as_the_user_left_it("another app in front");
}

/* The system's answers pause for a few seconds while the engine is open (no app id, no
 * heartbeat): its files must not be touched and Ruffle5 must not be opened over it. */
static char mid_home[1100];
static int mid_launches;
static void engine_answers_nothing(void)
{
    mock_app = 0;
    mock_beat = 0;
}

static void engine_answers_again(void)
{
    snprintf(mid_home, sizeof mid_home, "%s", setting("home_url"));
    mid_launches = launches;
    mock_app = 0x60000042;
    mock_beat = 1;
}

static void session_with_a_pause(void)
{
    at_ms(fake_now + 3000, engine_starts);
    at_ms(fake_now + 30000, engine_answers_nothing);
    at_ms(fake_now + 34000, engine_answers_again); /* before the settle wait is over */
    at_ms(fake_now + 300000, engine_closes);
}

static void test_a_pause_is_not_the_end(void)
{
    fresh_console();
    ask("");
    at_ms(fake_now + 500, ruffle5_closes);
    on_launch_engine = session_with_a_pause;
    const double from = fake_now;
    CHECK(r5web_run() == 0, "the run failed");
    CHECK(!strcmp(mid_home, GAME) && mid_launches == 1, "during the pause: home_url %s, %d launches", mid_home, mid_launches);
    CHECK(launches == 2 && !strcmp(launched[1], RUFFLE_TITLE), "launched %d", launches);
    CHECK(fake_now - from > 300000, "Ruffle5 was asked for %.0f ms after the start", fake_now - from);
    as_the_user_left_it("a pause");
    char *log = get(r5, "r5web.log");
    CHECK(strstr(log, "it had only been quiet") != NULL, "the log: %s", log);
    free(log);
}

static void test_no_return_and_no_keys(void)
{
    fresh_console();
    put(r5, "no-return", "");
    ask("keys=off\nfullscreen=0\n");
    at_ms(fake_now + 500, ruffle5_closes);
    on_launch_engine = engine_session;
    CHECK(r5web_run() == 0, "the run failed");
    CHECK(launches == 1, "Ruffle5 was opened though no-return is there (%d launches)", launches);
    CHECK(!strcmp(seen_index, "1\t1\n") && !strcmp(seen_padkeys, "itch.io 2\n"), "the engine saw %s / %s", seen_index, seen_padkeys);
    as_the_user_left_it("no return, no keys");
}

/* The engine writes its settings once more after they were put back (and after the look that
 * checks): the next hand-off must not take our own address for the user's. */
static void test_a_late_write_is_not_taken_for_the_users(void)
{
    fresh_console();
    ask("");
    at_ms(fake_now + 500, ruffle5_closes);
    on_launch_engine = engine_session;
    CHECK(r5web_run() == 0, "the first run failed");
    as_the_user_left_it("first");
    engine_writes(); /* late: ours is in the engine's files again */
    CHECK(!strcmp(setting("home_url"), GAME), "the late write is not there");
    mock_app = 0x60000007;
    launches = notice_count = event_count = 0;
    ask("");
    at_ms(fake_now + 500, ruffle5_closes);
    on_launch_engine = engine_session;
    CHECK(r5web_run() == 0, "the second run failed");
    CHECK(!strcmp(setting("startup"), "last") && !strcmp(setting("home_kind"), "start") && !strcmp(setting("home_url"), ""),
          "after a late write: %s", setting("startup"));
    CHECK(!strcmp(setting("last_url"), "https://example.org/x?a=1&b=2") && !strcmp(setting("gamepad"), "0"), "after a late write: last_url %s", setting("last_url"));
    /* the same site again: its keys are not written a second time */
    char *t = get(data, "padkeys.txt");
    CHECK(!strcmp(t, "itch.io 2\napp.usecrayon.ai 1\n"), "padkeys: %s", t);
    free(t);
}

/* The power went with the engine open: restore.txt is there, and the next start of the helper
 * (Ruffle5 sends it when it finds that file) puts things back. */
static void test_left_from_a_run_that_did_not_finish(void)
{
    fresh_console();
    ask("");
    request_t rq;
    char *text = get(r5, "request.txt");
    CHECK(!request_parse(text, &rq), "the request");
    free(text);
    unlink(in(r5, "request.txt"));
    CHECK(!engine_prepare(&rq), "prepare failed");
    CHECK(has(r5, "restore.txt") && !strcmp(setting("home_url"), GAME), "not prepared");
    engine_writes();
    CHECK(r5web_run() == 1, "a run with no request");
    as_the_user_left_it("left from before");
    CHECK(launches == 0, "something was launched");

    /* an engine that was never opened: no settings, no tabs, no extensions folder */
    fresh_console();
    char cmd[1600];
    snprintf(cmd, sizeof cmd, "rm -rf '%s' && mkdir -p '%s'", data, home);
    CHECK(!system(cmd), "rm");
    ask("");
    text = get(r5, "request.txt");
    request_parse(text, &rq);
    free(text);
    CHECK(!engine_prepare(&rq), "prepare without a data folder failed");
    CHECK(!strcmp(setting("home_url"), GAME) && has(data, "extensions/1.user.js"), "not prepared in a new folder");
    CHECK(engine_restore("test") == 1, "nothing to restore");
    text = get(data, "settings.txt");
    CHECK(!strcmp(text, ""), "a settings file that was not there is left as: %s", text);
    free(text);
    CHECK(!has(data, "last-tabs.txt") && !has(data, "extensions/1.user.js"), "left behind");
    text = get(data, "extensions/index.tsv");
    CHECK(!strcmp(text, ""), "index.tsv: %s", text);
    free(text);
}

int main(void)
{
    snprintf(root, sizeof root, "/tmp/r5web-test-%d", (int)getpid());
    snprintf(r5, sizeof r5, "%s/data/ruffle5/web", root);
    snprintf(home, sizeof home, "%s/user/homebrew/browserps5-rn", root);
    snprintf(data, sizeof data, "%s/data", home);
    snprintf(app, sizeof app, "%s/data/homebrew/" ENGINE_TITLE, root);
    R5_DIR = r5;
    ENGINE_HOME = home;
    ENGINE_DATA = data;
    ENGINE_APP = app;
    test_text();
    test_there_and_back();
    test_before_ruffle5_closes();
    test_engine_does_not_start();
    test_taken_but_not_seen();
    test_another_app_in_front();
    test_a_pause_is_not_the_end();
    test_no_return_and_no_keys();
    test_a_late_write_is_not_taken_for_the_users();
    test_left_from_a_run_that_did_not_finish();
    char cmd[600];
    snprintf(cmd, sizeof cmd, "rm -rf '%s'", root);
    if (!failures && system(cmd)) {
    }
    printf("%s: %d checks, %d failed\n", failures ? "FAILED" : "ok", checks, failures);
    return failures != 0;
}
