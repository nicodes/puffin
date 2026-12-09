import aukio from "github.com/nicodes/aukio@v0.3.0";
import puffin from "../..";
import platform.aukio;
import os;
import std;
import tasks;

// API_KEY=secret goose run examples/auth/main.goose [-- PORT]    then:   curl -H 'authorization: Bearer secret' localhost:8080/me
fn main() {
    var port = 8080;
    let a = args();
    if a.len > 1 { let p, ok = parse_int(a[1]); if ok { port = p; } }
    var key: u8[>..] = [];
    if !env("API_KEY", key) || key.len == 0 || key.len > 64 { print("set API_KEY (1 to 64 bytes)"); return; }
    layers.auth.key.append(key[..]);
    let routes = [puffin::get("/me", "me"), puffin::get("/healthz", "health")];
    let e = puffin::serve(tasks, layers, routes[..], puffin::Config { port: port as! u16 });
    if e != aukio::Err.Ok { print("listen failed: ", e); return; }
    print("listening on port ", port);
    aukio::run(tasks);
}
