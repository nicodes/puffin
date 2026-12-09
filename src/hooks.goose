import src.types;
import src.http;
import src.state;
import src.respond;
namespace puffin;

// Layers: hooks that run around every request. A layer is a struct; the application keeps one global struct whose fields
// are its layers, and passes it to `serve`. For each layer type there are two overloads, which an application writes for its
// own layers the same way Puffin does for the built-in ones:
//
//     fn puffin_before(l: MyLayer&, r: puffin::Req&, w: puffin::Writer&) -> puffin::Flow
//     fn puffin_after(l: MyLayer&, r: puffin::Req&, w: puffin::Writer&)
//
// `before` hooks run top to bottom, before the request is routed; one that fills `w` and returns `Flow.Respond` answers
// the request itself, and the remaining `before` hooks and the handler are skipped. `after` hooks run bottom to top on every
// response, including those a `before` hook or a rejection produced, and may adjust the status, add headers or replace the
// body. A layer is a global, so a rate limiter or counter is shared as written.

// A struct with no layers, for a server that wants none.
struct NoLayers {}

// Gives each request an identifier: the client's `X-Request-Id` when it sent a sensible one, otherwise a random one, and
// echoes it in the response.
struct RequestId {}

// Prints one line per response: the method, the path, the status and the time it took in microseconds.
struct AccessLog { enabled: bool = true }

// Cross-origin resource sharing. `origins` is `*` or a comma-separated list of allowed origins; a request from another
// origin gets no CORS headers. A preflight request (OPTIONS with `Access-Control-Request-Method`) is answered 204 by the
// layer itself.
struct Cors {
    origins:     u8[..256] = "*",
    methods:     u8[..96]  = "GET, POST, PUT, PATCH, DELETE, OPTIONS",
    headers:     u8[..160] = "content-type, authorization",
    max_age:     i64       = 600,
    credentials: bool      = false,
}

fn detail_hex_into(w: Writer&, v: u64) -> u8[>..] {
    var s: u8[>..] = [];
    for k in 16 {
        let d = ((v >> ((15 - k) * 4)) & 15) as! u8;
        s.push("0123456789abcdef"[d]);
    }
    return s;
}

// True when `origin` appears in the comma-separated `list`, or the list is `*`.
fn detail_origin_allowed(list: const u8[:], origin: const u8[:]) -> bool {
    if list == "*" { return true; }
    var i = 0;
    while i <= list.len {
        var e = i;
        while e < list.len && list[e] != ',' { e += 1; }
        var a = i;
        var z = e;
        while a < z && list[a] == ' ' { a += 1; }
        while z > a && list[z - 1] == ' ' { z -= 1; }
        if z > a && list[a..z] == origin { return true; }
        i = e + 1;
    }
    return false;
}
