#!/usr/bin/env python3
# crayon_probe.py — run a web game in a headless browser on the build server and bring back what
# it did: a picture every 2 s, the page's console, its network requests, and a list of the browser
# features it used, set against what the PS5's web engine (BrowserPS5 RN) is documented to have.
# The web-game counterpart of dcr-probe (which runs a Director movie natively and does the same).
# SPDX-License-Identifier: GPL-3.0-or-later
#
#   python3 crayon_probe.py <address | folder | file.html> <out folder> [seconds] [script]
#                           [--every S] [--size WxH] [--browser PATH] [--ua TEXT]
#                           [--no-sandbox] [--i-have-permission] [--keep-profile]
#
#   seconds   how long the game runs (default 30)
#   script    timed input, as dcr-probe's: "5 click 960 540; 8 key Enter; 10 down Right; 14 up Right;
#             16 move 100 50; 18 snap menu; 19 eval document.title; 20 text hello"
#             (seconds since the page was asked for; keys: Enter Space Left Right Up Down Escape
#             Tab Shift Control Alt Backspace, a letter or a digit)
#
# Out folder: t0000.png t0002.png ... (and what `snap` took), probe.log (what the probe did),
# console.log (the page's console and errors), network.tsv, report.json and report.txt (read this
# one first). error.txt if the probe itself failed.
#
# Version 2 (with Ruffle5 1.000.040), after the first run on the build server: there the browser took
# 11 s to start its software WebGL (the box had a load of 45), the clock was already running, and
# every scripted step and picture came in a heap at the end. Now the browser is warmed up first (a
# WebGL context and a picture on an empty page), the clock starts when the game's page is asked for,
# and pictures and steps are one schedule: what is late is still done, in order, and marked late.
#
# Version 3 (with Ruffle5 1.000.041): everything it writes says ~ for the home folder (the first
# run's report began with the server's home path, which holds the account's name), and the zip
# run-probe.sh makes no longer carries the owner's ids.
#
# Needs only Python 3.8+ and a Chrome or Chromium (run-probe.sh finds or fetches one into your home
# folder: no root). It talks to the browser over the DevTools protocol on 127.0.0.1.
#
# It is an automated client. Run it on pages you may automate: your own game (a folder, an export,
# a page you host). Crayon's terms (effective 14 October 2026, section 8) do not allow access by
# automated means Crayon has not approved, so an address on usecrayon.ai is refused unless you say
# you have that approval (--i-have-permission).
import atexit
import base64
import hashlib
import http.server
import json
import os
import shutil
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
import traceback
import urllib.parse
import urllib.request
import zlib

VERSION = "3"


def _homes():
    """This machine's home folder, as it is named and as it resolves. Its name holds the account's."""
    found = []
    for h in (os.path.expanduser("~"), os.path.realpath(os.path.expanduser("~"))):
        h = h.rstrip("/")
        if h.count("/") >= 2 and h not in found:      # /home/name, not /root or /
            found.append(h)
    return sorted(found, key=len, reverse=True)


HOMES = _homes()
TEXT_OUTPUTS = ("probe.log", "console.log", "network.tsv", "report.json", "report.txt", "error.txt", "browser.log")


def tidy(text):
    """Version 3: what the probe writes down says ~ for the home folder. A report is sent on, and
    need not carry the account's name with it."""
    for h in HOMES:
        text = text.replace(h, "~")
    return text


def tidy_files(out):
    """The same for every text file the probe leaves in its folder (the browser's own log too)."""
    if say.log:
        try:
            say.log.close()
        except OSError:
            pass
        say.log = None
    for name in TEXT_OUTPUTS:
        path = os.path.join(out, name)
        try:
            with open(path, encoding="utf-8", errors="surrogateescape") as f:
                text = f.read()
            new = tidy(text)
            if new != text:
                with open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
                    f.write(new)
        except OSError:
            continue

# What BrowserPS5 RN says of itself (its README and source at 1.0.0-rc17, 18 November 2026), for
# report.txt. "yes": documented as working. "slow" / "no": documented so. "?": not documented.
ENGINE = "BrowserPS5 RN 1.0.0-rc17 (its README and source, 18 Nov 2026)"
ENGINE_HAS = {
    "webgl2": ("yes", "WebGL 2 through ANGLE, Mesa's zink and RADV"),
    "webgl1": ("yes", "WebGL 1 through the same path"),
    "webaudio": ("yes", "Web Audio"),
    "wasm": ("slow", "WebAssembly runs, but its JIT tiers (BBQ, OMG) are off: interpreted, expect a heavy module to be slow"),
    "gamepad": ("yes", "no Gamepad API in the engine's WebKit; the browser supplies one (ext/gamepad.js) once the touch pad's click gives the controller to the page"),
    "pointerlock": ("?", "Pointer Lock is not mentioned; in a game played with keys the right stick is the mouse"),
    "fullscreen": ("yes", "requestFullscreen() right after a press gives the page the whole screen"),
    "touch": ("no", "the console has no touch screen: the game must also work with a mouse or keys"),
    "webrtc": ("no", "no WebRTC"),
    "ogg": ("no", "no Ogg audio"),
    "webgpu": ("?", "WebGPU is not mentioned (the engine documents WebGL 1 and 2)"),
    "orientation": ("?", "screen.orientation.lock() is not mentioned; the screen is always landscape, 1920x1080"),
    "worker": ("?", "workers are not mentioned (WebKit has them)"),
    "websocket": ("?", "WebSockets are not mentioned (WebKit has them)"),
    "storage": ("?", "site storage is not described (cookies and logins are kept)"),
}


def say(text):
    line = "[probe] " + tidy(text)
    print(line, flush=True)
    if say.log:
        say.log.write(line + "\n")
        say.log.flush()


say.log = None


# ------------------------------------------------------------------------------------------------
# A WebSocket client, enough for the DevTools protocol (RFC 6455: text frames, masked, no extensions).
class WebSocket:
    def __init__(self, url, timeout=20):
        u = urllib.parse.urlparse(url)
        self.sock = socket.create_connection((u.hostname, u.port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        request = (
            "GET {} HTTP/1.1\r\nHost: {}:{}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            "Sec-WebSocket-Key: {}\r\nSec-WebSocket-Version: 13\r\n\r\n"
        ).format(u.path, u.hostname, u.port, key)
        self.sock.sendall(request.encode())
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise IOError("the browser closed the DevTools connection during the handshake")
            head += chunk
        head, self.buffer = head.split(b"\r\n\r\n", 1)
        if b" 101 " not in head.split(b"\r\n", 1)[0]:
            raise IOError("no WebSocket upgrade: " + head.split(b"\r\n", 1)[0].decode("latin-1"))
        want = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
        if want not in head:
            raise IOError("the WebSocket handshake's answer does not match")
        self.partial = b""
        self.taken = b""

    def send(self, text):
        payload = text.encode()
        head = bytearray([0x81])
        n = len(payload)
        if n < 126:
            head.append(0x80 | n)
        elif n < 65536:
            head.append(0x80 | 126)
            head += struct.pack(">H", n)
        else:
            head.append(0x80 | 127)
            head += struct.pack(">Q", n)
        mask = os.urandom(4)
        head += mask
        # XOR with the mask, a word at a time
        masked = (int.from_bytes(payload, "big") ^ int.from_bytes((mask * (n // 4 + 1))[:n], "big")).to_bytes(n, "big") if n else b""
        self.sock.sendall(bytes(head) + masked)

    def _read(self, n, deadline):
        while len(self.buffer) < n:
            left = deadline - time.time()
            if left <= 0:
                raise socket.timeout()
            self.sock.settimeout(left)
            chunk = self.sock.recv(1 << 20)
            if not chunk:
                raise IOError("the browser closed the DevTools connection")
            self.buffer += chunk
        out, self.buffer = self.buffer[:n], self.buffer[n:]
        self.taken += out
        return out

    def recv(self, timeout):
        """One text message, or None when none came in time."""
        deadline = time.time() + max(timeout, 0.001)
        while True:
            self.taken = b""
            try:
                b0, b1 = self._read(2, deadline)
                n = b1 & 0x7F
                if n == 126:
                    n = struct.unpack(">H", self._read(2, deadline))[0]
                elif n == 127:
                    n = struct.unpack(">Q", self._read(8, deadline))[0]
                mask = self._read(4, deadline) if b1 & 0x80 else None
                # a frame's body may take a while: give it time once its head is here
                payload = self._read(n, max(deadline, time.time() + 30))
            except socket.timeout:
                self.buffer = self.taken + self.buffer  # the frame's first bytes, for the next call
                return None
            if mask:
                payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
            op = b0 & 0x0F
            if op == 0x9:  # ping
                self.sock.sendall(bytes([0x8A, 0x80]) + os.urandom(4))
                continue
            if op == 0xA:  # pong
                continue
            if op == 0x8:
                raise IOError("the browser closed the DevTools connection")
            self.partial += payload
            if b0 & 0x80:
                text, self.partial = self.partial, b""
                return text.decode("utf-8", "replace")

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


class Devtools:
    def __init__(self, ws, on_event):
        self.ws = ws
        self.on_event = on_event
        self.next_id = 0

    def call(self, method, params=None, timeout=30):
        self.next_id += 1
        mine = self.next_id
        self.ws.send(json.dumps({"id": mine, "method": method, "params": params or {}}))
        deadline = time.time() + timeout
        while True:
            left = deadline - time.time()
            if left <= 0:
                raise TimeoutError("{} did not answer in {} s".format(method, timeout))
            text = self.ws.recv(left)
            if text is None:
                continue
            msg = json.loads(text)
            if msg.get("id") == mine:
                if "error" in msg:
                    raise RuntimeError("{}: {}".format(method, msg["error"].get("message")))
                return msg.get("result", {})
            if "method" in msg:
                self.on_event(msg)

    def pump(self, seconds):
        deadline = time.time() + seconds
        while True:
            left = deadline - time.time()
            if left <= 0:
                return
            text = self.ws.recv(left)
            if text is None:
                return
            msg = json.loads(text)
            if "method" in msg:
                self.on_event(msg)


# ------------------------------------------------------------------------------------------------
# What runs in every frame of the page before its own scripts: it only counts and notes.
CENSUS_JS = r"""
(function () {
  if (window.__crayonProbe) return;
  var P = { uses: {}, contexts: [], gl: null, exts: {}, listeners: {}, raf: 0, draws: 0, tris: 0, wsHosts: {}, audio: [], wasmBytes: 0, errors: 0 };
  function use(name) { P.uses[name] = (P.uses[name] || 0) + 1; }
  function wrap(obj, name, before) {
    try {
      var f = obj && obj[name];
      if (typeof f !== 'function') return;
      obj[name] = function () { try { before.apply(this, arguments); } catch (e) {} return f.apply(this, arguments); };
      try { Object.defineProperty(obj[name], 'name', { value: name }); } catch (e) {}
    } catch (e) {}
  }
  // canvases: which contexts are asked for, and (WebGL) what is drawn
  var DRAWS = ['drawArrays', 'drawElements', 'drawArraysInstanced', 'drawElementsInstanced', 'drawRangeElements', 'drawBuffers'];
  function watchGL(gl, type) {
    if (!gl || gl.__crayonProbe) return;
    try { gl.__crayonProbe = true; } catch (e) { return; }
    try {
      var dbg = gl.getExtension('WEBGL_debug_renderer_info');
      P.gl = { type: type, version: gl.getParameter(gl.VERSION), glsl: gl.getParameter(gl.SHADING_LANGUAGE_VERSION),
               renderer: dbg ? gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER),
               maxTexture: gl.getParameter(gl.MAX_TEXTURE_SIZE), attributes: gl.getContextAttributes() };
    } catch (e) {}
    wrap(gl, 'getExtension', function (n) { P.exts[n] = true; });
    ['drawArrays', 'drawArraysInstanced'].forEach(function (n) {
      wrap(gl, n, function (mode, first, count, inst) { P.draws++; if (mode === 4) P.tris += Math.floor(count / 3) * (n === 'drawArraysInstanced' ? (inst || 1) : 1); });
    });
    ['drawElements', 'drawElementsInstanced'].forEach(function (n) {
      wrap(gl, n, function (mode, count, t, off, inst) { P.draws++; if (mode === 4) P.tris += Math.floor(count / 3) * (n === 'drawElementsInstanced' ? (inst || 1) : 1); });
    });
    wrap(gl, 'drawRangeElements', function (mode, s, e, count) { P.draws++; if (mode === 4) P.tris += Math.floor(count / 3); });
  }
  function hookCanvas(proto) {
    try {
      var f = proto.getContext;
      proto.getContext = function (type) {
        var ctx = f.apply(this, arguments);
        try {
          var t = String(type).toLowerCase();
          use('canvas:' + t + (ctx ? '' : ' (refused)'));
          if (ctx && P.contexts.length < 16) P.contexts.push({ type: t, width: this.width, height: this.height });
          if (ctx && (t === 'webgl2' || t === 'webgl' || t === 'experimental-webgl')) watchGL(ctx, t);
        } catch (e) {}
        return ctx;
      };
    } catch (e) {}
  }
  if (window.HTMLCanvasElement) hookCanvas(HTMLCanvasElement.prototype);
  if (window.OffscreenCanvas) hookCanvas(OffscreenCanvas.prototype);
  // the frame loop
  wrap(window, 'requestAnimationFrame', function () { P.raf++; });
  // sound
  function watchNew(n, made) {
    var C = window[n];
    if (typeof C !== 'function' || typeof Proxy !== 'function') return;
    try {
      window[n] = new Proxy(C, { construct: function (target, args, newTarget) {
        var o = Reflect.construct(target, args, newTarget);
        try { made(o, args); } catch (e) {}
        return o;
      } });
    } catch (e) {}
  }
  ['AudioContext', 'webkitAudioContext'].forEach(function (n) {
    watchNew(n, function (c) { use('audio:AudioContext'); if (P.audio.length < 8) P.audio.push(c); });
  });
  if (window.HTMLMediaElement) wrap(HTMLMediaElement.prototype, 'play', function () { use('audio:<' + (this.tagName || 'media').toLowerCase() + '>.play'); });
  if (window.AudioWorklet) wrap(AudioWorklet.prototype, 'addModule', function () { use('audio:AudioWorklet'); });
  // input
  wrap(navigator, 'getGamepads', function () { use('input:navigator.getGamepads'); });
  if (window.Element) {
    wrap(Element.prototype, 'requestPointerLock', function () { use('input:requestPointerLock'); });
    wrap(Element.prototype, 'requestFullscreen', function () { use('screen:requestFullscreen'); });
    wrap(Element.prototype, 'webkitRequestFullscreen', function () { use('screen:requestFullscreen'); });
  }
  var NOTED = { keydown: 1, keyup: 1, keypress: 1, mousedown: 1, mouseup: 1, mousemove: 1, click: 1, wheel: 1, pointerdown: 1, pointermove: 1, pointerup: 1,
                touchstart: 1, touchmove: 1, touchend: 1, gamepadconnected: 1, deviceorientation: 1, devicemotion: 1, orientationchange: 1,
                pointerlockchange: 1, fullscreenchange: 1, visibilitychange: 1, resize: 1, contextmenu: 1 };
  if (window.EventTarget) wrap(EventTarget.prototype, 'addEventListener', function (type) { if (NOTED[type]) P.listeners[type] = (P.listeners[type] || 0) + 1; });
  try { if (screen.orientation && screen.orientation.lock) wrap(screen.orientation, 'lock', function (o) { use('screen:orientation.lock(' + o + ')'); }); } catch (e) {}
  wrap(navigator, 'vibrate', function () { use('input:navigator.vibrate'); });
  // code and the network
  if (window.WebAssembly) {
    ['instantiate', 'instantiateStreaming', 'compile', 'compileStreaming'].forEach(function (n) {
      wrap(WebAssembly, n, function (src) { use('wasm:WebAssembly.' + n); try { if (src && src.byteLength) P.wasmBytes += src.byteLength; } catch (e) {} });
    });
  }
  ['Worker', 'SharedWorker', 'WebSocket', 'RTCPeerConnection', 'EventSource'].forEach(function (n) {
    watchNew(n, function (o, args) {
      use('net:' + n);
      if (n === 'WebSocket') { try { P.wsHosts[new URL(args[0], location.href).host] = true; } catch (e) {} }
    });
  });
  try { if (navigator.mediaDevices) wrap(navigator.mediaDevices, 'getUserMedia', function () { use('media:getUserMedia'); }); } catch (e) {}
  try { if (navigator.serviceWorker) wrap(navigator.serviceWorker, 'register', function () { use('net:serviceWorker.register'); }); } catch (e) {}
  try { if (navigator.gpu) wrap(navigator.gpu, 'requestAdapter', function () { use('canvas:WebGPU requestAdapter'); }); } catch (e) {}
  try { if (window.Storage) wrap(Storage.prototype, 'setItem', function () { use('storage:' + (this === window.sessionStorage ? 'sessionStorage' : 'localStorage')); }); } catch (e) {}
  try { if (window.indexedDB) wrap(IDBFactory.prototype, 'open', function () { use('storage:indexedDB'); }); } catch (e) {}
  window.addEventListener('error', function () { P.errors++; }, true);
  window.addEventListener('unhandledrejection', function () { P.errors++; }, true);

  var last = { t: performance.now(), raf: 0, draws: 0, tris: 0 };
  window.__crayonProbe = {
    // since the last look: frames, draw calls and triangles a second
    tick: function () {
      var now = performance.now(), dt = Math.max(1, now - last.t) / 1000;
      var frames = P.raf - last.raf;
      var out = { fps: frames / dt, drawsPerFrame: frames ? (P.draws - last.draws) / frames : 0, trisPerFrame: frames ? (P.tris - last.tris) / frames : 0 };
      last = { t: now, raf: P.raf, draws: P.draws, tris: P.tris };
      return out;
    },
    report: function () {
      var libs = {};
      function lib(name, f) { try { var v = f(); if (v) libs[name] = String(v === true ? 'yes' : v); } catch (e) {} }
      lib('three.js', function () { return window.__THREE__ || (window.THREE && window.THREE.REVISION); });
      lib('Phaser', function () { return window.Phaser && window.Phaser.VERSION; });
      lib('PixiJS', function () { return window.PIXI && window.PIXI.VERSION; });
      lib('Babylon.js', function () { return window.BABYLON && window.BABYLON.Engine && window.BABYLON.Engine.Version; });
      lib('PlayCanvas', function () { return window.pc && window.pc.version; });
      lib('Unity', function () { return typeof window.createUnityInstance === 'function' || !!window.unityInstance; });
      lib('Godot', function () { return typeof window.Engine === 'function' && !!window.Engine.prototype.startGame; });
      lib('Matter.js', function () { return window.Matter && window.Matter.version; });
      lib('cannon', function () { return window.CANNON && (window.CANNON.version || true); });
      lib('Rapier', function () { return window.RAPIER && (window.RAPIER.version ? window.RAPIER.version() : true); });
      lib('Ammo', function () { return typeof window.Ammo !== 'undefined'; });
      lib('Howler', function () { return window.Howler && (window.Howler.version || true); });
      lib('Tone.js', function () { return window.Tone && window.Tone.version; });
      lib('p5.js', function () { return window.p5 && (window.p5.VERSION || true); });
      lib('Kaboom/KAPLAY', function () { return typeof window.kaboom === 'function' || typeof window.kaplay === 'function'; });
      lib('React', function () { return window.React && window.React.version; });
      var canvases = [];
      try {
        var list = document.querySelectorAll('canvas');
        for (var i = 0; i < list.length && i < 8; i++) {
          var r = list[i].getBoundingClientRect();
          canvases.push({ width: list[i].width, height: list[i].height, shownAt: [Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height)] });
        }
      } catch (e) {}
      var frames = 0;
      try { frames = document.querySelectorAll('iframe').length; } catch (e) {}
      return JSON.stringify({
        url: location.href, top: window.top === window, title: document.title, uses: P.uses, contexts: P.contexts, gl: P.gl,
        extensions: Object.keys(P.exts), listeners: P.listeners, libraries: libs, canvases: canvases, iframes: frames,
        rafCalls: P.raf, drawCalls: P.draws, wasmBytes: P.wasmBytes, webSocketHosts: Object.keys(P.wsHosts), pageErrors: P.errors,
        audioStates: P.audio.map(function (c) { try { return c.state + ' ' + c.sampleRate + ' Hz'; } catch (e) { return '?'; } }),
        fullscreen: !!document.fullscreenElement, pointerLock: !!document.pointerLockElement,
        viewport: [window.innerWidth, window.innerHeight], devicePixelRatio: window.devicePixelRatio
      });
    }
  };
})();
"""

KEYS = {
    "enter": ("Enter", "Enter", 13, "\r"), "return": ("Enter", "Enter", 13, "\r"), "space": (" ", "Space", 32, " "),
    "left": ("ArrowLeft", "ArrowLeft", 37, ""), "right": ("ArrowRight", "ArrowRight", 39, ""),
    "up": ("ArrowUp", "ArrowUp", 38, ""), "down": ("ArrowDown", "ArrowDown", 40, ""),
    "escape": ("Escape", "Escape", 27, ""), "esc": ("Escape", "Escape", 27, ""), "tab": ("Tab", "Tab", 9, ""),
    "shift": ("Shift", "ShiftLeft", 16, ""), "control": ("Control", "ControlLeft", 17, ""), "ctrl": ("Control", "ControlLeft", 17, ""),
    "alt": ("Alt", "AltLeft", 18, ""), "backspace": ("Backspace", "Backspace", 8, ""),
}


def key_of(name):
    """(key, code, Windows virtual key code, text) for a key's name."""
    low = name.lower()
    if low in KEYS:
        return KEYS[low]
    if len(name) == 1 and name.isalpha():
        return (name.lower(), "Key" + name.upper(), ord(name.upper()), name.lower())
    if len(name) == 1 and name.isdigit():
        return (name, "Digit" + name, ord(name), name)
    raise ValueError("no key called {!r} (Enter Space Left Right Up Down Escape Tab Shift Control Alt Backspace, a letter or a digit)".format(name))


def parse_script(text):
    """dcr-probe's script: "seconds command arguments; ..." -> [(seconds, command, [arguments])], by time."""
    steps = []
    for part in (text or "").split(";"):
        words = part.split()
        if not words:
            continue
        if len(words) < 2:
            raise ValueError("script step {!r}: a time and a command are needed".format(part.strip()))
        try:
            at = float(words[0])
        except ValueError:
            raise ValueError("script step {!r}: {!r} is not a time in seconds".format(part.strip(), words[0]))
        command, args = words[1].lower(), words[2:]
        need = {"click": 2, "move": 2, "tap": 2, "key": 1, "down": 1, "up": 1, "snap": 1}
        if command in need:
            if len(args) != need[command]:
                raise ValueError("script step {!r}: {} takes {} argument(s)".format(part.strip(), command, need[command]))
            if command in ("click", "move", "tap"):
                args = [float(args[0]), float(args[1])]
            elif command in ("key", "down", "up"):
                key_of(args[0])
        elif command in ("eval", "text"):
            args = [part.split(None, 2)[2] if len(words) > 2 else ""]
        else:
            raise ValueError("script step {!r}: no command {!r} (click move tap key down up snap eval text)".format(part.strip(), command))
        steps.append((at, command, args))
    steps.sort(key=lambda s: s[0])
    return steps


# ------------------------------------------------------------------------------------------------
# A PNG's pixels, enough to tell a blank or frozen picture (8-bit RGB or RGBA, not interlaced: what
# the browser writes). Used on a small copy of each picture, so plain Python is fast enough.
def png_pixels(data):
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    at, idat, width, height, channels = 8, b"", 0, 0, 0
    while at + 8 <= len(data):
        n, kind = struct.unpack(">I4s", data[at:at + 8])
        body = data[at + 8:at + 8 + n]
        if kind == b"IHDR":
            width, height, depth, colour, _, _, interlace = struct.unpack(">IIBBBBB", body)
            if depth != 8 or colour not in (2, 6) or interlace:
                raise ValueError("a PNG this does not read (depth {}, colour type {})".format(depth, colour))
            channels = 3 if colour == 2 else 4
        elif kind == b"IDAT":
            idat += body
        at += 12 + n
    raw = zlib.decompress(idat)
    stride = width * channels
    rows, prev = [], bytearray(stride)
    for y in range(height):
        f = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        if f == 1:
            for i in range(channels, stride):
                line[i] = (line[i] + line[i - channels]) & 255
        elif f == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 255
        elif f == 3:
            for i in range(stride):
                left = line[i - channels] if i >= channels else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a = line[i - channels] if i >= channels else 0
                b = prev[i]
                c = prev[i - channels] if i >= channels else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line)
        prev = line
    return width, height, channels, rows


def picture_facts(data, before):
    """(facts, pixels) of a small picture: how much of it is not its most common colour, and how
    much changed since the one before."""
    width, height, channels, rows = png_pixels(data)
    counts, pixels = {}, []
    for line in rows:
        for x in range(0, width * channels, channels):
            p = (line[x], line[x + 1], line[x + 2])
            pixels.append(p)
            counts[p] = counts.get(p, 0) + 1
    most = max(counts.values())
    common = max(counts, key=counts.get)
    facts = {"colours": len(counts), "notBackground": round(1 - most / float(len(pixels)), 4), "background": "#%02x%02x%02x" % common}
    if before and len(before) == len(pixels):
        changed = sum(1 for a, b in zip(pixels, before) if abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2]) > 24)
        facts["changed"] = round(changed / float(len(pixels)), 4)
    return facts, pixels


# ------------------------------------------------------------------------------------------------
class QuietHandler(http.server.SimpleHTTPRequestHandler):
    extensions_map = dict(http.server.SimpleHTTPRequestHandler.extensions_map)
    extensions_map.update({".wasm": "application/wasm", ".mjs": "text/javascript", ".js": "text/javascript", ".glb": "model/gltf-binary",
                           ".gltf": "model/gltf+json", ".ktx2": "image/ktx2", ".json": "application/json"})

    def log_message(self, fmt, *args):
        pass


def serve_folder(folder):
    """The folder on http://127.0.0.1:<a free port>/ ; (server, port)."""
    def handler(*args, **kwargs):
        QuietHandler(*args, directory=folder, **kwargs)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, server.server_address[1]


def find_browser(named):
    if named:
        if os.path.isfile(named) and os.access(named, os.X_OK):
            return named
        raise SystemExit("error: --browser {} is not a program".format(named))
    home = os.path.expanduser("~")
    for candidate in [os.environ.get("CRAYON_PROBE_BROWSER"), os.path.join(home, "crayon-probe-tools/chrome-linux64/chrome"),
                      "google-chrome", "google-chrome-stable", "chromium", "chromium-browser", "chrome"]:
        if not candidate:
            continue
        path = candidate if os.path.sep in candidate else shutil.which(candidate)
        if path and os.path.isfile(path) and os.access(path, os.X_OK):
            # Ubuntu's chromium-browser is a script that asks for the snap: not a browser here
            try:
                with open(path, "rb") as f:
                    if b"snap" in f.read(400) and os.path.getsize(path) < 100000:
                        continue
            except OSError:
                continue
            return path
    raise SystemExit("error: no Chrome or Chromium found (run-probe.sh fetches one into ~/crayon-probe-tools; or --browser PATH)")


def start_browser(browser, profile, size, no_sandbox, ua, log_path):
    args = [
        browser, "--headless=new", "--remote-debugging-port=0", "--remote-debugging-address=127.0.0.1", "--user-data-dir=" + profile,
        "--window-size={},{}".format(size[0], size[1]), "--hide-scrollbars", "--no-first-run", "--no-default-browser-check",
        "--disable-extensions", "--disable-sync", "--disable-component-update", "--disable-background-networking",
        "--disable-background-timer-throttling", "--disable-renderer-backgrounding", "--disable-backgrounding-occluded-windows",
        "--disable-features=Translate,MediaRouter,IsolateOrigins,site-per-process,OptimizationHints", "--disable-site-isolation-trials",
        # no GPU on a build server: WebGL in software (SwiftShader, which ships with the browser)
        "--use-gl=angle", "--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--ignore-gpu-blocklist",
        "--mute-audio", "--force-device-scale-factor=1", "about:blank",
    ]
    if no_sandbox:
        args.insert(1, "--no-sandbox")
    if ua:
        args.insert(1, "--user-agent=" + ua)
    with open(log_path, "wb") as log:
        proc = subprocess.Popen(args, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    port_file = os.path.join(profile, "DevToolsActivePort")
    deadline = time.time() + 40
    while time.time() < deadline:
        if proc.poll() is not None:
            with open(log_path, "rb") as f:
                tail = f.read()[-1500:].decode("utf-8", "replace")
            hint = ""
            if "sandbox" in tail.lower() and not no_sandbox:
                hint = ("\nThe browser's sandbox could not start on this machine (it needs unprivileged user namespaces). --no-sandbox runs the "
                        "browser without it: only for pages you trust, since the page's code then runs with your account's rights.")
            raise SystemExit("error: the browser ended at once (exit {}):\n{}{}".format(proc.returncode, tail.strip(), hint))
        if os.path.isfile(port_file):
            with open(port_file) as f:
                first = f.read().split("\n")[0].strip()
            if first.isdigit():
                return proc, int(first)
        time.sleep(0.1)
    stop_browser(proc)
    raise SystemExit("error: the browser did not open its DevTools port in 40 s (see {})".format(log_path))


def stop_browser(proc):
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except (OSError, ProcessLookupError):
        pass
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except (OSError, ProcessLookupError):
            pass


def page_socket(port):
    deadline = time.time() + 15
    while True:
        try:
            with urllib.request.urlopen("http://127.0.0.1:{}/json/list".format(port), timeout=5) as r:
                targets = json.loads(r.read().decode())
            pages = [t for t in targets if t.get("type") == "page" and t.get("webSocketDebuggerUrl")]
            if pages:
                return pages[0]["webSocketDebuggerUrl"]
        except (OSError, ValueError):
            pass
        if time.time() > deadline:
            raise SystemExit("error: the browser has no page to talk to")
        time.sleep(0.2)


def host_of(url):
    return (urllib.parse.urlparse(url).hostname or "").lower()


WARM_JS = r"""
(function () {
  var c = document.createElement('canvas');
  c.width = 64; c.height = 64;
  var gl = c.getContext('webgl2'), two = !!gl;
  if (!gl) gl = c.getContext('webgl');
  if (!gl) return JSON.stringify({ ok: false });
  var dbg = gl.getExtension('WEBGL_debug_renderer_info');
  gl.clearColor(0.2, 0.4, 0.6, 1);
  gl.clear(gl.COLOR_BUFFER_BIT);
  var px = new Uint8Array(4);
  gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px);
  return JSON.stringify({ ok: true, webgl2: two, version: gl.getParameter(gl.VERSION), drew: px[2] > 100,
                          renderer: dbg ? gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER) });
})()
"""


def warm_up(dev):
    """Starts what a first page would otherwise wait for (the browser's GPU process, its software
    WebGL, its picture taking), on the empty page, before the clock runs. What it found."""
    started = time.time()
    found = {"ok": False}
    try:
        r = dev.call("Runtime.evaluate", {"expression": WARM_JS, "returnByValue": True}, timeout=180)
        found = json.loads(r.get("result", {}).get("value") or "{}")
    except (RuntimeError, TimeoutError, ValueError) as e:
        found = {"ok": False, "error": str(e)}
    found["webglSeconds"] = round(time.time() - started, 1)
    try:
        dev.call("Page.captureScreenshot", {"format": "png", "clip": {"x": 0, "y": 0, "width": 64, "height": 64, "scale": 1}}, timeout=120)
    except (RuntimeError, TimeoutError):
        pass
    found["seconds"] = round(time.time() - started, 1)
    return found


class Probe:
    def __init__(self, out, every, size):
        self.out, self.every, self.size = out, every, size
        self.console = open(os.path.join(out, "console.log"), "w", encoding="utf-8")
        self.requests, self.contexts = {}, {}
        self.counts = {"error": 0, "warning": 0, "exception": 0, "failed": 0}
        self.exceptions, self.failed, self.navigations, self.dialogs = [], [], [], []
        self.t0 = time.time()
        self.dev = None
        self.shots, self.before, self.series = [], None, []

    def now(self):
        return time.time() - self.t0

    def note(self, kind, text):
        self.console.write("{:7.2f} {:9s} {}\n".format(self.now(), kind, text.replace("\n", "\n" + " " * 18)))
        self.console.flush()

    def on_event(self, msg):
        method, p = msg["method"], msg.get("params", {})
        if method == "Runtime.consoleAPICalled":
            kind = p.get("type", "log")
            parts = []
            for a in p.get("args", []):
                parts.append(str(a["value"]) if "value" in a else a.get("description") or a.get("unserializableValue") or a.get("type", "?"))
            if kind in ("error", "assert"):
                self.counts["error"] += 1
            elif kind == "warning":
                self.counts["warning"] += 1
            self.note(kind, " ".join(parts))
        elif method == "Runtime.exceptionThrown":
            d = p.get("exceptionDetails", {})
            text = (d.get("exception", {}) or {}).get("description") or d.get("text", "?")
            where = "{}:{}".format(d.get("url", ""), d.get("lineNumber", 0) + 1) if d.get("url") else ""
            self.counts["exception"] += 1
            if len(self.exceptions) < 40:
                self.exceptions.append((text.split("\n")[0] + ("  (" + where + ")" if where else ""))[:400])
            self.note("EXCEPTION", text + ("  at " + where if where else ""))
        elif method == "Log.entryAdded":
            e = p.get("entry", {})
            level, text = e.get("level", "info"), e.get("text", "")
            # the software GL's remarks and a missing favicon are the browser's, not the game's
            own = "GL Driver Message" in text or e.get("url", "").endswith("/favicon.ico")
            if level == "error" and not own:
                self.counts["error"] += 1
            elif level == "warning" and not own:
                self.counts["warning"] += 1
            self.note("browser:" + level[:1], "{} {}".format(text, e.get("url", "")).strip())
        elif method == "Inspector.targetCrashed":
            self.crashed = True
            self.note("CRASH", "the page's process ended (out of memory, or the browser's own fault)")
        elif method == "Network.requestWillBeSent":
            r = p.get("request", {})
            self.requests[p["requestId"]] = {"t": round(self.now(), 2), "method": r.get("method", "GET"), "url": r.get("url", ""),
                                             "type": p.get("type", ""), "status": "", "mime": "", "bytes": 0, "error": ""}
        elif method == "Network.responseReceived":
            r = self.requests.get(p["requestId"])
            if r:
                r["status"] = p.get("response", {}).get("status", "")
                r["mime"] = p.get("response", {}).get("mimeType", "")
                r["type"] = p.get("type", r["type"])
        elif method == "Network.loadingFinished":
            r = self.requests.get(p["requestId"])
            if r:
                r["bytes"] = int(p.get("encodedDataLength", 0))
        elif method == "Network.loadingFailed":
            r = self.requests.get(p["requestId"])
            if r:
                r["error"] = p.get("errorText", "failed") + (" (blocked: {})".format(p["blockedReason"]) if p.get("blockedReason") else "")
                if not p.get("canceled"):
                    self.counts["failed"] += 1
                    if len(self.failed) < 40:
                        self.failed.append("{}  {}".format(r["error"], r["url"][:200]))
        elif method == "Runtime.executionContextCreated":
            c = p.get("context", {})
            if c.get("auxData", {}).get("isDefault"):
                self.contexts[c["id"]] = c.get("origin", "")
        elif method == "Runtime.executionContextDestroyed":
            self.contexts.pop(p.get("executionContextId"), None)
        elif method == "Runtime.executionContextsCleared":
            self.contexts.clear()
        elif method == "Page.domContentEventFired":
            if self.dom_ready is None:
                self.dom_ready = round(self.now(), 2)
        elif method == "Page.loadEventFired":
            if self.loaded is None:
                self.loaded = round(self.now(), 2)
        elif method == "Page.frameNavigated":
            f = p.get("frame", {})
            if not f.get("parentId"):
                self.navigations.append((round(self.now(), 2), f.get("url", "")))
        elif method == "Page.javascriptDialogOpening":
            self.dialogs.append("{}: {}".format(p.get("type", "dialog"), p.get("message", "")[:200]))
            self.note("dialog", self.dialogs[-1] + "  (closed by the probe)")
            self.pending_dialog = True

    pending_dialog = False
    crashed = False
    load_error = ""
    dom_ready = None
    loaded = None
    fast_png = True   # Page.captureScreenshot's optimizeForSpeed, until a browser refuses it
    late_steps = 0
    warm = {}

    def every_frame(self, expression):
        """The expression's value in each frame of the page that has the census (a JSON text each)."""
        out = []
        for context in list(self.contexts):
            try:
                r = self.dev.call("Runtime.evaluate", {"expression": expression, "contextId": context, "returnByValue": True}, timeout=10)
                v = r.get("result", {}).get("value")
                if v is not None:
                    out.append(v)
            except (RuntimeError, TimeoutError):
                pass
        return out

    def capture(self, clip=None):
        params = {"format": "png"}
        if clip:
            params["clip"] = clip
        if self.fast_png:
            params["optimizeForSpeed"] = True
        try:
            return base64.b64decode(self.dev.call("Page.captureScreenshot", params, timeout=40)["data"])
        except RuntimeError as e:
            if not self.fast_png or "nvalid param" not in str(e):
                raise
            self.fast_png = False   # an older browser: without it from now on
            return self.capture(clip)

    def shot(self, name, facts=True, late=0.0):
        data = None
        for attempt in range(4):
            try:
                data = self.capture()
                break
            except (RuntimeError, TimeoutError) as e:
                # "Not attached to an active page": the page is just being swapped in
                if "active page" not in str(e) or attempt == 3 or self.crashed:
                    say("{}.png not taken: {}".format(name, e))
                    return
                self.dev.pump(0.3)
        with open(os.path.join(self.out, name + ".png"), "wb") as f:
            f.write(data)
        entry = {"file": name + ".png", "t": round(self.now(), 2), "bytes": len(data)}
        if facts:
            try:
                clip = {"x": 0, "y": 0, "width": self.size[0], "height": self.size[1], "scale": 160.0 / self.size[0]}
                f, self.before = picture_facts(self.capture(clip), self.before)
                entry.update(f)
            except (RuntimeError, TimeoutError, ValueError, zlib.error) as e:
                entry["facts"] = "not read: {}".format(e)
            ticks = []
            for text in self.every_frame("window.__crayonProbe ? JSON.stringify(__crayonProbe.tick()) : null"):
                try:
                    ticks.append(json.loads(text))
                except ValueError:
                    pass
            if ticks:
                best = max(ticks, key=lambda t: t.get("fps", 0))
                entry.update({"fps": round(best.get("fps", 0), 1), "drawsPerFrame": round(best.get("drawsPerFrame", 0), 1), "trisPerFrame": round(best.get("trisPerFrame", 0))})
        if late > 1.0:
            entry["late"] = round(late, 1)
        self.shots.append(entry)
        say("{:6.1f} s  {}  {}{}".format(entry["t"], entry["file"],
                                         "  ".join("{} {}".format(k, entry[k]) for k in ("colours", "notBackground", "changed", "fps", "drawsPerFrame", "trisPerFrame") if k in entry),
                                         "  ({:.1f} s late)".format(late) if late > 1.0 else ""))

    def step(self, at, command, args):
        d = self.dev
        behind = self.now() - at
        if behind > 1.0:
            say("{:6.1f} s  (the next step was due at {} s: {:.1f} s late)".format(self.now(), at, behind))
            self.late_steps += 1
        try:
            if command in ("click", "move"):
                x, y = args
                d.call("Input.dispatchMouseEvent", {"type": "mouseMoved", "x": x, "y": y})
                if command == "click":
                    d.call("Input.dispatchMouseEvent", {"type": "mousePressed", "x": x, "y": y, "button": "left", "buttons": 1, "clickCount": 1})
                    d.call("Input.dispatchMouseEvent", {"type": "mouseReleased", "x": x, "y": y, "button": "left", "buttons": 0, "clickCount": 1})
            elif command == "tap":
                x, y = args
                d.call("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [{"x": x, "y": y}]})
                d.call("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
            elif command in ("key", "down", "up"):
                key, code, vk, text = key_of(args[0])
                base = {"key": key, "code": code, "windowsVirtualKeyCode": vk, "nativeVirtualKeyCode": vk}
                if command in ("key", "down"):
                    d.call("Input.dispatchKeyEvent", dict(base, type="keyDown" if text else "rawKeyDown", **({"text": text} if text else {})))
                if command in ("key", "up"):
                    d.call("Input.dispatchKeyEvent", dict(base, type="keyUp"))
            elif command == "text":
                d.call("Input.insertText", {"text": args[0]})
            elif command == "snap":
                self.shot("".join(c if c.isalnum() or c in "-_" else "_" for c in args[0]) or "snap", facts=False)
                return
            elif command == "eval":
                r = d.call("Runtime.evaluate", {"expression": args[0], "returnByValue": True, "awaitPromise": True, "userGesture": True}, timeout=15)
                value = r.get("result", {})
                shown = value.get("value", value.get("description", value.get("type")))
                if r.get("exceptionDetails"):
                    shown = "threw: " + str(r["exceptionDetails"].get("exception", {}).get("description", r["exceptionDetails"].get("text")))
                say("{:6.1f} s  eval {} -> {}".format(self.now(), args[0], json.dumps(shown) if not isinstance(shown, str) else shown))
                return
            say("{:6.1f} s  {} {}".format(self.now(), command, " ".join(str(a) for a in args)))
        except (RuntimeError, TimeoutError, ValueError) as e:
            say("{:6.1f} s  {} {} FAILED: {}".format(self.now(), command, " ".join(str(a) for a in args), e))


def verdicts(frames, requests):
    """What the game used, set against what the PS5's engine is documented to have."""
    uses, listeners = {}, {}
    for f in frames:
        for k, v in f.get("uses", {}).items():
            uses[k] = uses.get(k, 0) + v
        for k, v in f.get("listeners", {}).items():
            listeners[k] = listeners.get(k, 0) + v
    used = lambda prefix: any(k.startswith(prefix) for k in uses)
    rows = []

    def row(feature, used_text):
        state, text = ENGINE_HAS[feature]
        rows.append({"feature": feature, "used": used_text, "engine": state, "note": text})

    if used("canvas:webgl2") and not all("refused" in k for k in uses if k.startswith("canvas:webgl2")):
        row("webgl2", "a WebGL 2 context")
    if any(k in uses for k in ("canvas:webgl", "canvas:experimental-webgl")):
        row("webgl1", "a WebGL 1 context")
    if used("canvas:webgpu"):
        row("webgpu", "WebGPU asked for")
    if used("audio:AudioContext"):
        row("webaudio", "an AudioContext")
    if used("wasm:"):
        size = sum(f.get("wasmBytes", 0) for f in frames)
        row("wasm", "WebAssembly" + (" ({:.1f} MB given as bytes)".format(size / 1e6) if size >= 50000 else ""))
    if used("input:navigator.getGamepads") or listeners.get("gamepadconnected"):
        row("gamepad", "the Gamepad API")
    if used("input:requestPointerLock"):
        row("pointerlock", "Pointer Lock asked for")
    if used("screen:requestFullscreen"):
        row("fullscreen", "full screen asked for")
    touch = any(listeners.get(k) for k in ("touchstart", "touchmove", "touchend"))
    other = any(listeners.get(k) for k in ("keydown", "keyup", "mousedown", "mouseup", "mousemove", "click", "pointerdown", "pointermove", "pointerup"))
    if touch and not other:
        row("touch", "it listens for touches only: no key, mouse or pointer listener was added")
    if used("net:RTCPeerConnection") or used("media:getUserMedia"):
        row("webrtc", "WebRTC or a camera/microphone")
    if used("screen:orientation.lock"):
        row("orientation", "it asks to lock the screen's orientation")
    if used("net:Worker") or used("net:SharedWorker"):
        row("worker", "workers")
    if used("net:WebSocket"):
        row("websocket", "a WebSocket (" + ", ".join(sorted(set(h for f in frames for h in f.get("webSocketHosts", [])))) + ")")
    if used("storage:"):
        row("storage", "site storage (" + ", ".join(sorted(k.split(":", 1)[1] for k in uses if k.startswith("storage:"))) + ")")
    ogg = [r["url"] for r in requests if r["url"].split("?")[0].lower().endswith((".ogg", ".oga", ".opus")) or "ogg" in (r["mime"] or "")]
    if ogg:
        row("ogg", "{} Ogg sound file(s), the first {}".format(len(ogg), ogg[0][:120]))
    return rows, uses, listeners


def write_report(out, target, opened, args, probe, frames, browser_version, seconds):
    requests = sorted(probe.requests.values(), key=lambda r: r["t"])
    with open(os.path.join(out, "network.tsv"), "w", encoding="utf-8") as f:
        f.write("seconds\tmethod\tstatus\ttype\tbytes\tmime\terror\turl\n")
        for r in requests:
            f.write("{t}\t{method}\t{status}\t{type}\t{bytes}\t{mime}\t{error}\t{url}\n".format(**r))
    rows, uses, listeners = verdicts(frames, requests)
    hosts = {}
    for r in requests:
        h = host_of(r["url"]) or "(data or blob)"
        hosts.setdefault(h, [0, 0])
        hosts[h][0] += 1
        hosts[h][1] += r["bytes"]
    shots = [s for s in probe.shots if "colours" in s]
    blank = [s["file"] for s in shots if s["colours"] <= 2 and s["notBackground"] < 0.002]
    moving = [s for s in shots if s.get("changed", 0) > 0.002]
    fps = [s["fps"] for s in shots if "fps" in s and s["t"] > 4]
    report = {
        "probe": "crayon-probe " + VERSION, "target": tidy(target), "opened": opened, "browser": browser_version, "seconds": seconds,
        "size": list(args.size), "frames": frames, "features": rows, "pictures": probe.shots, "blankPictures": blank,
        "console": probe.counts, "exceptions": probe.exceptions, "failedRequests": probe.failed,
        "errorStatuses": [[r["status"], r["url"]] for r in requests if isinstance(r["status"], int) and r["status"] >= 400][:40], "dialogs": probe.dialogs,
        "navigations": probe.navigations, "crashed": probe.crashed, "loadError": probe.load_error,
        "warmUp": probe.warm, "domReady": probe.dom_ready, "loadEvent": probe.loaded, "lateSteps": probe.late_steps, "requests": len(requests), "bytes": sum(r["bytes"] for r in requests),
        "hosts": {h: {"requests": v[0], "bytes": v[1]} for h, v in hosts.items()}, "engine": ENGINE,
    }
    with open(os.path.join(out, "report.json"), "w", encoding="utf-8") as f:
        json.dump(report, f, indent=1)

    lines = ["crayon-probe {} — {}".format(VERSION, tidy(target)), "=" * 78, ""]
    lines.append("Opened {} for {} s at {}x{} in {}.".format(opened, seconds, args.size[0], args.size[1], browser_version))
    lines.append("The browser here draws WebGL in software (SwiftShader): its frame rate says nothing about the PS5's.")
    w = probe.warm or {}
    if w.get("ok"):
        lines.append("Before the clock ran, the browser took {} s to be ready ({} s of it starting WebGL){}.".format(
            w.get("seconds"), w.get("webglSeconds"), "" if w.get("webgl2") else "; IT HAS NO WebGL 2: a game that needs it shows nothing here"))
    elif w:
        lines.append("THE BROWSER HAS NO WebGL HERE ({}): a game that draws with it shows nothing in these pictures.".format(w.get("error", "no context")))
    lines.append("")
    lines.append("What happened")
    if probe.loaded is not None or probe.dom_ready is not None:
        lines.append("  the page: its document was ready at {} s, its load event came at {} s".format(
            probe.dom_ready if probe.dom_ready is not None else "?", probe.loaded if probe.loaded is not None else "? (not within the run)"))
    late = [s for s in probe.shots if s.get("late")]
    if late or probe.late_steps:
        lines.append("  LATE: {} picture(s) and {} step(s) ran more than a second after their time (a busy machine, or a page that".format(len(late), probe.late_steps))
        lines.append("  holds the browser up); the times in probe.log are when things really happened")
    if probe.load_error:
        lines.append("  THE PAGE DID NOT LOAD: {} (is this machine allowed to reach it?)".format(probe.load_error))
    lines.append("  pictures: {} taken; {} blank (one colour){}; {} of {} changed from the one before".format(
        len(probe.shots), len(blank), ": " + ", ".join(blank[:6]) if blank else "", len(moving), max(len(shots) - 1, 0)))
    if fps and max(fps) > 0:
        lines.append("  the page's frame loop: {:.0f} to {:.0f} frames a second here (requestAnimationFrame calls)".format(min(fps), max(fps)))
    elif fps:
        lines.append("  the page ran no frame loop (requestAnimationFrame was not called after the first seconds)")
    draws = [s["drawsPerFrame"] for s in shots if s.get("drawsPerFrame")]
    tris = [s["trisPerFrame"] for s in shots if s.get("trisPerFrame")]
    if draws:
        lines.append("  WebGL: up to {:.0f} draw calls and {:.0f} triangles a frame (the same on any engine)".format(max(draws), max(tris) if tris else 0))
    if probe.crashed:
        lines.append("  THE PAGE'S PROCESS ENDED before the time was up (out of memory, or the browser's own fault)")
    lines.append("  console: {} error(s), {} warning(s); {} uncaught exception(s); {} request(s) failed".format(
        probe.counts["error"], probe.counts["warning"], probe.counts["exception"], probe.counts["failed"]))
    for e in probe.exceptions[:8]:
        lines.append("    exception: " + e)
    for e in probe.failed[:8]:
        lines.append("    failed: " + e)
    refused = [r for r in requests if isinstance(r["status"], int) and r["status"] >= 400]
    if refused:
        lines.append("  {} request(s) answered with an error status:".format(len(refused)))
        for r in refused[:8]:
            lines.append("    {} {}".format(r["status"], r["url"][:160]))
    for d in probe.dialogs[:4]:
        lines.append("    dialog: " + d)
    if len(probe.navigations) > 1:
        lines.append("  the page went to: " + " -> ".join(u[:80] for _, u in probe.navigations[:6]))
    lines.append("  network: {} request(s), {:.1f} MB; hosts: {}".format(
        len(requests), report["bytes"] / 1e6, ", ".join("{} ({})".format(h, v[0]) for h, v in sorted(hosts.items(), key=lambda kv: -kv[1][0])[:10])))
    lines.append("")
    lines.append("What the game is made of")
    if not frames:
        lines.append("  (no frame of the page answered: it did not load, or it closed)")
    for f in frames:
        lines.append("  {} {}".format("page  " if f.get("top") else "frame ", f.get("url", "")[:110]))
        if f.get("libraries"):
            lines.append("    libraries: " + ", ".join("{} {}".format(k, v) for k, v in sorted(f["libraries"].items())))
        if f.get("contexts"):
            lines.append("    canvas contexts asked for: " + ", ".join(c.get("type", "?") for c in f["contexts"][:8]))
        gl = f.get("gl")
        if gl:
            a = gl.get("attributes") or {}
            lines.append("    {} ({}); antialias {}, alpha {}, preserveDrawingBuffer {}, powerPreference {}".format(
                gl.get("version"), gl.get("glsl"), a.get("antialias"), a.get("alpha"), a.get("preserveDrawingBuffer"), a.get("powerPreference")))
        if f.get("extensions"):
            lines.append("    WebGL extensions asked for: " + ", ".join(sorted(f["extensions"])))
        if f.get("uses"):
            lines.append("    used: " + ", ".join("{} x{}".format(k, v) for k, v in sorted(f["uses"].items())))
        if f.get("listeners"):
            lines.append("    listens for: " + ", ".join(sorted(f["listeners"])))
        if f.get("audioStates"):
            lines.append("    AudioContext: " + ", ".join(f["audioStates"]))
        shown = ["{}x{} shown at {}".format(c["width"], c["height"], c["shownAt"]) for c in f.get("canvases", [])]
        if shown:
            lines.append("    canvases at the end: " + "; ".join(shown) + "; viewport {}".format(f.get("viewport")))
    lines.append("")
    lines.append("Against the PS5's web engine — " + ENGINE)
    lines.append("  (yes: documented as working; slow / no: documented so; ?: not documented either way)")
    if not rows:
        lines.append("  nothing the probe tracks was used")
    order = {"no": 0, "slow": 1, "?": 2, "yes": 3}
    for r in sorted(rows, key=lambda r: order.get(r["engine"], 9)):
        lines.append("  [{:4s}] {} — {}".format(r["engine"], r["used"], r["note"]))
    lines.append("")
    lines.append("Not checked here: the PS5's speed, its engine's own bugs, and the controller. Only a run on")
    lines.append("the console shows those. This says what the game asks of a browser, and what it does in Chrome.")
    with open(os.path.join(out, "report.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    return lines


def parse_args(argv):
    class A:
        pass
    a = A()
    a.every, a.size, a.browser, a.ua, a.no_sandbox, a.permission, a.keep_profile = 2.0, (1920, 1080), None, None, False, False, False
    plain, i = [], 0
    while i < len(argv):
        w = argv[i]
        if w in ("--every", "--size", "--browser", "--ua"):
            if i + 1 >= len(argv):
                raise SystemExit("error: {} needs a value".format(w))
            v = argv[i + 1]
            if w == "--every":
                a.every = max(0.5, float(v))
            elif w == "--size":
                a.size = tuple(int(n) for n in v.lower().split("x"))
                if len(a.size) != 2 or not (160 <= a.size[0] <= 7680 and 120 <= a.size[1] <= 4320):
                    raise SystemExit("error: --size WxH, like 1920x1080")
            elif w == "--browser":
                a.browser = v
            else:
                a.ua = v
            i += 2
            continue
        if w == "--no-sandbox":
            a.no_sandbox = True
        elif w == "--i-have-permission":
            a.permission = True
        elif w == "--keep-profile":
            a.keep_profile = True
        elif w in ("-h", "--help"):
            with open(os.path.abspath(__file__), encoding="utf-8") as f:
                print("".join(line[2:] if line.startswith("# ") else line[1:] for line in f.read().split("import base64")[0].splitlines(True)[1:]))
            raise SystemExit(0)
        elif w.startswith("--"):
            raise SystemExit("error: unknown option {}".format(w))
        else:
            plain.append(w)
        i += 1
    if len(plain) < 2 or len(plain) > 4:
        raise SystemExit("usage: crayon_probe.py <address | folder | file.html> <out folder> [seconds] [script] [--every S] [--size WxH] ... (--help)")
    a.target, a.out = plain[0], plain[1]
    try:
        a.seconds = float(plain[2]) if len(plain) > 2 else 30.0
    except ValueError:
        raise SystemExit("error: {!r} is not a number of seconds (the order is: what to open, the out folder, seconds, script)".format(plain[2]))
    if not 1 <= a.seconds <= 3600:
        raise SystemExit("error: between 1 and 3600 seconds")
    try:
        a.script = parse_script(plain[3]) if len(plain) > 3 else []
    except ValueError as e:
        raise SystemExit("error: " + str(e))
    return a


def main(argv):
    args = parse_args(argv)
    out = os.path.abspath(args.out)
    os.makedirs(out, exist_ok=True)
    for name in os.listdir(out):
        if name.endswith(".png") or name in ("probe.log", "console.log", "network.tsv", "report.json", "report.txt", "error.txt", "browser.log"):
            os.remove(os.path.join(out, name))
    say.log = open(os.path.join(out, "probe.log"), "w", encoding="utf-8")
    atexit.register(tidy_files, out)      # however the probe ends
    say("crayon-probe {}: {} for {} s, a picture every {} s, {}x{}".format(VERSION, args.target, args.seconds, args.every, args.size[0], args.size[1]))

    # what to open
    server, target = None, args.target
    if target.lower().startswith(("http://", "https://")):
        opened = target
        host = host_of(target)
        if host == "usecrayon.ai" or host.endswith(".usecrayon.ai"):
            if not args.permission:
                raise SystemExit(
                    "error: {} is Crayon's site. Its terms (effective 14 October 2026, section 8) do not allow access by automated means "
                    "Crayon has not approved, and this probe is one.\n  - Probe your own game from a folder: an export, or its files saved from "
                    "your account.\n  - Or ask Crayon (its terms give a contact address); with their yes, add --i-have-permission.".format(host))
            say("Crayon's site, with --i-have-permission: you have said Crayon approved this")
        elif host not in ("127.0.0.1", "localhost", "[::1]"):
            say("a page on the web ({}): probe only pages you may automate".format(host))
    else:
        path = os.path.abspath(target)
        if os.path.isdir(path):
            folder = path
            pages = [n for n in ("index.html", "index.htm") if os.path.isfile(os.path.join(folder, n))] or sorted(n for n in os.listdir(folder) if n.lower().endswith((".html", ".htm")))
            if not pages:
                raise SystemExit("error: no .html page in {}".format(folder))
            page = pages[0]
        elif os.path.isfile(path):
            folder, page = os.path.dirname(path), os.path.basename(path)
        else:
            raise SystemExit("error: {} is not an address (http://, https://), a folder or a file".format(target))
        server, port = serve_folder(folder)
        opened = "http://127.0.0.1:{}/{}".format(port, urllib.parse.quote(page))
        say("{} served from 127.0.0.1:{} (this machine only)".format(folder, port))

    browser = find_browser(args.browser)
    try:
        browser_version = subprocess.run([browser, "--version"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=20).stdout.decode().strip() or browser
    except (OSError, subprocess.SubprocessError):
        browser_version = browser
    say("browser: {} ({})".format(browser_version, browser))
    profile = os.path.join(out, "browser-profile")
    shutil.rmtree(profile, ignore_errors=True)
    os.makedirs(profile)
    proc, port = start_browser(browser, profile, args.size, args.no_sandbox, args.ua, os.path.join(out, "browser.log"))
    probe = Probe(out, args.every, args.size)
    frames, ws = [], None
    try:
        ws = WebSocket(page_socket(port))
        dev = Devtools(ws, probe.on_event)
        probe.dev = dev
        for domain in ("Page", "Runtime", "Log", "Network"):
            dev.call(domain + ".enable")
        dev.call("Emulation.setDeviceMetricsOverride", {"width": args.size[0], "height": args.size[1], "deviceScaleFactor": 1, "mobile": False})
        probe.warm = warm_up(dev)
        w = probe.warm
        if w.get("ok"):
            say("the browser is ready after {} s (its WebGL took {} s to start: {}{})".format(
                w["seconds"], w["webglSeconds"], w.get("version", "?"), "" if w.get("webgl2") else "; NO WebGL 2 in this browser"))
        else:
            say("the browser has no WebGL here ({}): a game that draws with it will show nothing".format(w.get("error", "no context")))
        dev.call("Page.addScriptToEvaluateOnNewDocument", {"source": CENSUS_JS})
        went = dev.call("Page.navigate", {"url": opened}, timeout=120)
        probe.t0 = time.time()   # the clock: from when the page is on its way in
        say("asked for {}".format(opened))
        if went.get("errorText"):
            probe.load_error = went["errorText"]
            say("the page did not load: {}".format(went["errorText"]))
        # Pictures and steps, one schedule by time (a picture before a step of the same moment).
        schedule = [(i * args.every, 0, None) for i in range(int(args.seconds / args.every + 1e-9) + 1)]
        for at, command, a in args.script:
            if at <= args.seconds:
                schedule.append((at, 1, (command, a)))
            else:
                say("script step at {} s left out: the run is {} s long".format(at, args.seconds))
        schedule.sort(key=lambda e: (e[0], e[1]))
        while True:
            now = probe.now()
            if probe.pending_dialog:
                probe.pending_dialog = False
                try:
                    dev.call("Page.handleJavaScriptDialog", {"accept": True}, timeout=5)
                except (RuntimeError, TimeoutError):
                    pass
            if probe.crashed:
                say("{:6.1f} s  the page's process ended: stopping here".format(now))
                break
            if schedule and schedule[0][0] <= now:
                at, kind, what = schedule.pop(0)
                if kind == 0:
                    # several pictures overdue in a row: the newest of them is the one taken
                    while schedule and schedule[0][1] == 0 and schedule[0][0] <= now:
                        at = schedule.pop(0)[0]
                    probe.shot("t{:04d}".format(int(at)) if at == int(at) else "t{:06.1f}".format(at), late=now - at)
                else:
                    probe.step(at, what[0], what[1])
                continue
            if now >= args.seconds or now >= args.seconds * 3 + 120:
                break
            due = min(schedule[0][0] if schedule else args.seconds, args.seconds)
            dev.pump(max(0.02, min(due - now, 0.5)))
        for text in probe.every_frame("window.__crayonProbe ? __crayonProbe.report() : null"):
            try:
                frames.append(json.loads(text))
            except ValueError:
                pass
        frames.sort(key=lambda f: (not f.get("top"), f.get("url", "")))
        probe.shot("end", facts=False)
    finally:
        if ws:
            ws.close()
        stop_browser(proc)
        if server:
            server.shutdown()
            server.server_close()
        probe.console.close()
        if not args.keep_profile:
            shutil.rmtree(profile, ignore_errors=True)
    lines = write_report(out, args.target, opened, args, probe, frames, browser_version, args.seconds)
    say("done: {} picture(s), report.txt:".format(len(probe.shots)))
    for line in lines[2:]:
        say("  " + line)
    say.log.close()
    say.log = None
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SystemExit as e:
        if say.log:
            if e.code not in (0, None):
                say.log.write("{}\n".format(tidy(str(e.code))))
            say.log.close()
            say.log = None
        if isinstance(e.code, str):      # an error's text says ~ for the home folder as the rest does
            sys.stderr.write(tidy(e.code) + "\n")
            sys.exit(1)
        raise
    except BaseException:  # the probe's own failure: kept for whoever reads the folder
        text = tidy(traceback.format_exc())
        sys.stderr.write(text)
        try:
            out = [a for a in sys.argv[1:] if not a.startswith("--")][1]
            with open(os.path.join(out, "error.txt"), "w") as f:
                f.write(text)
        except (IndexError, OSError):
            pass
        sys.exit(1)
