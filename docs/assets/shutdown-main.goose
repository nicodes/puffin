import aukio from "github.com/nicodes/aukio@v0.4.0";
import puffin from "../..";
import platform.aukio;
import os;
import std;
import tasks;

// goose run examples/shutdown/main.goose [-- PORT]    then   curl localhost:8080/slow &   and press Ctrl-C: the curl completes.
fn main() {
    var port = 8080;
    let a = args();
    if a.len > 1 { let p, ok = parse_int(a[1]); if ok { port = p; } }
    let routes = [puffin::get("/slow", "slow")];
    let e = puffin::serve(tasks, layers, routes[..], puffin::Config { port: port as! u16 });
    if e != aukio::Err.Ok { print("listen failed: ", e); return; }
    aukio::spawn_detached(tasks, stopper { 10000 });
    print("listening on port ", port, "; Ctrl-C drains for 10 seconds");
    aukio::run(tasks);
    print("drained: ", puffin::drained(), ", served ", puffin::requests_served(), " requests");
}
