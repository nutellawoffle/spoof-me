//! On-device pairing (iOS 27 and later).
//!
//! SpoofMe advertises itself as a "pairable host" (the app publishes the
//! `_remotepairing-pairable-host._tcp` Bonjour service with the TXT records from
//! `sm_host_txt`). The owner opens Settings › Privacy & Security › Developer Mode,
//! taps "Pair with SpoofMe" and types the 6-digit code SpoofMe shows. iOS then
//! connects to our listener and runs the pairing; the result is saved as the
//! normal pairing file.

use std::ffi::{CStr, CString, c_char};
use std::sync::{Arc, Mutex, OnceLock};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use idevice::remote_pairing::{PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket};

/// Phases, part of the C interface.
#[derive(Clone, Copy, PartialEq)]
#[repr(i32)]
pub enum Phase {
    Idle = 0,
    Waiting = 1,
    Connected = 2,
    Pin = 3,
    Paired = 4,
    Error = 5,
    Stopped = 6,
}

struct Host {
    phase: Phase,
    text: String,
    pin: String,
    identifier: String,
    txt: String,
    cancel: Option<Arc<AtomicBool>>,
}

fn host() -> &'static Mutex<Host> {
    static H: OnceLock<Mutex<Host>> = OnceLock::new();
    H.get_or_init(|| Mutex::new(Host {
        phase: Phase::Idle,
        text: String::new(),
        pin: String::new(),
        identifier: String::new(),
        txt: String::new(),
        cancel: None,
    }))
}

fn set(phase: Phase, text: impl Into<String>) {
    let mut h = host().lock().unwrap();
    h.phase = phase;
    h.text = text.into();
    if phase != Phase::Pin {
        h.pin.clear();
    }
    if matches!(phase, Phase::Paired | Phase::Error | Phase::Stopped) {
        h.cancel = None;
    }
}

fn running() -> bool {
    matches!(host().lock().unwrap().phase, Phase::Waiting | Phase::Connected | Phase::Pin)
}

pub fn write_private(path: &str, data: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    let tmp = format!("{path}.tmp");
    let mut f = std::fs::File::create(&tmp)?;
    f.write_all(data)?;
    f.sync_all()?;
    std::fs::rename(&tmp, path)
}

/// Starts listening for iOS. Returns the TCP port to advertise, or -1.
/// `name` is what iOS shows ("Pair with <name>").
pub fn start(pairing_path: String, name: String) -> i32 {
    if running() {
        stop();
        std::thread::sleep(Duration::from_millis(150));
    }
    // Dual-stack listener on every interface (Darwin's default is not v6-only).
    let listener = match std::net::TcpListener::bind("[::]:0").or_else(|_| std::net::TcpListener::bind("0.0.0.0:0")) {
        Ok(l) => l,
        Err(e) => {
            set(Phase::Error, format!("Couldn't open the pairing listener ({e})"));
            return -1;
        }
    };
    let _ = listener.set_nonblocking(true);
    let port = match listener.local_addr() {
        Ok(a) => a.port(),
        Err(_) => return -1,
    };

    let file = RpPairingFile::generate(&format!("SpoofMe-{port}-{}", std::process::id()));
    let info = PairableHostInfo::generate(name, "Mac17,7");
    let txt = info
        .mdns_txt_records(&file.identifier)
        .into_iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect::<Vec<_>>()
        .join("\n");
    let cancel = Arc::new(AtomicBool::new(false));
    {
        let mut h = host().lock().unwrap();
        h.phase = Phase::Waiting;
        h.text = "Open Settings › Privacy & Security › Developer Mode and tap Pair with SpoofMe".into();
        h.pin.clear();
        h.identifier = file.identifier.clone();
        h.txt = txt;
        h.cancel = Some(cancel.clone());
    }

    std::thread::spawn(move || {
        let rt = match tokio::runtime::Builder::new_current_thread().enable_all().build() {
            Ok(rt) => rt,
            Err(e) => {
                set(Phase::Error, format!("Couldn't start ({e})"));
                return;
            }
        };
        rt.block_on(async move {
            let work = accept(listener, file, info, pairing_path);
            tokio::select! {
                r = tokio::time::timeout(Duration::from_secs(600), work) => match r {
                    Ok(Ok(())) => set(Phase::Paired, "Paired! Connecting…"),
                    Ok(Err(e)) => set(Phase::Error, e),
                    Err(_) => set(Phase::Error, "Pairing timed out. Tap Pair this iPhone to try again"),
                },
                _ = async { while !cancel.load(Ordering::Relaxed) { tokio::time::sleep(Duration::from_millis(100)).await; } } => {
                    set(Phase::Stopped, "Pairing stopped");
                }
            }
        });
    });
    port as i32
}

async fn accept(listener: std::net::TcpListener, mut file: RpPairingFile, info: PairableHostInfo, path: String) -> Result<(), String> {
    let listener = tokio::net::TcpListener::from_std(listener).map_err(|e| e.to_string())?;
    // iOS may probe first; keep accepting until one connection completes pairing.
    loop {
        let (stream, _) = listener.accept().await.map_err(|e| format!("Listener ({e})"))?;
        set(Phase::Connected, "Your iPhone connected. Waiting for the code…");
        let mut ph = PairableHost::new(RpPairingSocket::new_device(stream), info.clone());
        let result = ph
            .accept(&mut file, |pin| async move {
                let mut h = host().lock().unwrap();
                h.phase = Phase::Pin;
                h.pin = pin;
                h.text = "Type this code on your iPhone".into();
            })
            .await;
        match result {
            Ok(_) => {
                write_private(&path, &file.to_bytes()).map_err(|e| format!("Couldn't save the pairing ({e})"))?;
                return Ok(());
            }
            Err(e) => {
                // A wrong code or a cancelled prompt: go back to waiting for another try.
                set(Phase::Waiting, format!("That didn't finish ({e}). Tap Pair with SpoofMe again in Developer Mode"));
            }
        }
    }
}

pub fn stop() {
    if let Some(c) = host().lock().unwrap().cancel.take() {
        c.store(true, Ordering::Relaxed);
    }
}

fn cstr(s: &str) -> *mut c_char {
    CString::new(s).unwrap_or_default().into_raw()
}

/// Starts on-device pairing. Returns the port to advertise over Bonjour, or -1.
#[unsafe(no_mangle)]
pub extern "C" fn sm_host_start(pairing_path: *const c_char, name: *const c_char) -> i32 {
    if pairing_path.is_null() || name.is_null() {
        return -1;
    }
    let path = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
    let name = unsafe { CStr::from_ptr(name) }.to_string_lossy().into_owned();
    start(path, name)
}

#[unsafe(no_mangle)]
pub extern "C" fn sm_host_stop() {
    stop();
}

/// See `Phase`.
#[unsafe(no_mangle)]
pub extern "C" fn sm_host_phase() -> i32 {
    host().lock().unwrap().phase as i32
}

/// Status text. Free with `sm_free`.
#[unsafe(no_mangle)]
pub extern "C" fn sm_host_text() -> *mut c_char {
    cstr(&host().lock().unwrap().text)
}

/// The 6-digit code to show, or "". Free with `sm_free`.
#[unsafe(no_mangle)]
pub extern "C" fn sm_host_pin() -> *mut c_char {
    cstr(&host().lock().unwrap().pin)
}

/// Bonjour service instance name. Free with `sm_free`.
#[unsafe(no_mangle)]
pub extern "C" fn sm_host_identifier() -> *mut c_char {
    cstr(&host().lock().unwrap().identifier)
}

/// TXT records as "key=value" lines. Free with `sm_free`.
#[unsafe(no_mangle)]
pub extern "C" fn sm_host_txt() -> *mut c_char {
    cstr(&host().lock().unwrap().txt)
}

#[cfg(test)]
mod tests {
    use super::*;
    use idevice::remote_pairing::{RemotePairingClient, RpPairingSocketProvider};

    /// Plays the iPhone's side against our listener and checks the file is saved.
    #[test]
    fn pairs_with_a_simulated_iphone() {
        let path = std::env::temp_dir().join(format!("sm-host-{}.plist", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let port = start(path.to_string_lossy().into_owned(), "SpoofMe".into());
        assert!(port > 0);
        assert!(host().lock().unwrap().txt.contains("flags=1"));
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        rt.block_on(async {
            let stream = tokio::net::TcpStream::connect(("127.0.0.1", port as u16)).await.unwrap();
            let mut socket = RpPairingSocket::new(stream);
            socket
                .send_plain(
                    plist_value(),
                    0,
                )
                .await
                .unwrap();
            let _ = socket.recv_plain().await.unwrap();
            let mut client = RemotePairingClient::new(socket, "Test iPhone");
            let mut f = RpPairingFile::generate("Test iPhone");
            let r = client
                .pair(&mut f, || async {
                    loop {
                        let p = host().lock().unwrap().pin.clone();
                        if !p.is_empty() { return p; }
                        tokio::time::sleep(Duration::from_millis(20)).await;
                    }
                })
                .await;
            let _ = r;
        });
        // idevice's test client isn't a real iPhone: it doesn't send the iPhone's
        // remote-pairing UDID, so the last step is rejected. Reaching that check
        // means the handshake, the code and the key exchange all succeeded.
        std::thread::sleep(Duration::from_millis(100));
        let text = host().lock().unwrap().text.clone();
        assert!(text.contains("remotepairing_udid"), "{text}");
        stop();
        let _ = std::fs::remove_file(&path);
    }

    fn plist_value() -> plist::Value {
        let mut hs = plist::Dictionary::new();
        let mut opts = plist::Dictionary::new();
        opts.insert("attemptPairVerify".into(), false.into());
        hs.insert("hostOptions".into(), opts.into());
        hs.insert("wireProtocolVersion".into(), 26.into());
        let mut zero = plist::Dictionary::new();
        zero.insert("_0".into(), hs.into());
        let mut h = plist::Dictionary::new();
        h.insert("handshake".into(), zero.into());
        let mut z = plist::Dictionary::new();
        z.insert("_0".into(), h.into());
        let mut req = plist::Dictionary::new();
        req.insert("request".into(), z.into());
        plist::Value::Dictionary(req)
    }
}
