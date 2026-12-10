import aukio from "github.com/nicodes/aukio@v0.4.1";
import puffin from "../..";
import platform.aukio;
import os;
import std;
import tasks;

// goose run examples/timeouts/main.goose [-- PORT]
//   curl 'localhost:8080/wait?ms=100'       finishes
//   curl 'localhost:8080/wait?ms=5000'      503 after 1 second: the route's own deadline
fn main() {
    var port = 8080;
    let a = args();
    if a.len > 1 { let p, ok = parse_int(a[1]); if ok { port = p; } }
    let routes = [
        puffin::with_timeout(puffin::get("/wait", "wait"), 1000),
        puffin::get("/cleanups", "count"),
    ];
    let cfg = puffin::Config { port: port as! u16, header_timeout_ms: 5000, idle_timeout_ms: 30000, grace_ms: 200 };
    let e = puffin::serve(tasks, layers, routes[..], cfg);
    if e != aukio::Err.Ok { print("listen failed: ", e); return; }
    print("listening on port ", port);
    aukio::run(tasks);
}
