//! PS5_RUFFLE_WEB_V1 — web games: a link in the games folder, played in the web engine.
//!
//! 1.000.039. A web game (a Crayon game from app.usecrayon.ai, or any page that wants WebGL 2, Web
//! Audio and a JavaScript JIT) is not a file Ruffle or DirPlayer can play: it needs a browser
//! engine. One exists for jailbroken consoles, BrowserPS5 RN (github.com/ramalhoboss/BrowserPS5,
//! GPL-3.0-or-later: WebKit on the same RADV driver this title draws with), a title of its own
//! (PPSA97024). So a web game here is a small text file with its address, listed among the games
//! (src/menu.rs, `Kind::Web`); playing it hands the console over to that engine and Ruffle5 closes:
//!
//!   1. the request (the address, the name, which keys the controller should be) is written to
//!      `/data/ruffle5/web/request.txt`;
//!   2. `web/r5web.elf` (web/r5web.c, shipped in the title's folder) is sent to the console's payload
//!      loader on 127.0.0.1:9021, the loader the engine itself needs at every start. A title can
//!      neither start a program nor see /user, where the engine keeps its settings; a payload can;
//!   3. the helper answers in `ack.txt`: yes, or why not (the engine, PPSA97024, is not installed;
//!      it has an update waiting; ...). On a yes Ruffle5 saves and closes, as on Circle held;
//!   4. the helper points the engine at the game, opens it, waits, puts the engine's settings back
//!      and opens Ruffle5 again (web/r5web.c says how, and why it waits where it does).
//!
//! A link file is `<name>.url` (or `.weblink`), in the games folder or a folder of its own with a
//! cover.png:
//!
//!     https://app.usecrayon.ai/play/76dbd04f-0684-4486-8cc4-eae0585295e8
//!
//! is enough. It may say more, one `key = value` a line: `title`, `keys` (arrows, wasd or off: what
//! the controller is for the site the first time, the engine's "Controller as keyboard") and
//! `fullscreen` (off: the page is not asked to take the whole screen). A Windows Internet shortcut
//! (`[InternetShortcut]`, `URL=...`) is read too.
//!
//! Nothing in this file needs more than std, so its tests run anywhere; the console's way of
//! opening a socket is handed in (`r5net::http::tcp_connect`).
// SPDX-License-Identifier: GPL-3.0-or-later

use std::io::Write;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4, TcpStream};
use std::path::Path;
use std::time::{Duration, Instant};

/// The console's payload loader (elfldr; etaHEN starts one).
pub const LOADER_PORT: u16 = 9021;
/// The largest link file read, and the longest address the engine's settings take.
const LINK_MAX: u64 = 16 * 1024;
const URL_MAX: usize = 1000;

/// What the controller is for the game's site, the first time (the engine's presets).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Keys {
    Arrows,
    Wasd,
    /// The site's keys are left as the engine has them.
    Off,
}

impl Keys {
    fn word(self) -> &'static str {
        match self {
            Keys::Arrows => "arrows",
            Keys::Wasd => "wasd",
            Keys::Off => "off",
        }
    }
}

/// A link file, read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Link {
    pub url: String,
    pub title: Option<String>,
    pub keys: Keys,
    pub fullscreen: bool,
}

/// A file the menu lists as a web game.
pub fn is_link(file_name: &str) -> bool {
    let lower = file_name.to_ascii_lowercase();
    !lower.starts_with('.') && (lower.ends_with(".url") || lower.ends_with(".weblink"))
}

/// An address the engine takes as a page to start on (its settings: http or https, one line,
/// under 1024 bytes) and that names a host. The helper checks the same (web/r5web.c, url_ok).
pub fn check_url(url: &str) -> Result<(), String> {
    let rest = url.strip_prefix("https://").or_else(|| url.strip_prefix("http://")).ok_or_else(|| "the address must start with https:// or http://".to_string())?;
    if url.len() >= URL_MAX {
        return Err(format!("the address is {} bytes long (the web engine takes under {URL_MAX})", url.len()));
    }
    if let Some(c) = url.chars().find(|c| *c <= ' ' || *c == '\u{7f}' || "\"<>\\".contains(*c)) {
        return Err(format!("the address has a character that cannot be in one ({c:?})"));
    }
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    if host.is_empty() || host.contains('@') || !host.as_bytes()[0].is_ascii_alphanumeric() {
        return Err("the address names no site".to_string());
    }
    Ok(())
}

/// The address's site, lower case, without a port ("app.usecrayon.ai").
pub fn host_of(url: &str) -> Option<String> {
    check_url(url).ok()?;
    let rest = url.split_once("://")?.1;
    let host = rest.split(['/', '?', '#', ':']).next()?;
    if host.is_empty() || !host.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-') {
        return None;
    }
    Some(host.to_ascii_lowercase())
}

/// A link file's text.
pub fn parse_link(text: &str) -> Result<Link, String> {
    let mut link = Link { url: String::new(), title: None, keys: Keys::Arrows, fullscreen: true };
    for line in text.trim_start_matches('\u{feff}').lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') || line.starts_with('[') {
            continue;
        }
        // an address on a line of its own (the first one counts)
        if line.starts_with("https://") || line.starts_with("http://") {
            if link.url.is_empty() {
                link.url = line.to_string();
            }
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        let value = value.trim();
        match key.trim().to_ascii_lowercase().as_str() {
            "url" | "address" | "link" => {
                if link.url.is_empty() {
                    link.url = value.to_string();
                }
            }
            "title" | "name" => {
                let title: String = value.chars().filter(|c| !c.is_control()).take(100).collect();
                link.title = Some(title).filter(|t| !t.is_empty());
            }
            "keys" => {
                link.keys = match value.to_ascii_lowercase().as_str() {
                    "wasd" => Keys::Wasd,
                    "off" | "none" | "no" | "0" => Keys::Off,
                    _ => Keys::Arrows,
                }
            }
            "fullscreen" | "full screen" => link.fullscreen = !matches!(value.to_ascii_lowercase().as_str(), "off" | "no" | "0" | "false"),
            _ => {}
        }
    }
    if link.url.is_empty() {
        return Err("no address in it (a line that starts with https://)".to_string());
    }
    check_url(&link.url)?;
    Ok(link)
}

/// The link file at `path`.
pub fn read_link(path: &str) -> Result<Link, String> {
    let size = std::fs::metadata(path).map_err(|e| format!("{path}: {e}"))?.len();
    if size > LINK_MAX {
        return Err(format!("{path}: {size} bytes is not a link file"));
    }
    let bytes = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
    parse_link(&String::from_utf8_lossy(&bytes)).map_err(|e| format!("{path}: {e}"))
}

/// What the helper reads (web/r5web.c, request_parse): a pair a line.
pub fn request_text(link: &Link, name: &str, nonce: &str, back: bool) -> String {
    let name: String = name.chars().map(|c| if c.is_control() { ' ' } else { c }).take(100).collect();
    format!(
        "r5web=1\nnonce={nonce}\nurl={}\nname={name}\nkeys={}\nfullscreen={}\nreturn={}\n",
        link.url,
        link.keys.word(),
        link.fullscreen as u8,
        back as u8
    )
}

/// Where things are on the console (and, in the tests, in a folder of their own).
#[derive(Clone, Debug)]
pub struct Console {
    /// Ruffle5's data folder, /data/ruffle5: the request and the answer go in its `web` folder.
    pub data: String,
    /// Where the helper may be: the title's own folder, as the title sees it and by its full path.
    pub helper: Vec<String>,
    pub loader: SocketAddr,
    /// How long the helper has to answer.
    pub ack_wait: Duration,
}

impl Console {
    pub fn ps5(data: &str, app: &str) -> Console {
        Console {
            data: data.to_string(),
            helper: vec![format!("{app}/web/r5web.elf"), "/data/homebrew/PPSA99620/web/r5web.elf".to_string()],
            loader: SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::LOCALHOST, LOADER_PORT)),
            ack_wait: Duration::from_secs(12),
        }
    }

    fn web(&self, name: &str) -> String {
        format!("{}/web/{name}", self.data)
    }
}

fn nonce() -> String {
    let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    format!("r{t:x}")
}

/// The helper's bytes, and where they were.
fn read_helper(console: &Console) -> Result<(Vec<u8>, String), String> {
    let mut tried = Vec::new();
    for path in &console.helper {
        match std::fs::read(path) {
            Ok(bytes) if bytes.len() > 64 && bytes.starts_with(b"\x7fELF") && bytes.len() < 16 * 1024 * 1024 => return Ok((bytes, path.clone())),
            Ok(bytes) => tried.push(format!("{path} is not a program ({} bytes)", bytes.len())),
            Err(e) => tried.push(format!("{path}: {e}")),
        }
    }
    Err(format!("the web helper is missing: copy this build's web folder into /data/homebrew/PPSA99620/\n{}", tried.join("; ")))
}

/// All of the helper to the payload loader, as a payload sender does: the bytes, then the
/// connection closed.
fn send_helper<C>(console: &Console, elf: &[u8], connect: &C) -> Result<(), String>
where
    C: Fn(&SocketAddr, Duration) -> std::io::Result<TcpStream>,
{
    let port = console.loader.port();
    let mut tcp = connect(&console.loader, Duration::from_secs(3))
        .map_err(|e| format!("no payload loader answers on port {port}: web games need the one the web engine needs (etaHEN's ELF loader)\n{e}"))?;
    let _ = tcp.set_write_timeout(Some(Duration::from_secs(5)));
    tcp.write_all(elf).and_then(|_| tcp.flush()).map_err(|e| format!("the payload loader on port {port} did not take the web helper\n{e}"))?;
    Ok(())
}

/// Hands the console over to the web engine for the game in the link file at `link_path`.
/// `Ok`: the helper has it (the lines are for the log) and Ruffle5 must close now, so that the
/// engine can be opened. `Err`: why not — its first line for the screen, a second (if any) with
/// the detail for the log; nothing has changed.
pub fn hand_off<C>(console: &Console, link_path: &str, name: &str, connect: C) -> Result<Vec<String>, String>
where
    C: Fn(&SocketAddr, Duration) -> std::io::Result<TcpStream>,
{
    let mut lines = Vec::new();
    let link = read_link(link_path)?;
    // (Whether the engine is installed is the helper's to say, in its answer: a title may not be
    // able to see another title's folder, and a wrong "not installed" here would end it all.)
    let (elf, helper_path) = read_helper(console)?;
    let web_dir = format!("{}/web", console.data);
    std::fs::create_dir_all(&web_dir).map_err(|e| format!("{web_dir}: {e}"))?;
    let nonce = nonce();
    let (request, ack) = (console.web("request.txt"), console.web("ack.txt"));
    let _ = std::fs::remove_file(&ack);
    let fresh = format!("{request}.new");
    std::fs::write(&fresh, request_text(&link, name, &nonce, true)).and_then(|_| std::fs::rename(&fresh, &request)).map_err(|e| format!("{request}: {e}"))?;
    lines.push(format!("{name}: {} (keys {}, full screen {}); helper {helper_path}, {} bytes", link.url, link.keys.word(), link.fullscreen, elf.len()));
    if let Err(e) = send_helper(console, &elf, &connect) {
        let _ = std::fs::remove_file(&request);
        return Err(e);
    }
    // The helper's answer: it checks what only it can see before Ruffle5 closes.
    let asked = Instant::now();
    loop {
        if let Ok(text) = std::fs::read_to_string(&ack) {
            let get = |key: &str| text.lines().find_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix('=')));
            if get("nonce") == Some(nonce.as_str()) && get("ok").is_some() {
                let _ = std::fs::remove_file(&ack);
                if get("ok") == Some("1") {
                    lines.push(format!("the helper answered after {} ms: it opens the web engine once Ruffle5 has closed", asked.elapsed().as_millis()));
                    return Ok(lines);
                }
                return Err(get("why").filter(|w| !w.is_empty()).unwrap_or("the web helper refused (see /data/ruffle5/web/r5web.log)").to_string());
            }
        }
        if asked.elapsed() >= console.ack_wait {
            let _ = std::fs::remove_file(&request);
            return Err(format!("the payload loader took the web helper, but it did not answer in {} s\nits log, if it started: /data/ruffle5/web/r5web.log", console.ack_wait.as_secs()));
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// At the start: a hand-off that never finished (the console lost power with the engine open) left
/// `web/restore.txt`; the helper, sent with no request, puts the engine's settings back.
pub fn recover<C>(console: &Console, connect: C) -> Option<String>
where
    C: Fn(&SocketAddr, Duration) -> std::io::Result<TcpStream>,
{
    if !Path::new(&console.web("restore.txt")).is_file() {
        return None;
    }
    let _ = std::fs::remove_file(console.web("request.txt"));
    Some(match read_helper(console).and_then(|(elf, _)| send_helper(console, &elf, &connect)) {
        Ok(()) => "web: a hand-off to the web engine did not finish last time: the helper was sent to put the engine's settings back".to_string(),
        Err(e) => format!("web: a hand-off to the web engine did not finish last time, and its settings could not be put back now: {e}"),
    })
}

/// The links Ruffle5 comes with, written into the games folder once (deleted, they stay deleted).
pub const SEEDS: [(&str, &str); 2] = [
    (
        "Crayon Arcade.url",
        "# A web game for Ruffle5: it plays in the web engine (BrowserPS5 RN) and comes back here.\n# Crayon's own list of games, to pick from with the cursor.\nurl = https://app.usecrayon.ai\ntitle = Crayon Arcade\nkeys = arrows\n",
    ),
    (
        "Goku - Four-Star Road.url",
        "# A web game for Ruffle5: it plays in the web engine (BrowserPS5 RN) and comes back here.\n# keys: arrows, wasd or off (what the controller is on this site, the first time)\nurl = https://app.usecrayon.ai/play/76dbd04f-0684-4486-8cc4-eae0585295e8\ntitle = Goku: Four-Star Road\nkeys = arrows\n",
    ),
];

/// Writes `SEEDS` into `games_dir` the first time 1.000.039 or later starts. What it did, for the log.
pub fn seed_links(games_dir: &str, data_dir: &str) -> Vec<String> {
    let marker = format!("{data_dir}/web/seeded-1");
    if Path::new(&marker).exists() {
        return Vec::new();
    }
    let mut lines = Vec::new();
    if let Err(e) = std::fs::create_dir_all(format!("{data_dir}/web")) {
        return vec![format!("web: {data_dir}/web: {e}")];
    }
    for (file, text) in SEEDS {
        let path = format!("{games_dir}/{file}");
        if Path::new(&path).exists() {
            continue;
        }
        match std::fs::write(&path, text) {
            Ok(()) => lines.push(format!("web: {path} written (a web game: a link, played in the web engine)")),
            Err(e) => lines.push(format!("web: {path}: {e}")),
        }
    }
    if let Err(e) = std::fs::write(&marker, "the links of 1.000.039 were written once\n") {
        lines.push(format!("web: {marker}: {e}"));
    }
    lines
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Read;
    use std::net::TcpListener;

    const GAME: &str = "https://app.usecrayon.ai/play/76dbd04f-0684-4486-8cc4-eae0585295e8";

    #[test]
    fn link_files_are_read() {
        let l = parse_link(GAME).unwrap();
        assert_eq!(l, Link { url: GAME.into(), title: None, keys: Keys::Arrows, fullscreen: true });
        let l = parse_link("\u{feff}# mine\r\n\r\nURL = https://a.example/x?y=1&z=2\r\nTitle =  A  Game \r\nkeys=WASD\r\nfullscreen = off\r\nother = 1\r\n").unwrap();
        assert_eq!(l, Link { url: "https://a.example/x?y=1&z=2".into(), title: Some("A  Game".into()), keys: Keys::Wasd, fullscreen: false });
        // a Windows Internet shortcut
        let l = parse_link("[InternetShortcut]\r\nURL=http://games.example/play\r\nIconIndex=0\r\n").unwrap();
        assert_eq!((l.url.as_str(), l.keys, l.fullscreen), ("http://games.example/play", Keys::Arrows, true));
        // the first address counts; keys = off
        let l = parse_link("https://one.example/\nhttps://two.example/\nkeys = off\n").unwrap();
        assert_eq!((l.url.as_str(), l.keys), ("https://one.example/", Keys::Off));
        for seed in SEEDS {
            let l = parse_link(seed.1).unwrap();
            assert_eq!(host_of(&l.url).as_deref(), Some("app.usecrayon.ai"), "{}", seed.0);
            assert!(l.title.is_some() && is_link(seed.0));
        }
        assert!(parse_link("").is_err());
        assert!(parse_link("# nothing\ntitle = x\n").unwrap_err().contains("no address"));
        assert!(parse_link("url = ftp://a.example/x\n").is_err());
        assert!(parse_link("url = file:///data/x.html\n").is_err());
        assert!(parse_link("url = javascript:alert(1)\n").is_err());
    }

    #[test]
    fn addresses_are_checked_as_the_helper_checks_them() {
        for good in [GAME, "http://a.b/", "https://x.io", "https://a.b:8443/p?q#r", "http://127.0.0.1/"] {
            assert!(check_url(good).is_ok(), "{good}");
        }
        for bad in ["", "a.b", "ftp://a.b/", "https://", "https:///x", "https://a.b/x y", "https://a.b/\nhome_kind=start", "https://user@a.b/", "https://a.b/\"x", "https://-a.b/"] {
            assert!(check_url(bad).is_err(), "{bad:?}");
        }
        assert!(check_url(&format!("https://a.b/{}", "x".repeat(1000))).is_err());
        assert_eq!(host_of("https://App.UseCrayon.ai:8443/play/x?y#z").as_deref(), Some("app.usecrayon.ai"));
        assert_eq!(host_of("https://a_b.c/"), None);
        assert_eq!(host_of("nothing"), None);
        assert!(is_link("Goku.url") && is_link("A B.URL") && is_link("x.weblink"));
        assert!(!is_link("x.swf") && !is_link(".url") && !is_link("url") && !is_link("x.url.txt"));
    }

    #[test]
    fn the_request_is_what_the_helper_reads() {
        let link = Link { url: GAME.into(), title: None, keys: Keys::Wasd, fullscreen: false };
        assert_eq!(request_text(&link, "Goku:\tFour-Star\nRoad", "r1f", true), format!("r5web=1\nnonce=r1f\nurl={GAME}\nname=Goku: Four-Star Road\nkeys=wasd\nfullscreen=0\nreturn=1\n"));
        let n = nonce();
        assert!(n.len() > 8 && n.chars().all(|c| c.is_ascii_alphanumeric()), "{n}");
    }

    struct Fake {
        root: std::path::PathBuf,
        console: Console,
    }

    /// A console in a folder: the helper, a link, and a loader that listens on a port of its own.
    fn fake(tag: &str) -> (Fake, TcpListener) {
        let root = std::env::temp_dir().join(format!("ruffle5-web-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let p = |s: &str| root.join(s).to_string_lossy().into_owned();
        std::fs::create_dir_all(p("homebrew/PPSA99620/web")).unwrap();
        std::fs::create_dir_all(p("data")).unwrap();
        std::fs::create_dir_all(p("games")).unwrap();
        let mut elf = b"\x7fELF".to_vec();
        elf.extend((0..40_000u32).map(|i| (i % 251) as u8));
        std::fs::write(p("homebrew/PPSA99620/web/r5web.elf"), &elf).unwrap();
        std::fs::write(p("games/Goku.url"), format!("{GAME}\ntitle = Goku\n")).unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let console = Console {
            data: p("data"),
            helper: vec![p("app0/web/r5web.elf"), p("homebrew/PPSA99620/web/r5web.elf")],
            loader: listener.local_addr().unwrap(),
            ack_wait: Duration::from_millis(1500),
        };
        (Fake { root, console }, listener)
    }

    /// The loader and the helper: takes the program, then answers the request as `answer` says.
    fn loader(listener: TcpListener, data: String, answer: Option<(u8, &'static str)>) -> std::thread::JoinHandle<(usize, String)> {
        std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            let mut got = Vec::new();
            s.read_to_end(&mut got).unwrap();
            let request = std::fs::read_to_string(format!("{data}/web/request.txt")).unwrap_or_default();
            if let Some((ok, why)) = answer {
                let nonce = request.lines().find_map(|l| l.strip_prefix("nonce=")).unwrap_or("").to_string();
                std::fs::write(format!("{data}/web/ack.txt"), format!("nonce={nonce}\nok={ok}\nwhy={why}\n")).unwrap();
            }
            (got.len(), request)
        })
    }

    fn std_connect(a: &SocketAddr, t: Duration) -> std::io::Result<TcpStream> {
        TcpStream::connect_timeout(a, t)
    }

    #[test]
    fn a_game_is_handed_over_when_the_helper_says_yes() {
        let (f, listener) = fake("yes");
        let link = f.root.join("games/Goku.url").to_string_lossy().into_owned();
        let t = loader(listener, f.console.data.clone(), Some((1, "")));
        let lines = hand_off(&f.console, &link, "Goku", std_connect).unwrap();
        let (sent, request) = t.join().unwrap();
        assert_eq!(sent, 40_004);
        assert!(request.starts_with("r5web=1\nnonce=r") && request.contains(&format!("\nurl={GAME}\nname=Goku\nkeys=arrows\nfullscreen=1\nreturn=1\n")), "{request}");
        assert!(lines.iter().any(|l| l.contains("the helper answered")), "{lines:?}");
        assert!(!f.root.join("data/web/ack.txt").exists());
        let _ = std::fs::remove_dir_all(&f.root);
    }

    #[test]
    fn the_helpers_no_is_what_the_screen_says() {
        let (f, listener) = fake("no");
        let link = f.root.join("games/Goku.url").to_string_lossy().into_owned();
        let t = loader(listener, f.console.data.clone(), Some((0, "BrowserPS5 RN has an update waiting")));
        assert_eq!(hand_off(&f.console, &link, "Goku", std_connect).unwrap_err(), "BrowserPS5 RN has an update waiting");
        t.join().unwrap();
        let _ = std::fs::remove_dir_all(&f.root);
    }

    #[test]
    fn what_is_missing_is_said_before_anything_is_sent() {
        // no helper
        let (f, _listener) = fake("nohelper");
        let link = f.root.join("games/Goku.url").to_string_lossy().into_owned();
        std::fs::remove_file(f.root.join("homebrew/PPSA99620/web/r5web.elf")).unwrap();
        assert!(hand_off(&f.console, &link, "Goku", std_connect).unwrap_err().contains("the web helper is missing"));
        let _ = std::fs::remove_dir_all(&f.root);
        // a link that is not one
        let (f, _listener) = fake("badlink");
        let bad = f.root.join("games/Bad.url").to_string_lossy().into_owned();
        std::fs::write(&bad, "title = nothing\n").unwrap();
        assert!(hand_off(&f.console, &bad, "Bad", std_connect).unwrap_err().contains("no address"));
        let _ = std::fs::remove_dir_all(&f.root);
        // no loader: the port is closed
        let (f, listener) = fake("noloader");
        let link = f.root.join("games/Goku.url").to_string_lossy().into_owned();
        drop(listener);
        let e = hand_off(&f.console, &link, "Goku", std_connect).unwrap_err();
        assert!(e.contains("no payload loader answers on port"), "{e}");
        assert!(!f.root.join("data/web/request.txt").exists(), "the request must not wait for a later helper");
        let _ = std::fs::remove_dir_all(&f.root);
        // a loader that takes it, and a helper that never answers
        let (f, listener) = fake("silent");
        let link = f.root.join("games/Goku.url").to_string_lossy().into_owned();
        let t = loader(listener, f.console.data.clone(), None);
        let e = hand_off(&f.console, &link, "Goku", std_connect).unwrap_err();
        assert!(e.contains("did not answer"), "{e}");
        assert!(!f.root.join("data/web/request.txt").exists());
        t.join().unwrap();
        let _ = std::fs::remove_dir_all(&f.root);
    }

    #[test]
    fn an_unfinished_hand_off_sends_the_helper_alone() {
        let (f, listener) = fake("recover");
        assert_eq!(recover(&f.console, std_connect), None);
        std::fs::create_dir_all(f.root.join("data/web")).unwrap();
        std::fs::write(f.root.join("data/web/restore.txt"), "r5web_journal=1\n").unwrap();
        std::fs::write(f.root.join("data/web/request.txt"), "old").unwrap();
        let t = loader(listener, f.console.data.clone(), None);
        let said = recover(&f.console, std_connect).unwrap();
        assert!(said.contains("the helper was sent"), "{said}");
        let (sent, request) = t.join().unwrap();
        assert_eq!((sent, request.as_str()), (40_004, ""));
        let _ = std::fs::remove_dir_all(&f.root);
    }

    #[test]
    fn the_links_are_written_once() {
        let (f, _listener) = fake("seed");
        let games = f.root.join("games").to_string_lossy().into_owned();
        let lines = seed_links(&games, &f.console.data);
        assert_eq!(lines.len(), 2, "{lines:?}");
        let arcade = f.root.join("games/Crayon Arcade.url");
        assert_eq!(read_link(&arcade.to_string_lossy()).unwrap().url, "https://app.usecrayon.ai");
        assert_eq!(read_link(&f.root.join("games/Goku - Four-Star Road.url").to_string_lossy()).unwrap().title.as_deref(), Some("Goku: Four-Star Road"));
        // deleted, it stays deleted
        std::fs::remove_file(&arcade).unwrap();
        assert!(seed_links(&games, &f.console.data).is_empty());
        assert!(!arcade.exists());
        let _ = std::fs::remove_dir_all(&f.root);
    }
}
