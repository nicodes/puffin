// A closed-loop HTTP/1.1 load generator, independent of both servers: `loadgen PORT CONNECTIONS SECONDS [TARGET]` keeps
// CONNECTIONS keep-alive connections each sending `GET TARGET` (default /healthz) as soon as the last response is complete, and prints
// requests per second and latency percentiles in microseconds. `loadgen PORT idle N` opens N connections, sends nothing, and
// waits for a byte on stdin, so a caller can read the server's memory.
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;

async fn worker(port: u16, until: Instant, request: Vec<u8>) -> Vec<u32> {
    let mut stream = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    stream.set_nodelay(true).unwrap();
    let mut latencies = Vec::new();
    let mut buffer = [0u8; 4096];
    while Instant::now() < until {
        let started = Instant::now();
        stream.write_all(&request).await.unwrap();
        // the response is complete when its head is followed by Content-Length body bytes
        let mut got = 0;
        loop {
            let n = stream.read(&mut buffer[got..]).await.unwrap();
            if n == 0 {
                return latencies;
            }
            got += n;
            if let Some(end) = buffer[..got].windows(4).position(|w| w == b"\r\n\r\n") {
                let head = String::from_utf8_lossy(&buffer[..end]).to_lowercase();
                let length: usize = head
                    .lines()
                    .find_map(|line| line.strip_prefix("content-length:"))
                    .and_then(|v| v.trim().parse().ok())
                    .unwrap_or(0);
                if got >= end + 4 + length {
                    break;
                }
            }
        }
        latencies.push(started.elapsed().as_micros() as u32);
    }
    latencies
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let port: u16 = args[1].parse().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().unwrap();
    runtime.block_on(async {
        if args[2] == "idle" {
            let count: usize = args[3].parse().unwrap();
            let mut held = Vec::new();
            for _ in 0..count {
                held.push(TcpStream::connect(("127.0.0.1", port)).await.unwrap());
            }
            println!("opened {}", held.len());
            let mut byte = [0u8; 1];
            let _ = tokio::io::stdin().read(&mut byte).await;
            return;
        }
        let connections: usize = args[2].parse().unwrap();
        let seconds: u64 = args[3].parse().unwrap();
        let target = args.get(4).map(|t| t.as_str()).unwrap_or("/healthz");
        let request = format!("GET {} HTTP/1.1\r\nHost: bench\r\n\r\n", target).into_bytes();
        let until = Instant::now() + Duration::from_secs(seconds);
        let mut tasks = Vec::new();
        for _ in 0..connections {
            tasks.push(tokio::spawn(worker(port, until, request.clone())));
        }
        let mut all: Vec<u32> = Vec::new();
        for task in tasks {
            all.extend(task.await.unwrap());
        }
        all.sort_unstable();
        let at = |p: f64| all[((all.len() as f64 - 1.0) * p) as usize];
        println!(
            "{{\"requests_per_second\": {:.0}, \"p50_us\": {}, \"p99_us\": {}, \"p999_us\": {}}}",
            all.len() as f64 / seconds as f64,
            at(0.5),
            at(0.99),
            at(0.999)
        );
    });
}
