use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use tokio::net::TcpStream;
use tokio::sync::{Mutex, Semaphore};
use tokio::task::JoinSet;
use tokio::time::timeout;

use crate::callbacks::CallbackCtx;
use crate::error::Result;
use crate::pairing::parse_addr;

const SCAN_START: u16 = 49152;
const SCAN_END: u16 = 65535;
const SCAN_CONCURRENCY: usize = 384;
const SCAN_TIMEOUT: Duration = Duration::from_millis(200);

pub async fn scan_open_ports(ip: &str) -> Result<Vec<u16>> {
    scan_open_ports_with_progress(ip, None).await
}

pub async fn scan_pairing_ports(ip: &str, callbacks: CallbackCtx) -> Result<Vec<u16>> {
    // Validate the address once, including IPv6 zone identifiers.
    let _ = parse_addr(ip, SCAN_START)?;
    callbacks.log(
        "scan",
        1,
        &format!("Scanning {ip} for Remote Pairing ports {SCAN_START}-{SCAN_END}"),
    );
    let ports = scan_open_ports_with_progress(ip, Some(callbacks)).await?;
    callbacks.log(
        "scan",
        100,
        &format!("Found {} open pairing port(s) on {ip}", ports.len()),
    );
    Ok(ports)
}

async fn scan_open_ports_with_progress(
    ip: &str,
    callbacks: Option<CallbackCtx>,
) -> Result<Vec<u16>> {
    // Validate the address once, including IPv6 zone identifiers.
    let _ = parse_addr(ip, SCAN_START)?;
    let total = (SCAN_END - SCAN_START + 1) as usize;

    let semaphore = Arc::new(Semaphore::new(SCAN_CONCURRENCY));
    let open = Arc::new(Mutex::new(Vec::new()));
    let done = Arc::new(AtomicUsize::new(0));
    let mut tasks = JoinSet::new();

    for port in SCAN_START..=SCAN_END {
        let permit = semaphore
            .clone()
            .acquire_owned()
            .await
            .expect("scan semaphore");
        let task_ip = ip.to_string();
        let task_open = open.clone();
        let task_done = done.clone();
        tasks.spawn(async move {
            let _permit = permit;
            if let Ok(addr) = parse_addr(&task_ip, port) {
                if timeout(SCAN_TIMEOUT, TcpStream::connect(addr))
                    .await
                    .ok()
                    .and_then(|result| result.ok())
                    .is_some()
                {
                    task_open.lock().await.push(port);
                }
            }
            let finished = task_done.fetch_add(1, Ordering::Relaxed) + 1;
            (finished, port)
        });

        if port % 512 == 0 {
            while let Some(joined) = tasks.try_join_next() {
                let _ = joined;
            }
            let finished = done.load(Ordering::Relaxed);
            let progress = ((finished * 100) / total).clamp(1, 99) as i32;
            if let Some(callbacks) = callbacks {
                callbacks.log(
                    "scan",
                    progress,
                    &format!("Scanned {finished}/{total} ports on {ip}"),
                );
            }
        }
    }

    while tasks.join_next().await.is_some() {}

    let mut ports = open.lock().await.clone();
    ports.sort_unstable();
    ports.dedup();
    Ok(ports)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;

    #[tokio::test]
    async fn scan_finds_a_listening_pairing_port() {
        let mut listener = None;
        let mut port = 0u16;
        for candidate in 61000..61100 {
            if let Ok(bound) = TcpListener::bind(("127.0.0.1", candidate)).await {
                port = candidate;
                listener = Some(bound);
                break;
            }
        }
        let _listener = listener.expect("bind a scan test port");
        let ports = scan_pairing_ports("127.0.0.1", CallbackCtx {
            log: None,
            tfa: None,
            pin: None,
            cert: None,
            ctx: std::ptr::null_mut(),
        })
        .await
        .unwrap();
        assert!(ports.contains(&port), "expected {port} in {ports:?}");
    }
}
