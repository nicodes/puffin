import aukio from "github.com/nicodes/aukio@v0.4.0";
import puffin from "../..";
import platform.aukio;
import os;
import std;
import tasks;

// goose run examples/json_api/main.goose [-- PORT]
//   curl -X POST localhost:8080/notes -H 'content-type: application/json' -d '{"title":"write docs"}'
//   curl 'localhost:8080/notes?limit=5'
fn main() {
    var port = 8080;
    let a = args();
    if a.len > 1 { let p, ok = parse_int(a[1]); if ok { port = p; } }
    let routes = [
        puffin::post("/notes", "create"),
        puffin::get("/notes", "list"),
        puffin::get("/notes/{id}", "get"),
        puffin::delete("/notes/{id}", "remove"),
    ];
    let e = puffin::serve(tasks, layers, routes[..], puffin::Config { port: port as! u16 });
    if e != aukio::Err.Ok { print("listen failed: ", e); return; }
    print("listening on port ", port);
    aukio::run(tasks);
}
