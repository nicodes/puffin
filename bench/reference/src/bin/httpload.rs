// A closed-loop or open-loop HTTP/1.1 load generator for the Puffin and axum comparison, independent of both servers.
//
//   httpload PORT CONNS SECS [--path P] [--method M] [--body BYTES] [--newconn] [--rate R] [--threads T]
//
// Closed loop by default: every connection sends the next request as soon as the last response is complete. With
// --rate R the load is open loop: R requests per second in all, on a fixed schedule over the connections, and each
// latency is measured from the request's intended send time, so a server that falls behind is charged for the delay.
// --newconn opens a connection per request (and asks the server to close it). --body BYTES sends that many bytes with
// the request. Prints one JSON line: requests per second, latency percentiles in microseconds and errors.
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;

struct Plan {
    port: u16,
    head: Vec<u8>,
    body: Vec<u8>,
    newconn: bool,
}

async fn exchange(stream: &mut TcpStream, plan: &Plan, buffer: &mut [u8]) -> Result<bool, ()> {
    stream.write_all(&plan.head).await.map_err(|_| ())?;
    if !plan.body.is_empty() {
        stream.write_all(&plan.body).await.map_err(|_| ())?;
    }
    let mut got = 0;
    loop {
        let n = stream.read(&mut buffer[got..]).await.map_err(|_| ())?;
        if n == 0 {
            return Err(());
        }
        got += n;
        if let Some(end) = buffer[..got].windows(4).position(|w| w == b"\r\n\r\n") {
            let head = String::from_utf8_lossy(&buffer[..end]).to_lowercase();
            let status_ok = head.starts_with("http/1.1 2");
            let length: usize = head.lines().find_map(|line| line.strip_prefix("content-length:")).and_then(|v| v.trim().parse().ok()).unwrap_or(0);
            if got >= end + 4 + length {
                return Ok(status_ok);
            }
        }
    }
}

async fn connect(port: u16) -> TcpStream {
    let stream = loop {
        match TcpStream::connect(("127.0.0.1", port)).await {
            Ok(s) => break s,
            Err(_) => tokio::time::sleep(Duration::from_millis(2)).await,
        }
    };
    stream.set_nodelay(true).unwrap();
    stream
}

async fn worker(plan: std::sync::Arc<Plan>, until: Instant, warm: Instant, interval: Option<Duration>, offset: Duration) -> (Vec<u32>, u64) {
    let mut latencies = Vec::new();
    let mut errors = 0u64;
    let mut buffer = vec![0u8; 65536];
    let mut stream = if plan.newconn { None } else { Some(connect(plan.port).await) };
    let start = Instant::now() + offset;
    let mut n: u32 = 0;
    loop {
        let intended = match interval {
            Some(i) => {
                let t = start + i * n;
                n += 1;
                // Tokio's timer ticks at a millisecond, which would be charged to the server: sleep until just before the
                // intended time, then yield until it arrives.
                let now = Instant::now();
                if t > now + Duration::from_millis(2) {
                    tokio::time::sleep(t - now - Duration::from_millis(2)).await;
                }
                while Instant::now() < t {
                    tokio::task::yield_now().await;
                }
                t
            }
            None => Instant::now(),
        };
        if Instant::now() >= until {
            break;
        }
        if plan.newconn {
            stream = Some(connect(plan.port).await);
        }
        let ok = exchange(stream.as_mut().unwrap(), &plan, &mut buffer).await;
        match ok {
            Ok(true) => {
                if intended >= warm {
                    latencies.push(intended.elapsed().as_micros() as u32);
                }
            }
            Ok(false) => errors += 1,
            Err(()) => {
                errors += 1;
                stream = if plan.newconn { None } else { Some(connect(plan.port).await) };
            }
        }
        if plan.newconn {
            stream = None;
        }
    }
    (latencies, errors)
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let port: u16 = args[1].parse().unwrap();
    if args[2] == "idle" {
        let count: usize = args[3].parse().unwrap();
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        rt.block_on(async {
            let mut held = Vec::new();
            for _ in 0..count {
                held.push(TcpStream::connect(("127.0.0.1", port)).await.unwrap());
            }
            println!("opened {}", held.len());
            let mut byte = [0u8; 1];
            let _ = tokio::io::stdin().read(&mut byte).await;
        });
        return;
    }
    let conns: usize = args[2].parse().unwrap();
    let secs: f64 = args[3].parse().unwrap();
    let mut path = "/healthz".to_string();
    let mut method = "GET".to_string();
    let mut body = 0usize;
    let mut newconn = false;
    let mut rate = 0f64;
    let mut threads = 3usize;
    let mut i = 4;
    while i < args.len() {
        match args[i].as_str() {
            "--path" => { path = args[i + 1].clone(); i += 1; }
            "--method" => { method = args[i + 1].clone(); i += 1; }
            "--body" => { body = args[i + 1].parse().unwrap(); i += 1; }
            "--rate" => { rate = args[i + 1].parse().unwrap(); i += 1; }
            "--threads" => { threads = args[i + 1].parse().unwrap(); i += 1; }
            "--newconn" => newconn = true,
            other => panic!("unknown option {other}"),
        }
        i += 1;
    }
    let mut head = format!("{method} {path} HTTP/1.1\r\nHost: bench\r\n");
    if newconn {
        head.push_str("Connection: close\r\n");
    }
    if body > 0 {
        head.push_str(&format!("Content-Type: application/octet-stream\r\nContent-Length: {body}\r\n"));
    }
    head.push_str("\r\n");
    let plan = std::sync::Arc::new(Plan { port, head: head.into_bytes(), body: vec![b'x'; body], newconn });
    let rt = tokio::runtime::Builder::new_multi_thread().worker_threads(threads).enable_all().build().unwrap();
    rt.block_on(async {
        let warm_for = Duration::from_millis(500);
        let began = Instant::now();
        let until = began + warm_for + Duration::from_secs_f64(secs);
        let warm = began + warm_for;
        let interval = if rate > 0.0 { Some(Duration::from_secs_f64(conns as f64 / rate)) } else { None };
        let mut tasks = Vec::new();
        for c in 0..conns {
            let offset = interval.map(|i| i * c as u32 / conns as u32).unwrap_or_default();
            tasks.push(tokio::spawn(worker(plan.clone(), until, warm, interval, offset)));
        }
        let mut all: Vec<u32> = Vec::new();
        let mut errors = 0;
        for task in tasks {
            let (l, e) = task.await.unwrap();
            all.extend(l);
            errors += e;
        }
        all.sort_unstable();
        let at = |p: f64| if all.is_empty() { 0 } else { all[((all.len() as f64 - 1.0) * p) as usize] };
        println!(
            "{{\"requests_per_second\": {:.0}, \"p50_us\": {}, \"p99_us\": {}, \"p999_us\": {}, \"errors\": {}}}",
            all.len() as f64 / secs,
            at(0.5),
            at(0.99),
            at(0.999),
            errors
        );
    });
}
