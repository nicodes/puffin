import aukio from "github.com/nicodes/aukio@v0.5.0";
import puffin from "../..";
import platform.aukio;
import os;
import std;
import tasks;

// goose run examples/hello/main.goose [-- PORT]    then:   curl 'localhost:8080/?who=ada'
fn main() {
    var port = 8080;
    let a = args();
    if a.len > 1 { let p, ok = parse_int(a[1]); if ok { port = p; } }
    let routes = [puffin::get("/", "hello"), puffin::get("/healthz", "health")];
    let e = puffin::serve(tasks, layers, routes[..], puffin::Config { port: port as! u16 });
    if e != aukio::Err.Ok { print("listen failed: ", e); return; }
    print("listening on port ", port);
    aukio::run(tasks);
}
