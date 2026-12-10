// main.goose: user-space microbenchmarks of Puffin's hot functions, one per process, with no sockets: the head parser on a
// plain and a header-heavy request, the head scan, and the router among 3 and among 500 sibling routes.
//     goose build benchmarks/parse/main.goose -o puffin-parse && ./puffin-parse head32 100000
// Prints `name n ns/op`. Pair it with `benchmarks` instruction counts (user-space instructions do not move with the machine).
import aukio from "github.com/nicodes/aukio@v0.4.1";
import puffin from "../..";
import platform.aukio;
import os;
import std;

var head1:  u8[>..] = [];
var head32: u8[>..] = [];

fn parse_n(s: const u8[:]) -> i64 {
    var p: i64 = 0;
    for i in s.len { p = p * 10 + (s[i] - '0'); }
    return p;
}

fn build() {
    head1.append("GET /healthz HTTP/1.1\r\nHost: bench\r\n\r\n");
    head32.append("GET /healthz HTTP/1.1\r\nHost: bench\r\n");
    for k in 32 {
        var line: u8[>..] = [];
        format(line, "X-Bench-Header-", k / 10, k % 10, ": value-of-the-bench-header-", k / 10, k % 10, "-0123456789\r\n");
        head32.append(line[..]);
    }
    head32.append("\r\n");
}

fn run_head(raw: const u8[:], n: i64) -> i64 {
    var r = puffin::Req {};
    var total = 0;
    for i in n {
        var scan = 0;
        var err = puffin::ParseErr.None;
        let len = puffin::detail_find_head_end(raw, scan, 8192, err);
        r.buf = raw;
        puffin::detail_parse_head(raw[..len], r, 64, 4096);
        total += len + r.nheaders;
    }
    return total;
}

fn run_scan(raw: const u8[:], n: i64) -> i64 {
    var total = 0;
    for i in n {
        var scan = 0;
        var err = puffin::ParseErr.None;
        total += puffin::detail_find_head_end(raw, scan, 8192, err);
    }
    return total;
}

fn run_route(n: i64, path: const u8[:]) -> i64 {
    var r = puffin::Req {};
    r.method = puffin::Method.Get;
    r.buf = path;
    r.path = puffin::Span { 0, path.len as! u16 };
    var total = 0;
    for i in n { total += puffin::detail_lookup(r, path).route; }
    return total;
}

fn main() {
    let a = args();
    assert(a.len > 2);
    let name = a[1];
    let n = parse_n(a[2]);
    build();
    var routes: puffin::Route[>..] = [];
    for k in 5 { var p: u8[>..] = []; format(p, "/s", k, "/{id}"); routes.push(puffin::get(p[..], "h")); }
    for k in 500 { var p: u8[>..] = []; format(p, "/many/s", k, "/{id}"); routes.push(puffin::get(p[..], "h")); }
    puffin::detail_build_routes(routes[..]);
    let started = clock_ns();
    var sink = 0;
    if name == "head1" { sink = run_head(head1[..], n); }
    else if name == "head32" { sink = run_head(head32[..], n); }
    else if name == "scan32" { sink = run_scan(head32[..], n); }
    else if name == "route_few" { sink = run_route(n, "/s3/42"); }
    else if name == "route_many_first" { sink = run_route(n, "/many/s0/42"); }
    else if name == "route_many_last" { sink = run_route(n, "/many/s499/42"); }
    else { print("unknown"); return; }
    let took = clock_ns() - started;
    print(name, " ", n, " ", took / n, " ns/op (", sink, ")");
}
