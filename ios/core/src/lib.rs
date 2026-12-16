//! SpoofMe on-device core: holds a developer-services session to this iPhone
//! (through the LocalDevVPN loopback tunnel) and keeps the simulated location set.
//!
//! The app drives it with a few C calls:
//!   sm_start(pairing, host, port)  start the background worker
//!   sm_connect()                   connect now (without changing the location)
//!   sm_set(lat, lon) / sm_clear()  change the location / go back to the real one
//!   sm_state() / sm_status()       what is happening, for the UI
//!   sm_set_ddi_dir(path)           folder with the developer image files, used after a restart

use std::ffi::{CStr, CString, c_char};
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use idevice::dvt::location_simulation::LocationSimulationClient;
use idevice::dvt::remote_server::RemoteServerClient;
use idevice::mobile_image_mounter::ImageMounter;
use idevice::remote_pairing::{RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native};
use idevice::rsd::RsdHandshake;
use idevice::RsdService;
use tokio::sync::Notify;

mod wg;

/// Starts the loopback WireGuard peer (for the WireGuard app option).
#[unsafe(no_mangle)]
pub extern "C" fn sm_wg_start() {
    wg::start();
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Want {
    Idle,
    Connect,
    Set(f64, f64),
    Clear,
}

/// What the UI shows. Numbers are part of the C interface.
#[derive(Clone, Copy, PartialEq, Debug)]
#[repr(i32)]
enum State {
    NotStarted = 0,
    Connecting = 1,
    Connected = 2,
    Spoofing = 3,
    Error = 4,
    NeedsDeveloperMode = 5,
    NeedsImage = 6,
    BadPairing = 7,
    AwaitingTrust = 8,
}

struct Shared {
    want: Mutex<Want>,
    status: Mutex<String>,
    state: Mutex<State>,
    port: Mutex<u16>,
    ddi_dir: Mutex<String>,
    pairing_path: String,
    notify: Notify,
}

static STATE: OnceLock<Arc<Shared>> = OnceLock::new();

fn report(s: &Shared, state: State, msg: impl Into<String>) {
    *s.state.lock().unwrap() = state;
    *s.status.lock().unwrap() = msg.into();
}

fn want(s: &Shared) -> Want {
    *s.want.lock().unwrap()
}

/// Remote Pairing service port on this iPhone (found by the app via Bonjour). 0 = default.
#[unsafe(no_mangle)]
pub extern "C" fn sm_set_port(port: u16) {
    if let Some(s) = STATE.get() {
        *s.port.lock().unwrap() = if port == 0 { 49152 } else { port };
    }
}

/// Folder holding BuildManifest.plist, Image.dmg and Image.dmg.trustcache.
#[unsafe(no_mangle)]
pub extern "C" fn sm_set_ddi_dir(path: *const c_char) {
    if let Some(s) = STATE.get() {
        if !path.is_null() {
            *s.ddi_dir.lock().unwrap() = unsafe { CStr::from_ptr(path) }.to_string_lossy().into_owned();
        }
    }
}

/// Starts the background worker. Returns 0 on success, 1 if the pairing file
/// can't be read, 2 if the host address is invalid, 3 if already started.
/// If there is no file at `pairing_path`, a new pairing is made on the next
/// connection (the iPhone asks its owner to approve it) and saved there.
#[unsafe(no_mangle)]
pub extern "C" fn sm_start(pairing_path: *const c_char, host: *const c_char, port: u16) -> i32 {
    if STATE.get().is_some() {
        return 3;
    }
    let path = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
    let host = unsafe { CStr::from_ptr(host) }.to_string_lossy().into_owned();
    let pairing = match std::fs::read(&path) {
        Ok(b) => match RpPairingFile::from_bytes(&b) {
            Ok(p) => p,
            Err(_) => return 1,
        },
        Err(_) => RpPairingFile::generate("SpoofMe"),
    };
    let addr: IpAddr = match host.parse() {
        Ok(a) => a,
        Err(_) => return 2,
    };
    let shared = Arc::new(Shared {
        want: Mutex::new(Want::Idle),
        status: Mutex::new("Ready".into()),
        state: Mutex::new(State::NotStarted),
        port: Mutex::new(if port == 0 { 49152 } else { port }),
        ddi_dir: Mutex::new(String::new()),
        pairing_path: path,
        notify: Notify::new(),
    });
    let _ = STATE.set(shared.clone());
    std::thread::spawn(move || {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        rt.block_on(worker(shared, addr, pairing));
    });
    0
}

/// Connect (and stay connected) without changing the location.
#[unsafe(no_mangle)]
pub extern "C" fn sm_connect() {
    if let Some(s) = STATE.get() {
        let mut w = s.want.lock().unwrap();
        if *w == Want::Idle {
            *w = Want::Connect;
        }
        drop(w);
        s.notify.notify_one();
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sm_set(latitude: f64, longitude: f64) {
    if let Some(s) = STATE.get() {
        *s.want.lock().unwrap() = Want::Set(latitude, longitude);
        s.notify.notify_one();
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sm_clear() {
    if let Some(s) = STATE.get() {
        *s.want.lock().unwrap() = Want::Clear;
        s.notify.notify_one();
    }
}

/// See `State`.
#[unsafe(no_mangle)]
pub extern "C" fn sm_state() -> i32 {
    STATE.get().map(|s| *s.state.lock().unwrap() as i32).unwrap_or(0)
}

/// Current status text. Free it with `sm_free`.
#[unsafe(no_mangle)]
pub extern "C" fn sm_status() -> *mut c_char {
    let text = STATE.get().map(|s| s.status.lock().unwrap().clone()).unwrap_or_else(|| "Not started".into());
    CString::new(text).unwrap_or_default().into_raw()
}

#[unsafe(no_mangle)]
pub extern "C" fn sm_free(p: *mut c_char) {
    if !p.is_null() {
        unsafe { drop(CString::from_raw(p)) };
    }
}

/// A failure, with the state the UI should show for it.
struct Fail(State, String);

impl Fail {
    fn net(msg: impl Into<String>) -> Self {
        Fail(State::Error, msg.into())
    }
}

async fn worker(s: Arc<Shared>, addr: IpAddr, mut pairing: RpPairingFile) {
    let mut quick_retry = true;
    loop {
        if want(&s) == Want::Idle {
            s.notify.notified().await;
            continue;
        }
        if *s.state.lock().unwrap() != State::Connecting {
            report(&s, State::Connecting, "Connecting to your iPhone…");
        }
        match session(&s, addr, &mut pairing, &mut quick_retry).await {
            Ok(()) => {}
            Err(Fail(state, msg)) => {
                // A session that was working and then dropped (the app was in the
                // background, Wi-Fi changed…) gets one silent retry straight away.
                if quick_retry && state == State::Error {
                    quick_retry = false;
                    continue;
                }
                report(&s, state, msg);
                // Don't keep asking the owner to approve: wait until they tap Pair / Try again.
                if state == State::BadPairing {
                    let mut w = s.want.lock().unwrap();
                    *w = Want::Idle;
                }
                // Wait for the user to do something, or retry by itself after a few seconds.
                let pause = if state == State::Error { 4 } else { 8 };
                tokio::select! {
                    _ = s.notify.notified() => {}
                    _ = tokio::time::sleep(Duration::from_secs(pause)) => {}
                }
            }
        }
    }
}

fn ddi_files(dir: &str) -> Option<(Vec<u8>, Vec<u8>, Vec<u8>)> {
    if dir.is_empty() {
        return None;
    }
    let p = std::path::Path::new(dir);
    let image = std::fs::read(p.join("Image.dmg")).ok()?;
    let trust = std::fs::read(p.join("Image.dmg.trustcache")).ok()?;
    let manifest = std::fs::read(p.join("BuildManifest.plist")).ok()?;
    Some((image, trust, manifest))
}

const STEP: Duration = Duration::from_secs(12);

async fn session(s: &Shared, addr: IpAddr, pairing: &mut RpPairingFile, quick_retry: &mut bool) -> Result<(), Fail> {
    let port = *s.port.lock().unwrap();
    let stream = tokio::time::timeout(STEP, tokio::net::TcpStream::connect(SocketAddr::new(addr, port)))
        .await
        .map_err(|_| Fail::net("The tunnel didn't answer. Is LocalDevVPN or WireGuard on?"))?
        .map_err(|_| Fail::net("Can't reach your iPhone. Turn on LocalDevVPN or WireGuard"))?;
    let mut rpc = RemotePairingClient::new(RpPairingSocket::new(stream), "SpoofMe");
    let before = pairing.to_bytes();
    let new_pairing = !std::path::Path::new(&s.pairing_path).exists();
    if new_pairing {
        report(s, State::AwaitingTrust, "Tap Allow on the alert on your iPhone, then enter your passcode");
    }
    // A new pairing waits for the owner to approve it on screen, so give it time.
    let wait = if new_pairing { Duration::from_secs(180) } else { Duration::from_secs(60) };
    tokio::time::timeout(wait, rpc.connect(pairing, async || "000000".to_string()))
        .await
        .map_err(|_| {
            if new_pairing { Fail(State::BadPairing, "Pairing wasn't approved in time. Tap Pair again".into()) }
            else { Fail::net("Your iPhone didn't answer") }
        })?
        .map_err(|e| {
            if new_pairing { Fail(State::BadPairing, format!("Pairing was declined or failed ({e}). Tap Pair again")) }
            else { Fail(State::BadPairing, format!("Your pairing was refused ({e}). Pair this iPhone again")) }
        })?;
    // Save a new or refreshed pairing so next time is instant.
    let after = pairing.to_bytes();
    if new_pairing || after != before {
        let tmp = format!("{}.tmp", s.pairing_path);
        if std::fs::write(&tmp, &after).is_ok() {
            let _ = std::fs::rename(&tmp, &s.pairing_path);
        }
        report(s, State::Connecting, "Paired! Connecting…");
    }
    let tunnel_port = rpc.create_tcp_listener().await.map_err(|e| Fail::net(format!("Tunnel ({e})")))?;
    let tstream = tokio::time::timeout(STEP, tokio::net::TcpStream::connect(SocketAddr::new(addr, tunnel_port)))
        .await
        .map_err(|_| Fail::net("Tunnel timed out"))?
        .map_err(|e| Fail::net(format!("Tunnel ({e})")))?;
    let tunnel = connect_tls_psk_tunnel_native(tstream, rpc.encryption_key())
        .await
        .map_err(|e| Fail::net(format!("Secure tunnel ({e})")))?;
    let client_ip: IpAddr = tunnel.info.client_address.parse().map_err(|_| Fail::net("Tunnel address"))?;
    let server_ip: IpAddr = tunnel.info.server_address.parse().map_err(|_| Fail::net("Tunnel address"))?;
    let mtu = tunnel.info.mtu as usize;
    let rsd_port = tunnel.info.server_rsd_port;
    let raw = tunnel.into_inner();
    let mut adapter = idevice::tcp::adapter::Adapter::new(Box::new(raw), client_ip, server_ip);
    adapter.set_mss(mtu.min(8192) - 60);
    let mut adapter = adapter.to_async_handle();
    let stream = adapter.connect(rsd_port).await.map_err(|e| Fail::net(format!("Service list ({e})")))?;
    let mut handshake = RsdHandshake::new(stream).await.map_err(|e| Fail::net(format!("Handshake ({e})")))?;

    // Developer Mode on, and the developer image mounted (iOS drops it on every restart).
    {
        let mut mounter = ImageMounter::connect_rsd(&mut adapter, &mut handshake)
            .await
            .map_err(|e| Fail::net(format!("Image service ({e})")))?;
        if let Ok(false) = mounter.query_developer_mode_status().await {
            return Err(Fail(State::NeedsDeveloperMode, "Developer Mode is off".into()));
        }
        let mounted = mounter.copy_devices().await.map(|v| !v.is_empty()).unwrap_or(false);
        if !mounted {
            let dir = s.ddi_dir.lock().unwrap().clone();
            let Some((image, trust, manifest)) = ddi_files(&dir) else {
                return Err(Fail(State::NeedsImage, "Downloading the developer image. Stay online".into()));
            };
            let ecid = handshake
                .properties
                .get("UniqueChipID")
                .and_then(|v| v.as_unsigned_integer().or_else(|| v.as_signed_integer().map(|x| x as u64)))
                .ok_or_else(|| Fail::net("Couldn't read this iPhone's chip ID"))?;
            report(s, State::Connecting, "Preparing your iPhone (after a restart)…");
            mounter
                .mount_personalized_rsd(&mut adapter, &mut handshake, image, trust, &manifest, None, ecid)
                .await
                .map_err(|e| Fail::net(format!("Couldn't prepare your iPhone ({e}). Check your internet")))?;
        }
    }

    let mut server = RemoteServerClient::connect_rsd(&mut adapter, &mut handshake)
        .await
        .map_err(|e| Fail::net(format!("Developer services ({e})")))?;
    server.read_message(0).await.map_err(|e| Fail::net(format!("Developer services ({e})")))?;
    let mut ls = LocationSimulationClient::new(&mut server)
        .await
        .map_err(|e| Fail::net(format!("Location service ({e})")))?;

    *quick_retry = true;
    let mut last: Option<(f64, f64)> = None;
    if want(s) == Want::Connect {
        report(s, State::Connected, "Connected");
    }
    loop {
        match want(s) {
            Want::Set(lat, lon) => {
                tokio::time::timeout(STEP, ls.set(lat, lon))
                    .await
                    .map_err(|_| Fail::net("Your iPhone stopped answering"))?
                    .map_err(|e| Fail::net(format!("Couldn't set the location ({e})")))?;
                if last != Some((lat, lon)) {
                    report(s, State::Spoofing, format!("Location set: {lat:.5}, {lon:.5}"));
                    last = Some((lat, lon));
                } else if *s.state.lock().unwrap() != State::Spoofing {
                    report(s, State::Spoofing, format!("Location set: {lat:.5}, {lon:.5}"));
                }
            }
            Want::Clear => {
                tokio::time::timeout(STEP, ls.clear())
                    .await
                    .map_err(|_| Fail::net("Your iPhone stopped answering"))?
                    .map_err(|e| Fail::net(format!("Couldn't reset the location ({e})")))?;
                let mut w = s.want.lock().unwrap();
                if *w == Want::Clear {
                    *w = Want::Connect;
                }
                drop(w);
                last = None;
                report(s, State::Connected, "Back to your real location");
            }
            Want::Connect => {
                if *s.state.lock().unwrap() != State::Connected {
                    report(s, State::Connected, "Connected");
                }
            }
            Want::Idle => return Ok(()),
        }
        // Re-send the location every few seconds so iOS keeps it.
        let wait = if matches!(want(s), Want::Set(..)) { 4 } else { 30 };
        tokio::select! {
            _ = s.notify.notified() => {}
            _ = tokio::time::sleep(Duration::from_secs(wait)) => {}
        }
    }
}
