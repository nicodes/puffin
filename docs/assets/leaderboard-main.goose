import aukio from "github.com/nicodes/aukio@v0.4.0";
import puffin from "../..";
import platform.aukio;
import os;
import std;
import tasks;

// goose run examples/leaderboard/main.goose [-- PORT]
//   curl -X POST localhost:8080/replays -H 'content-type: application/json' -d '{"player":"ada","score":120,"replay":"AAAA"}'
//   curl 'localhost:8080/boards/default?limit=5'
fn main() {
    var port = 8080;
    let a = args();
    if a.len > 1 { let p, ok = parse_int(a[1]); if ok { port = p; } }
    let routes = [
        puffin::with_timeout(puffin::post("/replays", "submit"), 2000),
        puffin::get("/boards/{name}", "board"),
        puffin::get("/healthz", "health"),
        puffin::get("/readyz", "readiness"),
    ];
    let e = puffin::serve(tasks, layers, routes[..], puffin::Config { port: port as! u16, body_capacity: 65536 });
    if e != aukio::Err.Ok { print("listen failed: ", e); return; }
    aukio::spawn_detached(tasks, stopper { 15000 });
    ready = true;
    print("listening on port ", port);
    aukio::run(tasks);
}
