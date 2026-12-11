// The Puffin server of the HTTP comparison (the axum side is benchmarks/reference/src/bin/axum_bench.rs): plaintext, a small JSON
// route with a query, a 16-item JSON page, a two-parameter path, a three-field query, a body upload that reports its length,
// and 64 literal routes with a parameter. Build it in release mode and give it the port:
//     goose build benchmarks/server/main.goose -o puffin-bench && ./puffin-bench 18701
import aukio from "github.com/nicodes/aukio@v0.5.0";
import puffin from "../..";
import platform.aukio;
import os;
import std;
import tasks;

fn main() {
    var port = 8080;
    let a = args();
    if a.len > 1 { let p, ok = parse_int(a[1]); if ok { port = p; } }
    var routes: puffin::Route[>..] = [];
    routes.push(puffin::get("/healthz", "health"));
    routes.push(puffin::get("/hello", "hello"));
    routes.push(puffin::get("/page", "page"));
    routes.push(puffin::get("/users/{id}/posts/{post}", "user"));
    routes.push(puffin::get("/search", "search"));
    routes.push(puffin::post("/upload", "upload"));
    routes.push(puffin::get("/blob/{kb}", "blob"));
    for n in 500 {
        var pattern: u8[>..] = [];
        format(pattern, "/many/s", n, "/{id}");
        routes.push(puffin::get(pattern[..], "item"));
    }
    for n in 64 {
        var pattern: u8[>..] = [];
        format(pattern, "/api/v1/resource", n, "/{id}");
        routes.push(puffin::get(pattern[..], "item"));
    }
    let e = puffin::serve(tasks, layers, routes[..], puffin::Config { port: port as! u16, body_capacity: 1048576, write_buffer: 524288 });
    if e != aukio::Err.Ok { print("listen failed: ", e); return; }
    print("listening on port ", port);
    aukio::run(tasks);
}
