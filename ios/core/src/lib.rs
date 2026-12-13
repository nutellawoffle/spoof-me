//! SpoofMe on-device core: holds a developer-services session to this iPhone
//! (through the LocalDevVPN loopback tunnel) and keeps the simulated location set.

use std::ffi::{CStr, CString, c_char};
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use idevice::dvt::location_simulation::LocationSimulationClient;
use idevice::dvt::remote_server::RemoteServerClient;
use idevice::RsdService;
use idevice::remote_pairing::{RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native};
use idevice::rsd::RsdHandshake;
use tokio::sync::Notify;

#[derive(Clone, Copy, PartialEq, Debug)]
enum Want {
    Idle,
    Set(f64, f64),
    Clear,
}

struct Shared {
    want: Mutex<Want>,
    status: Mutex<String>,
    port: Mutex<u16>,
    notify: Notify,
}

/// Remote Pairing service port on this iPhone (found by the app via Bonjour). 0 = default.
#[unsafe(no_mangle)]
pub extern "C" fn sm_set_port(port: u16) {
    if let Some(s) = STATE.get() {
        *s.port.lock().unwrap() = if port == 0 { 49152 } else { port };
    }
}

static STATE: OnceLock<Arc<Shared>> = OnceLock::new();

fn set_status(s: &Shared, msg: impl Into<String>) {
    *s.status.lock().unwrap() = msg.into();
}

/// Starts the background worker. Returns 0 on success, 1 if the pairing file
/// can't be read, 2 if the host address is invalid, 3 if already started.
#[unsafe(no_mangle)]
pub extern "C" fn sm_start(pairing_path: *const c_char, host: *const c_char, port: u16) -> i32 {
    if STATE.get().is_some() {
        return 3;
    }
    let path = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
    let host = unsafe { CStr::from_ptr(host) }.to_string_lossy().into_owned();
    let pairing = match std::fs::read(&path).ok().and_then(|b| RpPairingFile::from_bytes(&b).ok()) {
        Some(p) => p,
        None => return 1,
    };
    let addr: IpAddr = match host.parse() {
        Ok(a) => a,
        Err(_) => return 2,
    };
    let shared = Arc::new(Shared {
        want: Mutex::new(Want::Idle),
        status: Mutex::new("Ready".into()),
        port: Mutex::new(if port == 0 { 49152 } else { port }),
        notify: Notify::new(),
    });
    let _ = STATE.set(shared.clone());
    std::thread::spawn(move || {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        rt.block_on(worker(shared, addr, pairing));
    });
    0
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

async fn worker(s: Arc<Shared>, addr: IpAddr, mut pairing: RpPairingFile) {
    loop {
        let want = *s.want.lock().unwrap();
        if want == Want::Idle {
            s.notify.notified().await;
            continue;
        }
        set_status(&s, "Connecting to your iPhone…");
        match session(&s, addr, &mut pairing).await {
            Ok(()) => {}
            Err(e) => {
                set_status(&s, format!("Can't connect: {e}. Is LocalDevVPN on?"));
                tokio::select! {
                    _ = s.notify.notified() => {}
                    _ = tokio::time::sleep(Duration::from_secs(3)) => {}
                }
            }
        }
    }
}

async fn session(s: &Shared, addr: IpAddr, pairing: &mut RpPairingFile) -> Result<(), String> {
    let port = *s.port.lock().unwrap();
    let t = Duration::from_secs(10);
    let stream = tokio::time::timeout(t, tokio::net::TcpStream::connect(SocketAddr::new(addr, port)))
        .await
        .map_err(|_| "pairing service timed out".to_string())?
        .map_err(|e| format!("pairing service on port {port} ({e})"))?;
    let mut rpc = RemotePairingClient::new(RpPairingSocket::new(stream), "SpoofMe");
    rpc.connect(pairing, async || "000000".to_string())
        .await
        .map_err(|e| format!("pairing ({e}). Make a new pairing file"))?;
    let tunnel_port = rpc.create_tcp_listener().await.map_err(|e| format!("tunnel listener ({e})"))?;
    let tstream = tokio::time::timeout(t, tokio::net::TcpStream::connect(SocketAddr::new(addr, tunnel_port)))
        .await
        .map_err(|_| "tunnel timed out".to_string())?
        .map_err(|e| format!("tunnel ({e})"))?;
    let tunnel = connect_tls_psk_tunnel_native(tstream, rpc.encryption_key())
        .await
        .map_err(|e| format!("secure tunnel ({e})"))?;
    let client_ip: IpAddr = tunnel.info.client_address.parse().map_err(|e| format!("tunnel address ({e})"))?;
    let server_ip: IpAddr = tunnel.info.server_address.parse().map_err(|e| format!("tunnel address ({e})"))?;
    let mtu = tunnel.info.mtu as usize;
    let rsd_port = tunnel.info.server_rsd_port;
    let raw = tunnel.into_inner();
    let mut adapter = idevice::tcp::adapter::Adapter::new(Box::new(raw), client_ip, server_ip);
    adapter.set_mss(mtu.min(8192) - 60);
    let mut adapter = adapter.to_async_handle();
    let stream = adapter.connect(rsd_port).await.map_err(|e| format!("RSD ({e})"))?;
    let mut handshake = RsdHandshake::new(stream).await.map_err(|e| format!("handshake ({e})"))?;
    let mut server = RemoteServerClient::connect_rsd(&mut adapter, &mut handshake)
        .await
        .map_err(|e| format!("developer services ({e}). Is Developer Mode on?"))?;
    server.read_message(0).await.map_err(|e| format!("developer services ({e})"))?;
    let mut ls = LocationSimulationClient::new(&mut server).await.map_err(|e| format!("location service ({e})"))?;

    loop {
        let want = *s.want.lock().unwrap();
        match want {
            Want::Set(lat, lon) => {
                ls.set(lat, lon).await.map_err(|e| format!("set ({e})"))?;
                set_status(s, format!("Location set: {lat:.5}, {lon:.5}"));
            }
            Want::Clear => {
                ls.clear().await.map_err(|e| format!("clear ({e})"))?;
                let mut w = s.want.lock().unwrap();
                if *w == Want::Clear {
                    *w = Want::Idle;
                }
                set_status(s, "Back to your real location");
                return Ok(());
            }
            Want::Idle => return Ok(()),
        }
        tokio::select! {
            _ = s.notify.notified() => {}
            _ = tokio::time::sleep(Duration::from_secs(4)) => {}
        }
    }
}
