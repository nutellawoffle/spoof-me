//! SpoofMe on-device core: holds a developer-services session to this iPhone
//! (through the LocalDevVPN loopback tunnel) and keeps the simulated location set.

use std::ffi::{CStr, CString, c_char};
use std::net::IpAddr;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use idevice::dvt::location_simulation::LocationSimulationClient;
use idevice::dvt::remote_server::RemoteServerClient;
use idevice::pairing_file::PairingFile;
use idevice::provider::TcpProvider;
use idevice::rsd::RsdHandshake;
use idevice::{IdeviceService, RsdService, core_device_proxy::CoreDeviceProxy};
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
    notify: Notify,
}

static STATE: OnceLock<Arc<Shared>> = OnceLock::new();

fn set_status(s: &Shared, msg: impl Into<String>) {
    *s.status.lock().unwrap() = msg.into();
}

/// Starts the background worker. Returns 0 on success, 1 if the pairing file
/// can't be read, 2 if the host address is invalid, 3 if already started.
#[unsafe(no_mangle)]
pub extern "C" fn sm_start(pairing_path: *const c_char, host: *const c_char) -> i32 {
    if STATE.get().is_some() {
        return 3;
    }
    let path = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
    let host = unsafe { CStr::from_ptr(host) }.to_string_lossy().into_owned();
    let pairing = match PairingFile::read_from_file(&path) {
        Ok(p) => p,
        Err(_) => return 1,
    };
    let addr: IpAddr = match host.parse() {
        Ok(a) => a,
        Err(_) => return 2,
    };
    let shared = Arc::new(Shared {
        want: Mutex::new(Want::Idle),
        status: Mutex::new("Ready".into()),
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

async fn worker(s: Arc<Shared>, addr: IpAddr, pairing: PairingFile) {
    loop {
        let want = *s.want.lock().unwrap();
        if want == Want::Idle {
            s.notify.notified().await;
            continue;
        }
        let provider = TcpProvider { addr, scope_id: None, pairing_file: pairing.clone(), label: "spoofme".into() };
        set_status(&s, "Connecting to your iPhone…");
        match session(&s, &provider).await {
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

async fn session(s: &Shared, provider: &TcpProvider) -> Result<(), String> {
    let proxy = CoreDeviceProxy::connect(provider).await.map_err(|e| format!("tunnel ({e})"))?;
    let rsd_port = proxy.tunnel_info().server_rsd_port;
    let adapter = proxy.create_software_tunnel().map_err(|e| format!("software tunnel ({e})"))?;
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
