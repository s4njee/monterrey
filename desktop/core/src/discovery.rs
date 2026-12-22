//! Finds Monterrey servers on the local network over mDNS (`_monterrey._tcp`,
//! advertised by server/internal/discovery). Browsing starts when the Server
//! page first asks and stops a little after it stops asking.

use std::collections::BTreeMap;
use std::net::IpAddr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use mdns_sd::{ServiceDaemon, ServiceEvent};
use serde::Serialize;

use crate::remote::{address_label, server_address};

const SERVICE: &str = "_monterrey._tcp.local.";
/// Browsing stops this long after the last look.
const IDLE: Duration = Duration::from_secs(45);

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct Found {
    /// The server's name (MONTERREY_NAME), e.g. "Monterrey on attic".
    pub name: String,
    /// Where to connect, already normalized.
    pub address: String,
    /// The address as shown: host and port.
    pub label: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub version: String,
}

#[derive(Default)]
struct Browse {
    found: BTreeMap<String, Found>,
    last_look: Option<Instant>,
    running: bool,
    error: String,
}

#[derive(Default)]
pub struct Discovery {
    state: Arc<Mutex<Browse>>,
}

impl Discovery {
    /// The servers seen so far (sorted by name), starting the browser if needed.
    /// The error is set when this computer can't browse (no network, no multicast).
    pub fn servers(&self) -> (Vec<Found>, String) {
        let start = {
            let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
            s.last_look = Some(Instant::now());
            !std::mem::replace(&mut s.running, true)
        };
        if start {
            self.start();
        }
        let s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let mut list: Vec<Found> = s.found.values().cloned().collect();
        list.sort_by_key(|f| f.name.to_lowercase());
        (list, s.error.clone())
    }

    fn start(&self) {
        let state = self.state.clone();
        let fail = |state: &Mutex<Browse>, e: String| {
            let mut s = state.lock().unwrap_or_else(|e| e.into_inner());
            s.running = false;
            s.error = e;
        };
        let daemon = match ServiceDaemon::new() {
            Ok(d) => d,
            Err(e) => return fail(&state, format!("Can't look for servers on this network: {e}")),
        };
        let events = match daemon.browse(SERVICE) {
            Ok(r) => r,
            Err(e) => return fail(&state, format!("Can't look for servers on this network: {e}")),
        };
        std::thread::spawn(move || {
            loop {
                match events.recv_timeout(Duration::from_secs(1)) {
                    Ok(ServiceEvent::ServiceResolved(info)) => {
                        let addresses: Vec<IpAddr> = info.get_addresses().iter().map(|a| a.to_ip_addr()).collect();
                        let address = pick_address(
                            &addresses,
                            info.get_hostname(),
                            info.get_port(),
                            info.get_property_val_str("url"),
                        );
                        if let Some(address) = address {
                            let fullname = info.get_fullname().to_string();
                            let name = mdns_sd::instance_name_unescaped(
                                fullname.strip_suffix(&format!(".{SERVICE}")).unwrap_or(&fullname),
                            );
                            let found = Found {
                                name,
                                label: address_label(&address),
                                address,
                                version: info.get_property_val_str("version").unwrap_or("").to_string(),
                            };
                            state.lock().unwrap_or_else(|e| e.into_inner()).found.insert(fullname, found);
                        }
                    }
                    Ok(ServiceEvent::ServiceRemoved(_, fullname)) => {
                        state.lock().unwrap_or_else(|e| e.into_inner()).found.remove(&fullname);
                    }
                    Ok(_) | Err(mdns_sd::RecvTimeoutError::Timeout) => {}
                    Err(_) => break,
                }
                let mut s = state.lock().unwrap_or_else(|e| e.into_inner());
                if s.last_look.is_none_or(|t| t.elapsed() > IDLE) {
                    s.running = false;
                    s.found.clear();
                    break;
                }
            }
            let _ = daemon.shutdown();
        });
    }
}

/// The address to connect to for a resolved service, as the iPad app picks it
/// (app/lib/data/server_discovery.dart): an advertised public URL first (TLS
/// setups keep their certificate), then IPv4, then routable IPv6, then the
/// `.local` host name. Link-local IPv6 is skipped: URLs can't carry its zone.
pub fn pick_address(addresses: &[IpAddr], hostname: &str, port: u16, url: Option<&str>) -> Option<String> {
    if let Some(public) = url.filter(|u| !u.is_empty())
        && let Ok(a) = server_address(public)
    {
        return Some(a);
    }
    if port == 0 {
        return None;
    }
    let mut candidates: Vec<String> = Vec::new();
    let v4 = addresses.iter().filter(|a| a.is_ipv4());
    let v6 = addresses.iter().filter(|a| matches!(a, IpAddr::V6(v) if (v.segments()[0] & 0xffc0) != 0xfe80));
    for a in v4.chain(v6) {
        candidates.push(match a {
            IpAddr::V4(v) => format!("http://{v}:{port}"),
            IpAddr::V6(v) => format!("http://[{v}]:{port}"),
        });
    }
    let host = hostname.trim_end_matches('.');
    if !host.is_empty() {
        candidates.push(format!("http://{host}:{port}"));
    }
    candidates.into_iter().find_map(|c| server_address(&c).ok())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_addresses() {
        let v4: IpAddr = "192.168.1.10".parse().unwrap();
        let ll: IpAddr = "fe80::1".parse().unwrap();
        let ula: IpAddr = "fd00::5".parse().unwrap();
        assert_eq!(pick_address(&[ll, v4], "attic.local.", 8080, None).as_deref(), Some("http://192.168.1.10:8080"));
        assert_eq!(pick_address(&[ll, ula], "attic.local.", 8080, None).as_deref(), Some("http://[fd00::5]:8080"));
        assert_eq!(pick_address(&[ll], "attic.local.", 8080, None).as_deref(), Some("http://attic.local:8080"));
        assert_eq!(
            pick_address(&[v4], "", 8080, Some("https://books.example.com")).as_deref(),
            Some("https://books.example.com")
        );
        // A public address over plain HTTP isn't allowed: fall back to the LAN.
        let public: IpAddr = "8.8.8.8".parse().unwrap();
        assert_eq!(pick_address(&[public, v4], "", 8080, None).as_deref(), Some("http://192.168.1.10:8080"));
    }
}
