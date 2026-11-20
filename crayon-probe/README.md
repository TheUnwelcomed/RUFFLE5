# crayon-probe

Runs a web game in a headless browser on the build server and brings back what it did, the way
`dcr-probe` does for a Director movie: a picture every 2 seconds, the page's console, its network
requests, and the browser features the game used, set against what the PS5's web engine
(BrowserPS5 RN) is documented to have. No root: what it needs goes under `~/crayon-probe-tools`.

It answers "what does this game ask of a browser, and does it run in one at all?" before a
console is involved. It does not answer "how fast is it on the PS5": the browser here draws WebGL
in software.

## Run it

    cd ~/ruffle5-1.000.039-update/crayon-probe
    ./run-probe.sh --selftest

The self-test is a small page of the probe's own (WebGL 2, Web Audio, keys, the mouse, storage,
WebAssembly; nothing fetched). If `~/crayon-probe-out/t0004.png` shows a coloured cube and
`report.txt` lists those features, a browser runs on the server. Then a game:

    ./run-probe.sh ~/my-game 40 "5 click 960 540; 8 down Right; 12 up Right; 14 key Space"

| argument | what |
|---|---|
| what to open | a folder with the game's `index.html` and what it loads (served on 127.0.0.1 only), one `.html` file, or an address |
| seconds | how long the game runs (default 30) |
| script | timed input, as dcr-probe's: `seconds command arguments; ...` |
| `--every S` | a picture every S seconds (default 2) |
| `--size WxH` | the page's size (default 1920x1080, the console's) |

Script commands: `click x y`, `move x y`, `tap x y` (a touch), `key NAME` (down and up),
`down NAME`, `up NAME`, `text SOME TEXT`, `snap name` (one more picture, `name.png`),
`eval EXPRESSION` (its value goes to the log). Keys: Enter, Space, Left, Right, Up, Down, Escape,
Tab, Shift, Control, Alt, Backspace, a letter or a digit.

The first run fetches Chrome for Testing (about 170 MB, once) if the server has no Chrome or
Chromium, and any desktop libraries the browser lacks, as Ubuntu packages unpacked under
`~/crayon-probe-tools/root` (`apt-get download`, which needs no root). The browser gets `nice`
(10; `CRAYON_PROBE_NICE` changes it), `ionice` and `JOBS` cores (default 4, the idlest at that
moment).

**On a busy server** (version 2). The first run on the build server had a load of 45: the browser
needed 11 seconds to start its software WebGL, the clock was already running, and the steps and
pictures all came at the end. Now the browser is warmed up before the clock starts (a WebGL
context and a picture on an empty page; the report says how long that took), and pictures and
steps are one schedule: what is late is still done, in order, and marked `(N s late)`. If much is
late, run it when the server is quieter, or with a longer time and steps further apart.

**Nothing of the machine it ran on** (version 3). The report, the log and what is printed say `~`
for the home folder (a home path holds the account's name, and a report gets sent on), the
browser's own log is gone over the same way, and the zip is written without the owner's ids.

## What comes back

`~/crayon-probe-out.zip`, to send. In it:

| file | what |
|---|---|
| `report.txt` | read this first: what happened, what the game is made of, and each feature it used against the PS5's engine |
| `t0000.png`, `t0002.png`, ... | the page every 2 s; `end.png`; what `snap` took |
| `console.log` | the page's console, uncaught errors, dialogs (closed by the probe) |
| `network.tsv` | every request: when, status, kind, bytes, address |
| `report.json` | the same facts as data: per frame of the page, per picture (colours, how much changed, frames and draw calls a second) |
| `probe.log`, `browser.log` | what the probe did; the browser's own output |

The feature list comes from a script the probe puts in every frame of the page before the game's
own: it notes which canvas contexts are asked for, WebGL draw calls and triangles a frame, Web
Audio, WebAssembly, workers, WebSockets, the Gamepad API, Pointer Lock, full screen, touch-only
input, storage, and which libraries are on the page (three.js, Phaser, PixiJS, Babylon.js and
others). Draw calls and triangles are the same on any engine; the frame rate is not.

## Crayon's games

Crayon's terms (effective 14 October 2026, section 8) do not allow access by automated means
Crayon has not approved, and this probe is one. So an address on `usecrayon.ai` is refused unless
you add `--i-have-permission`, which is you saying Crayon said yes. Without that:

* probe your own game from a folder (an export from a paid plan, or its files saved from your
  account), or
* ask Crayon first (its terms give a contact address).

Playing a published Crayon game by hand, in a browser or on the console, is what its terms are
for; the probe is the part that needs the asking.

## Facts and limits

* The sandbox: the browser runs with its own sandbox. If it cannot start with it on the server
  (it needs unprivileged user namespaces), the probe says so; `CRAYON_PROBE_NO_SANDBOX=1` runs it
  without, which is only for pages you trust.
* Frames of other sites inside the page are kept in the page's process (site isolation is off for
  the probe's browser), so the game is seen even when it sits in a frame.
* The engine column is BrowserPS5 RN's own README and source at 1.0.0-rc17 (18 November 2026):
  "yes" documented as working, "slow" or "no" documented so, "?" not documented either way. It
  is not a test of that engine.
* Checked on the build server (Google Chrome 126, already installed there; its sandbox worked):
  the self-test drew its WebGL 2 cube, took the keys and the click, and its sound ran; that run is
  what version 2's timing comes from.
* Checked here (Chrome for Testing 153, software WebGL), version 2 also with the machine starved
  of CPU on purpose: the self-test; a page with the game in a
  frame, WebGL 1, a dialog, an uncaught error, a failed request, an Ogg file, Pointer Lock, a
  worker and a subclassed WebSocket; the refusals; `run-probe.sh`'s fetch and library steps
  against stand-ins for the downloads. Not checked: the real downloads on your server, and
  Python older than the 3.13 here (the code keeps to Python 3.8's syntax, and was parsed as such).
