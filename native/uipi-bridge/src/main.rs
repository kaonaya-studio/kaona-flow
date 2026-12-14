//! Kaona Speech — pont de collage vers les fenêtres administrateur.
//!
//! Windows (UIPI) ignore le Ctrl+V qu'une application normale envoie à une fenêtre lancée
//! en administrateur. Ce programme tourne avec les droits élevés (tâche planifiée
//! `KaonaSpeechUIPIBridge`) et ne sait faire qu'une chose : envoyer Ctrl+V ou Ctrl+Shift+V
//! à une fenêtre élevée, sur demande du moteur local.
//!
//! Pourquoi un exécutable natif et pas Python ou .NET : la tâche tourne avec l'environnement
//! de l'utilisateur. Un interpréteur (PYTHON*, COR_PROFILER…) ou des fichiers du profil
//! chargés par un processus élevé donneraient les droits administrateur à n'importe quel
//! programme de la session. Ici : bibliothèque standard Rust, CRT statique, DLL système
//! seulement, installé dans Program Files (écriture réservée aux administrateurs).
//!
//! Ce qui reste vrai par conception : tout programme de la session peut lire le jeton du
//! moteur et remplir le presse-papiers, donc demander un collage dans une console admin.
//! Le pont refuse seulement les fenêtres non élevées.

#![cfg(windows)]
#![windows_subsystem = "windows"]
#![allow(non_snake_case, non_camel_case_types, clippy::upper_case_acronyms)]

use std::ffi::c_void;
use std::io::{Read, Write};
use std::net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream};
use std::time::Duration;

/// Port fixe en production. `KAONA_UIPI_TEST_PORT` n'est lu qu'à la compilation (tests).
const PORT: u16 = match option_env!("KAONA_UIPI_TEST_PORT") {
    Some(p) => parse_port(p),
    None => 18767,
};

const fn parse_port(s: &str) -> u16 {
    let b = s.as_bytes();
    let mut i = 0;
    let mut n: u32 = 0;
    while i < b.len() {
        assert!(b[i] >= b'0' && b[i] <= b'9');
        n = n * 10 + (b[i] - b'0') as u32;
        i += 1;
    }
    assert!(n > 1024 && n < 65536);
    n as u16
}

const MAX_HEAD: usize = 8192;
const MAX_BODY: usize = 1024;

// ───────────────────────────── Win32 ─────────────────────────────

type HANDLE = *mut c_void;
type HWND = isize;

const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
const TOKEN_QUERY: u32 = 0x0008;
const TOKEN_ELEVATION_CLASS: u32 = 20;
const ERROR_ACCESS_DENIED: u32 = 5;
const INPUT_KEYBOARD: u32 = 1;
const KEYEVENTF_EXTENDEDKEY: u32 = 0x0001;
const KEYEVENTF_KEYUP: u32 = 0x0002;
const VK_LSHIFT: u16 = 0xA0;
const VK_RSHIFT: u16 = 0xA1;
const VK_LCONTROL: u16 = 0xA2;
const VK_RCONTROL: u16 = 0xA3;
const VK_LMENU: u16 = 0xA4;
const VK_RMENU: u16 = 0xA5;
const VK_LWIN: u16 = 0x5B;
const VK_RWIN: u16 = 0x5C;
const VK_V: u16 = 0x56;
/// Même marque que le moteur : ses crochets clavier ignorent les touches qu'il injecte.
const KAONA_SELF_INJECT_TAG: usize = 0x4B41_4F4E;

#[repr(C)]
#[derive(Clone, Copy)]
struct KEYBDINPUT {
    wVk: u16,
    wScan: u16,
    dwFlags: u32,
    time: u32,
    dwExtraInfo: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct MOUSEINPUT {
    dx: i32,
    dy: i32,
    mouseData: u32,
    dwFlags: u32,
    time: u32,
    dwExtraInfo: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
union INPUT_UNION {
    ki: KEYBDINPUT,
    mi: MOUSEINPUT,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct INPUT {
    r#type: u32,
    u: INPUT_UNION,
}

#[link(name = "kernel32")]
extern "system" {
    fn OpenProcess(access: u32, inherit: i32, pid: u32) -> HANDLE;
    fn GetCurrentProcess() -> HANDLE;
    fn GetCurrentProcessId() -> u32;
    fn GetCurrentThreadId() -> u32;
    fn CloseHandle(h: HANDLE) -> i32;
    fn GetLastError() -> u32;
    fn SetDllDirectoryW(path: *const u16) -> i32;
}

#[link(name = "advapi32")]
extern "system" {
    fn OpenProcessToken(process: HANDLE, access: u32, token: *mut HANDLE) -> i32;
    fn GetTokenInformation(token: HANDLE, class: u32, info: *mut c_void, len: u32, ret: *mut u32) -> i32;
}

#[link(name = "user32")]
extern "system" {
    fn IsWindow(hwnd: HWND) -> i32;
    fn GetAncestor(hwnd: HWND, flags: u32) -> HWND;
    fn GetForegroundWindow() -> HWND;
    fn SetForegroundWindow(hwnd: HWND) -> i32;
    fn BringWindowToTop(hwnd: HWND) -> i32;
    fn GetWindowThreadProcessId(hwnd: HWND, pid: *mut u32) -> u32;
    fn AttachThreadInput(attach: u32, to: u32, on: i32) -> i32;
    fn GetAsyncKeyState(vk: i32) -> i16;
    fn SendInput(count: u32, inputs: *const INPUT, size: i32) -> u32;
}

/// `Some(true)` : jeton élevé. `None` : accès refusé (processus plus privilégié que nous).
fn token_elevated(process: HANDLE) -> Option<bool> {
    unsafe {
        let mut tok: HANDLE = std::ptr::null_mut();
        if OpenProcessToken(process, TOKEN_QUERY, &mut tok) == 0 {
            return if GetLastError() == ERROR_ACCESS_DENIED { None } else { Some(false) };
        }
        let mut elevated: u32 = 0;
        let mut ret: u32 = 0;
        let ok = GetTokenInformation(
            tok,
            TOKEN_ELEVATION_CLASS,
            &mut elevated as *mut u32 as *mut c_void,
            std::mem::size_of::<u32>() as u32,
            &mut ret,
        );
        CloseHandle(tok);
        Some(ok != 0 && elevated != 0)
    }
}

fn self_elevated() -> bool {
    token_elevated(unsafe { GetCurrentProcess() }).unwrap_or(false)
}

/// Vrai si la fenêtre appartient à un processus élevé (ou inaccessible, donc plus privilégié).
fn hwnd_elevated(hwnd: HWND) -> bool {
    unsafe {
        let mut pid: u32 = 0;
        GetWindowThreadProcessId(hwnd, &mut pid);
        if pid == 0 {
            return false;
        }
        let proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if proc.is_null() {
            return GetLastError() == ERROR_ACCESS_DENIED;
        }
        let res = token_elevated(proc);
        CloseHandle(proc);
        res.unwrap_or(true)
    }
}

fn force_foreground(target: HWND) {
    unsafe {
        let fg = GetForegroundWindow();
        if fg == target {
            return;
        }
        let cur = GetCurrentThreadId();
        let fg_tid = if fg != 0 { GetWindowThreadProcessId(fg, std::ptr::null_mut()) } else { 0 };
        let tgt_tid = GetWindowThreadProcessId(target, std::ptr::null_mut());
        if fg_tid != 0 && fg_tid != cur {
            AttachThreadInput(cur, fg_tid, 1);
        }
        if tgt_tid != 0 && tgt_tid != cur {
            AttachThreadInput(cur, tgt_tid, 1);
        }
        SetForegroundWindow(target);
        BringWindowToTop(target);
        if fg_tid != 0 && fg_tid != cur {
            AttachThreadInput(cur, fg_tid, 0);
        }
        if tgt_tid != 0 && tgt_tid != cur {
            AttachThreadInput(cur, tgt_tid, 0);
        }
    }
    std::thread::sleep(Duration::from_millis(20));
}

fn key(vk: u16, up: bool) -> INPUT {
    let mut flags = if up { KEYEVENTF_KEYUP } else { 0 };
    if vk == VK_RCONTROL || vk == VK_RMENU {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    INPUT {
        r#type: INPUT_KEYBOARD,
        u: INPUT_UNION {
            ki: KEYBDINPUT { wVk: vk, wScan: 0, dwFlags: flags, time: 0, dwExtraInfo: KAONA_SELF_INJECT_TAG },
        },
    }
}

fn send(seq: &[INPUT]) -> bool {
    if seq.is_empty() {
        return true;
    }
    let sent = unsafe { SendInput(seq.len() as u32, seq.as_ptr(), std::mem::size_of::<INPUT>() as i32) };
    sent as usize == seq.len()
}

/// Envoie Ctrl+V (ou Ctrl+Shift+V) à `hwnd`. Rien d'autre : aucun texte, aucune autre touche.
fn paste_into(hwnd: HWND, ctrl_shift_v: bool) -> bool {
    // `hwnd` peut être un contrôle : au premier plan, on trouve sa fenêtre racine (GA_ROOT).
    let root = match unsafe { GetAncestor(hwnd, 2) } {
        0 => hwnd,
        r => r,
    };
    force_foreground(root);
    if unsafe { GetForegroundWindow() } != root {
        return false; // on ne colle jamais dans une autre fenêtre que celle demandée
    }
    let mods = [VK_LCONTROL, VK_RCONTROL, VK_LSHIFT, VK_RSHIFT, VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN];
    let held: Vec<INPUT> = mods
        .iter()
        .filter(|&&vk| unsafe { GetAsyncKeyState(vk as i32) } as u16 & 0x8000 != 0)
        .map(|&vk| key(vk, true))
        .collect();
    if !held.is_empty() {
        send(&held);
        std::thread::sleep(Duration::from_millis(10));
    }
    let mut seq = vec![key(VK_LCONTROL, false)];
    if ctrl_shift_v {
        seq.push(key(VK_LSHIFT, false));
    }
    seq.push(key(VK_V, false));
    seq.push(key(VK_V, true));
    if ctrl_shift_v {
        seq.push(key(VK_LSHIFT, true));
    }
    seq.push(key(VK_LCONTROL, true));
    send(&seq)
}

// ───────────────────────────── Jeton ─────────────────────────────

/// Jeton du moteur (`%LOCALAPPDATA%\KaonaSpeech\engine-token`). Pas de variable de
/// substitution du chemin : seul l'emplacement standard est lu.
fn engine_token() -> Option<Vec<u8>> {
    let base = std::env::var_os("LOCALAPPDATA")?;
    let path = std::path::Path::new(&base).join("KaonaSpeech").join("engine-token");
    let meta = std::fs::metadata(&path).ok()?;
    if !meta.is_file() || meta.len() > 512 {
        return None;
    }
    let raw = std::fs::read(&path).ok()?;
    let tok: Vec<u8> = raw.into_iter().filter(|b| b.is_ascii_graphic()).collect();
    if tok.len() < 16 {
        None
    } else {
        Some(tok)
    }
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b) {
        diff |= x ^ y;
    }
    diff == 0
}

// ───────────────────────────── HTTP minimal ─────────────────────────────

struct Request {
    method: String,
    path: String,
    host: String,
    token: Vec<u8>,
    has_origin: bool,
    body: Vec<u8>,
}

fn read_request(stream: &mut TcpStream) -> Option<Request> {
    let mut buf: Vec<u8> = Vec::with_capacity(1024);
    let mut chunk = [0u8; 1024];
    let head_end = loop {
        if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
            break pos;
        }
        if buf.len() > MAX_HEAD {
            return None;
        }
        let n = stream.read(&mut chunk).ok()?;
        if n == 0 {
            return None;
        }
        buf.extend_from_slice(&chunk[..n]);
    };
    let head = std::str::from_utf8(&buf[..head_end]).ok()?.to_owned();
    let mut lines = head.split("\r\n");
    let mut first = lines.next()?.split(' ');
    let method = first.next()?.to_owned();
    let path = first.next()?.to_owned();

    let mut host = String::new();
    let mut token = Vec::new();
    let mut has_origin = false;
    let mut content_length: usize = 0;
    for line in lines {
        let (name, value) = line.split_once(':')?;
        let value = value.trim();
        match name.trim().to_ascii_lowercase().as_str() {
            "host" => host = value.to_ascii_lowercase(),
            "x-kaona-token" => token = value.as_bytes().to_vec(),
            "origin" => has_origin = true,
            "content-length" => content_length = value.parse().ok()?,
            "transfer-encoding" => return None,
            _ => {}
        }
    }
    if content_length > MAX_BODY {
        return None;
    }
    let mut body = buf[head_end + 4..].to_vec();
    while body.len() < content_length {
        let n = stream.read(&mut chunk).ok()?;
        if n == 0 {
            return None;
        }
        body.extend_from_slice(&chunk[..n]);
    }
    body.truncate(content_length);
    Some(Request { method, path, host, token, has_origin, body })
}

fn respond(stream: &mut TcpStream, code: u16, json: &str) {
    let reason = match code {
        200 => "OK",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        _ => "Error",
    };
    let msg = format!(
        "HTTP/1.1 {code} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{json}",
        json.len()
    );
    let _ = stream.write_all(msg.as_bytes());
    let _ = stream.flush();
}

/// Valeur brute qui suit `"key":` dans un objet JSON plat (nombres et booléens seulement).
fn json_scalar<'a>(body: &'a str, key: &str) -> Option<&'a str> {
    let needle = format!("\"{key}\"");
    let rest = &body[body.find(&needle)? + needle.len()..];
    let rest = rest.trim_start().strip_prefix(':')?.trim_start();
    let end = rest.find(|c: char| c == ',' || c == '}' || c.is_whitespace()).unwrap_or(rest.len());
    Some(&rest[..end])
}

enum After {
    Continue,
    Shutdown,
}

fn handle(mut stream: TcpStream) -> After {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
    let req = match read_request(&mut stream) {
        Some(r) => r,
        None => {
            respond(&mut stream, 400, r#"{"ok":false}"#);
            return After::Continue;
        }
    };
    // Une page web ne doit jamais pouvoir parler au pont : pas d'en-tête Origin, et un Host
    // local exact (contre le « DNS rebinding »).
    let host_ok = req.host == format!("127.0.0.1:{PORT}") || req.host == format!("localhost:{PORT}");
    if req.has_origin || !host_ok {
        respond(&mut stream, 403, r#"{"ok":false,"reason":"forbidden"}"#);
        return After::Continue;
    }
    let authorized = match engine_token() {
        Some(expected) => constant_time_eq(&req.token, &expected),
        None => false,
    };
    if !authorized {
        respond(&mut stream, 401, r#"{"ok":false,"reason":"unauthorized"}"#);
        return After::Continue;
    }
    match (req.method.as_str(), req.path.as_str()) {
        ("GET", "/health") => {
            let json = format!(
                r#"{{"ok":true,"elevated":{},"pid":{},"native":true,"version":"{}"}}"#,
                self_elevated(),
                unsafe { GetCurrentProcessId() },
                env!("CARGO_PKG_VERSION")
            );
            respond(&mut stream, 200, &json);
            After::Continue
        }
        ("POST", "/shutdown") => {
            respond(&mut stream, 200, r#"{"ok":true}"#);
            After::Shutdown
        }
        ("POST", "/paste") => {
            let body = String::from_utf8_lossy(&req.body);
            let hwnd: HWND = json_scalar(&body, "hwnd").and_then(|v| v.parse().ok()).unwrap_or(0);
            let ctrl_shift_v = json_scalar(&body, "ctrl_shift_v") == Some("true");
            if hwnd == 0 || unsafe { IsWindow(hwnd) } == 0 {
                respond(&mut stream, 400, r#"{"ok":false,"reason":"bad_window"}"#);
            } else if !hwnd_elevated(hwnd) {
                // Le pont ne sert que pour les fenêtres administrateur.
                respond(&mut stream, 403, r#"{"ok":false,"reason":"target_not_elevated"}"#);
            } else {
                let injected = paste_into(hwnd, ctrl_shift_v);
                respond(&mut stream, 200, &format!(r#"{{"ok":true,"injected":{injected}}}"#));
            }
            After::Continue
        }
        _ => {
            respond(&mut stream, 404, r#"{"ok":false}"#);
            After::Continue
        }
    }
}

fn main() {
    // Aucune DLL cherchée dans le dossier courant.
    let empty: [u16; 1] = [0];
    unsafe { SetDllDirectoryW(empty.as_ptr()) };

    // Écoute locale seulement. Port déjà pris (autre instance) : on sort sans bruit.
    let listener = match TcpListener::bind(SocketAddrV4::new(Ipv4Addr::LOCALHOST, PORT)) {
        Ok(l) => l,
        Err(_) => return,
    };
    // Une requête à la fois : les collages restent dans l'ordre et un client lent
    // ne bloque pas plus de deux secondes (délais de lecture et d'écriture).
    for stream in listener.incoming().flatten() {
        if let After::Shutdown = handle(stream) {
            break;
        }
    }
}
