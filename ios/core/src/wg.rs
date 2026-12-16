//! Loopback WireGuard peer, for people who use the WireGuard app instead of LocalDevVPN.
//!
//! The WireGuard app sends this iPhone's traffic for 10.7.0.1 to 127.0.0.1:51820.
//! We decrypt each packet, swap its source and destination addresses and send it
//! straight back, so the iPhone ends up talking to itself, the same trick
//! LocalDevVPN uses. Swapping the addresses doesn't change any checksum.

use std::net::{SocketAddr, UdpSocket};
use std::sync::OnceLock;
use std::time::Duration;

use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};

const SERVER_PRIVATE: &str = "sDkLp0o+jAe5MNvIBBJTNmxNI8CNIYyv+YoNDhJt43Q=";
const CLIENT_PUBLIC: &str = "TE1bPUg5g0uNhyg8lFJcSfl1nzUr8W0wiEmT5FOSwi0=";
pub const PORT: u16 = 51820;

static STARTED: OnceLock<()> = OnceLock::new();

fn key(b64: &str) -> [u8; 32] {
    let mut out = [0u8; 32];
    let mut acc = 0u32;
    let mut bits = 0;
    let mut i = 0;
    for c in b64.bytes() {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            _ => continue,
        } as u32;
        acc = (acc << 6) | v;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            if i < 32 {
                out[i] = (acc >> bits) as u8;
                i += 1;
            }
        }
    }
    out
}

/// Starts the loopback peer once. Safe to call many times.
pub fn start() {
    if STARTED.set(()).is_err() {
        return;
    }
    std::thread::spawn(|| loop {
        // If the port is busy (or iOS suspended us), try again shortly.
        if let Ok(sock) = UdpSocket::bind(("127.0.0.1", PORT)) {
            run(sock);
        }
        std::thread::sleep(Duration::from_secs(2));
    });
}

fn run(sock: UdpSocket) {
    let _ = sock.set_read_timeout(Some(Duration::from_millis(250)));
    let mut tunn = Tunn::new(
        StaticSecret::from(key(SERVER_PRIVATE)),
        PublicKey::from(key(CLIENT_PUBLIC)),
        None,
        None,
        0,
        None,
    );
    let mut buf = vec![0u8; 65536];
    let mut out = vec![0u8; 65536];
    let mut out2 = vec![0u8; 65536];
    let mut peer: Option<SocketAddr> = None;
    loop {
        match sock.recv_from(&mut buf) {
            Ok((n, from)) => {
                peer = Some(from);
                match tunn.decapsulate(Some(from.ip()), &buf[..n], &mut out) {
                    TunnResult::WriteToNetwork(p) => {
                        let _ = sock.send_to(p, from);
                        while let TunnResult::WriteToNetwork(p) = tunn.decapsulate(None, &[], &mut out) {
                            let _ = sock.send_to(p, from);
                        }
                    }
                    TunnResult::WriteToTunnelV4(pkt, _) => {
                        if pkt.len() >= 20 {
                            for i in 0..4 {
                                pkt.swap(12 + i, 16 + i);
                            }
                            if let TunnResult::WriteToNetwork(p) = tunn.encapsulate(pkt, &mut out2) {
                                let _ = sock.send_to(p, from);
                            }
                        }
                    }
                    _ => {}
                }
            }
            Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
            Err(_) => return,
        }
        if let Some(to) = peer {
            if let TunnResult::WriteToNetwork(p) = tunn.update_timers(&mut out) {
                let _ = sock.send_to(p, to);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn keys_decode() {
        let k = super::key(super::CLIENT_PUBLIC);
        assert_eq!(k[0], 0x4c);
        assert_eq!(k[31], 0x2d);
    }
}

#[cfg(test)]
mod loop_test {
    use super::*;
    #[test]
    fn packet_comes_back_swapped() {
        start();
        std::thread::sleep(Duration::from_millis(300));
        let sock = UdpSocket::bind("127.0.0.1:0").unwrap();
        sock.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
        let mut c = Tunn::new(
            StaticSecret::from(key("WCK7xj+wOkk2cpIw4BVh1CZG78hcxVM1+BPL7g4vTmM=")),
            PublicKey::from(key("+r7t7r7wJvd3Rg/oRXeSNcKOuARMBGTGwKZgqatIsVo=")),
            None, None, 1, None);
        let server: SocketAddr = "127.0.0.1:51820".parse().unwrap();
        let mut out = vec![0u8; 2048];
        let mut buf = vec![0u8; 2048];
        // IPv4 header 10.7.0.0 -> 10.7.0.1 + 4 bytes payload
        let mut pkt = vec![0x45,0,0,24, 0,0,0,0, 64,17,0,0, 10,7,0,0, 10,7,0,1, 1,2,3,4];
        let _ = &mut pkt;
        if let TunnResult::WriteToNetwork(p) = c.encapsulate(&pkt, &mut out) { sock.send_to(p, server).unwrap(); }
        let mut got = None;
        for _ in 0..10 {
            let Ok((n, _)) = sock.recv_from(&mut buf) else { break };
            match c.decapsulate(None, &buf[..n], &mut out) {
                TunnResult::WriteToNetwork(p) => {
                    sock.send_to(p, server).unwrap();
                    while let TunnResult::WriteToNetwork(p) = c.decapsulate(None, &[], &mut out) { sock.send_to(p, server).unwrap(); }
                }
                TunnResult::WriteToTunnelV4(p, _) => { got = Some(p.to_vec()); break; }
                _ => {}
            }
        }
        let got = got.expect("no packet back");
        assert_eq!(&got[12..16], &[10,7,0,1]);
        assert_eq!(&got[16..20], &[10,7,0,0]);
    }
}
