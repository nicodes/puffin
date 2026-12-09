import aukio from "github.com/nicodes/aukio@v0.2.2";
import puffin from "../..";
import platform.aukio;
import tasks;

var out: u8[>..] = [];

fn routes_table() -> puffin::Route[>..] {
    var r: puffin::Route[>..] = [];
    r.push(puffin::get("/users/{id}", "get_user"));
    r.push(puffin::put("/users/{id}", "put_user"));
    r.push(puffin::post("/users", "post_user"));
    r.push(puffin::get("/hdr", "echo_header"));
    r.push(puffin::get("/secret", "secret"));
    r.push(puffin::post("/raw", "raw"));
    r.push(puffin::get("/healthz", "health"));
    r.push(puffin::get("/slow", "slow"));
    r.push(puffin::with_timeout(puffin::get("/slow2", "slow"), 100));
    r.push(puffin::get("/old", "redirect"));
    r.push(puffin::post("/form", "form"));
    r.push(puffin::fallback("missing"));
    return r;
}

fn show(label: const u8[:], r: puffin_testing::Response) {
    print(label, ": ", r.status, " ", puffin_testing::body(out[..], r), " close=", r.close);
    out.clear();
}

// Sends one request on a fresh connection and prints the status line, a few headers and the body.
fn go(label: const u8[:], raw: const u8[:]) {
    let r = puffin_testing::request(tasks, layers, raw, out);
    var line: u8[>..] = [];
    format(line, label, ": ", r.status);
    for name in ["content-type", "allow", "location", "access-control-allow-origin", "www-authenticate"] {
        let v = puffin_testing::header(out[..], r, name);
        if v.len > 0 { format(line, " ", name, "=", v); }
    }
    if puffin_testing::header(out[..], r, "x-request-id").len == 32 { format(line, " rid"); }
    if r.close { format(line, " close"); }
    if r.body_len > 0 { format(line, " | ", puffin_testing::body(out[..], r)); }
    print(line[..]);
    out.clear();
}

fn json_post(path: const u8[:], body: const u8[:]) -> u8[>..] {
    var s: u8[>..] = [];
    format(s, "POST ", path, " HTTP/1.1\r\nHost: t\r\nContent-Type: application/json\r\nContent-Length: ", body.len, "\r\n\r\n", body);
    return s;
}

fn basics() {
    print("== routing and extraction");
    go("health", "GET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    go("head", "HEAD /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    go("user", "GET /users/42?n=3&sort=Desc HTTP/1.1\r\nHost: t\r\n\r\n");
    go("user defaults", "GET /users/7 HTTP/1.1\r\nHost: t\r\n\r\n");
    go("percent in path", "GET /users/9?q=a%20b&n=%33 HTTP/1.1\r\nHost: t\r\n\r\n");
    go("bad path number", "GET /users/abc HTTP/1.1\r\nHost: t\r\n\r\n");
    go("bad query enum", "GET /users/1?sort=Sideways HTTP/1.1\r\nHost: t\r\n\r\n");
    go("unknown route", "GET /nope HTTP/1.1\r\nHost: t\r\n\r\n");
    go("wrong method", "DELETE /users/1 HTTP/1.1\r\nHost: t\r\n\r\n");
    go("options", "OPTIONS /users/1 HTTP/1.1\r\nHost: t\r\n\r\n");
    go("header extractor", "GET /hdr HTTP/1.1\r\nHost: t\r\nX-Trace: abc\r\n\r\n");
    go("bearer ok", "GET /secret HTTP/1.1\r\nHost: t\r\nAuthorization: Bearer letmein\r\n\r\n");
    go("bearer wrong", "GET /secret HTTP/1.1\r\nHost: t\r\nAuthorization: Bearer nope\r\n\r\n");
    go("bearer missing", "GET /secret HTTP/1.1\r\nHost: t\r\n\r\n");
    go("redirect", "GET /old HTTP/1.1\r\nHost: t\r\n\r\n");
    go("form", "POST /form HTTP/1.1\r\nHost: t\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 11\r\n\r\nn=5&q=a+b%21");
}

fn bodies() {
    print("== bodies");
    go("json post", json_post("/users", "{\"name\":\"ada\",\"age\":36}")[..]);
    go("json default field", json_post("/users", "{\"name\":\"bo\"}")[..]);
    go("json missing field", json_post("/users", "{\"age\":3}")[..]);
    go("json bad syntax", json_post("/users", "{\"name\":")[..]);
    go("json wrong type", json_post("/users", "{\"name\":5}")[..]);
    go("json unknown field", json_post("/users", "{\"name\":\"x\",\"zzz\":[1,{\"a\":2}]}")[..]);
    go("json wrong media type", "POST /users HTTP/1.1\r\nHost: t\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\n{}");
    go("path and body", "PUT /users/5 HTTP/1.1\r\nHost: t\r\nContent-Type: application/json\r\nContent-Length: 22\r\n\r\n{\"name\":\"z\",\"age\":61}  ");
    go("raw body", "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 5\r\n\r\nhello");
    go("chunked body", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6;ext=1\r\n world\r\n0\r\nX-Trailer: 1\r\n\r\n");
    go("bad chunk size", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nhello\r\n0\r\n\r\n");
    go("chunk missing crlf", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhelloXX0\r\n\r\n");
    go("smuggling", "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n");
    go("body too large", "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 99999999\r\n\r\n");
    go("truncated body", "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 50\r\n\r\nshort");
}

fn connections() {
    print("== keep-alive, pipelining, Expect");
    var c = puffin_testing::connect(tasks, layers);
    puffin_testing::send(tasks, c, "GET /healthz HTTP/1.1\r\nHost: t\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\nConnection: close\r\n\r\n");
    puffin_testing::recv(tasks, c, out);
    var n = 0;
    for i in out.len { if i + 8 <= out.len && out[i..i + 8] == "HTTP/1.1" { n += 1; } }
    print("pipelined responses: ", n, " closed by server: ", puffin_testing::closed_by_server(tasks, c));
    out.clear();
    puffin_testing::close(c);
    puffin_testing::settle(tasks);

    var k = puffin_testing::connect(tasks, layers);
    puffin_testing::send(tasks, k, "GET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    puffin_testing::recv(tasks, k, out);
    let first = out.len > 0;
    out.clear();
    puffin_testing::send(tasks, k, "GET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    puffin_testing::recv(tasks, k, out);
    print("keep-alive: second request on the same connection answered: ", first && out.len > 0, " open: ", puffin::open_connections());
    out.clear();
    puffin_testing::close(k);
    puffin_testing::settle(tasks);
    print("open after client closed: ", puffin::open_connections());

    var e = puffin_testing::connect(tasks, layers);
    puffin_testing::send(tasks, e, "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 5\r\nExpect: 100-continue\r\n\r\n");
    puffin_testing::recv(tasks, e, out);
    print("after head: ", out[..]);
    out.clear();
    puffin_testing::send(tasks, e, "hello");
    puffin_testing::recv(tasks, e, out);
    let r = puffin_testing::parse_response(out[..]);
    print("after body: ", r.status, " ", puffin_testing::body(out[..], r));
    out.clear();
    puffin_testing::close(e);
    puffin_testing::settle(tasks);
    var x = puffin_testing::connect(tasks, layers);
    puffin_testing::send(tasks, x, "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 99999999\r\nExpect: 100-continue\r\n\r\n");
    puffin_testing::recv(tasks, x, out);
    let rx = puffin_testing::parse_response(out[..]);
    print("expect with a body that is too large: ", rx.status, " close=", rx.close);
    out.clear();
    puffin_testing::close(x);
    puffin_testing::settle(tasks);
}

fn timeouts() {
    print("== timeouts on the virtual clock");
    // idle keep-alive
    var c = puffin_testing::connect(tasks, layers);
    puffin_testing::advance(tasks, 59999);
    puffin_testing::recv(tasks, c, out);
    print("idle 59999 ms: bytes ", out.len);
    out.clear();
    puffin_testing::advance(tasks, 1);
    puffin_testing::recv(tasks, c, out);
    print("idle 60000 ms: bytes ", out.len, " closed ", puffin_testing::closed_by_server(tasks, c));
    out.clear();
    puffin_testing::close(c);
    puffin_testing::settle(tasks);
    // a slow head (slowloris): the whole head must arrive within header_timeout_ms of its first byte
    var s = puffin_testing::connect(tasks, layers);
    puffin_testing::send(tasks, s, "GET /heal");
    puffin_testing::advance(tasks, 9999);
    puffin_testing::send(tasks, s, "thz HTT");
    puffin_testing::advance(tasks, 1);
    puffin_testing::recv(tasks, s, out);
    let rs = puffin_testing::parse_response(out[..]);
    print("slow head at 10000 ms: ", rs.status, " close=", rs.close);
    out.clear();
    puffin_testing::close(s);
    puffin_testing::settle(tasks);
    // a slow body
    var b = puffin_testing::connect(tasks, layers);
    puffin_testing::send(tasks, b, "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 10\r\n\r\nabc");
    puffin_testing::advance(tasks, 29999);
    print("slow body 29999 ms: ", puffin_testing::closed_by_server(tasks, b));
    puffin_testing::advance(tasks, 1);
    puffin_testing::recv(tasks, b, out);
    let rb = puffin_testing::parse_response(out[..]);
    print("slow body 30000 ms: ", rb.status, " close=", rb.close);
    out.clear();
    puffin_testing::close(b);
    puffin_testing::settle(tasks);
    // a slow handler with a per-route timeout of 100 ms and a grace of 100 ms
    var h = puffin_testing::connect(tasks, layers);
    cleaned = 0;
    puffin_testing::send(tasks, h, "GET /slow2 HTTP/1.1\r\nHost: t\r\n\r\n");
    puffin_testing::advance(tasks, 99);
    puffin_testing::recv(tasks, h, out);
    print("handler at 99 ms: bytes ", out.len);
    puffin_testing::advance(tasks, 1);
    puffin_testing::recv(tasks, h, out);
    let rh = puffin_testing::parse_response(out[..]);
    print("handler at 100 ms: ", rh.status, " ", puffin_testing::body(out[..], rh), " cleaned ", cleaned);
    out.clear();
    puffin_testing::close(h);
    puffin_testing::settle(tasks);
    // the same handler with the server default of 30 s completes at 5 s
    var d = puffin_testing::connect(tasks, layers);
    puffin_testing::send(tasks, d, "GET /slow HTTP/1.1\r\nHost: t\r\n\r\n");
    puffin_testing::advance(tasks, 4999);
    puffin_testing::recv(tasks, d, out);
    print("default timeout, 4999 ms: bytes ", out.len);
    puffin_testing::advance(tasks, 1);
    puffin_testing::recv(tasks, d, out);
    let rd = puffin_testing::parse_response(out[..]);
    print("default timeout, 5000 ms: ", rd.status, " ", puffin_testing::body(out[..], rd));
    out.clear();
    puffin_testing::close(d);
    puffin_testing::settle(tasks);
    print("open at the end: ", puffin::open_connections());
}

fn hooks() {
    print("== CORS and request ids");
    go("preflight", "OPTIONS /users HTTP/1.1\r\nHost: t\r\nOrigin: https://app.example\r\nAccess-Control-Request-Method: POST\r\n\r\n");
    go("preflight, other origin", "OPTIONS /users HTTP/1.1\r\nHost: t\r\nOrigin: https://evil.example\r\nAccess-Control-Request-Method: POST\r\n\r\n");
    go("simple request with origin", "GET /healthz HTTP/1.1\r\nHost: t\r\nOrigin: https://app.example\r\n\r\n");
    go("error keeps the id", "GET /nope HTTP/1.1\r\nHost: t\r\n\r\n");
}

fn dial_client() -> puffin_testing::Client {
    let h = aukio::spawn(tasks, dial { 0 });
    puffin_testing::settle(tasks);
    return puffin_testing::Client { aukio::take_result(tasks.dial, h) };
}

fn shutdown_tests() {
    print("== graceful shutdown, with the accept loop and a listener");
    let routes = routes_table();
    // generous drain: the request in flight finishes, the idle connection closes at once
    print("listen: ", puffin::serve(tasks, layers, routes[..], puffin::Config { port: 0 }));
    var idle = dial_client();
    var busy = dial_client();
    puffin_testing::send(tasks, busy, "GET /slow HTTP/1.1\r\nHost: t\r\n\r\n");
    print("open before: ", puffin::open_connections());
    puffin::shutdown(tasks, layers, 10000);
    puffin_testing::settle(tasks);
    print("idle closed: ", puffin_testing::closed_by_server(tasks, idle), " open: ", puffin::open_connections());
    puffin_testing::advance(tasks, 5000);
    puffin_testing::recv(tasks, busy, out);
    let rb = puffin_testing::parse_response(out[..]);
    print("in flight finished: ", rb.status, " ", puffin_testing::body(out[..], rb), " close=", rb.close);
    out.clear();
    puffin_testing::advance(tasks, 100);
    print("drained: ", puffin::drained(), " open: ", puffin::open_connections());
    puffin_testing::close(idle);
    puffin_testing::close(busy);
    puffin_testing::settle(tasks);
    // short drain: the handler still running at the deadline is stopped and the connection is cut
    print("listen: ", puffin::serve(tasks, layers, routes[..], puffin::Config { port: 0 }));
    var late = dial_client();
    cleaned = 0;
    puffin_testing::send(tasks, late, "GET /slow HTTP/1.1\r\nHost: t\r\n\r\n");
    puffin::shutdown(tasks, layers, 1000);
    puffin_testing::advance(tasks, 989);
    print("before the deadline: open ", puffin::open_connections());
    puffin_testing::advance(tasks, 211);
    print("after the deadline: open ", puffin::open_connections(), " handler cancelled ", cleaned, " drained ", puffin::drained());
    puffin_testing::recv(tasks, late, out);
    print("bytes received: ", out.len, " closed ", puffin_testing::closed_by_server(tasks, late));
    out.clear();
    puffin_testing::close(late);
    puffin_testing::settle(tasks);
}

fn accept_tests() {
    print("== accepting: the connection limit and file-descriptor exhaustion");
    let routes = routes_table();
    print("listen: ", puffin::serve(tasks, layers, routes[..], puffin::Config { port: 0, max_conns: 2 }));
    var a = dial_client();
    var b = dial_client();
    var c = dial_client();
    print("open with a limit of 2: ", puffin::open_connections());
    puffin_testing::send(tasks, a, "GET /healthz HTTP/1.1\r\nHost: t\r\nConnection: close\r\n\r\n");
    puffin_testing::recv(tasks, a, out);
    out.clear();
    puffin_testing::close(a);
    puffin_testing::settle(tasks);
    puffin_testing::send(tasks, c, "GET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    puffin_testing::recv(tasks, c, out);
    let rc = puffin_testing::parse_response(out[..]);
    print("third connection served after a slot freed: ", rc.status, " open ", puffin::open_connections());
    out.clear();
    puffin_testing::close(b);
    puffin_testing::close(c);
    puffin_testing::settle(tasks);
    puffin::shutdown(tasks, layers, 100);
    puffin_testing::advance(tasks, 200);
    print("drained: ", puffin::drained());
}

fn limits_tests() {
    print("== limits");
    let routes = routes_table();
    puffin::setup(tasks, routes[..], puffin::Config { read_buffer: 1024, max_headers: 4, max_uri: 40, body_capacity: 2048, max_requests: 2 });
    var big: u8[>..] = [];
    format(big, "GET /healthz HTTP/1.1\r\nHost: t\r\nX: ");
    for i in 1100 { big.push('a'); }
    format(big, "\r\n\r\n");
    go("head over the read buffer", big[..]);
    go("too many headers", "GET /healthz HTTP/1.1\r\nHost: t\r\na: 1\r\nb: 1\r\nc: 1\r\nd: 1\r\ne: 1\r\n\r\n");
    go("uri too long", "GET /users/1111111111111111111111111111111111111111111 HTTP/1.1\r\nHost: t\r\n\r\n");
    go("body over the capacity", "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 4096\r\n\r\n");
    var chunks: u8[>..] = [];
    format(chunks, "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n");
    for k in 3 { format(chunks, "3e8\r\n"); for i in 1000 { chunks.push('x'); } format(chunks, "\r\n"); }
    format(chunks, "0\r\n\r\n");
    go("chunked body over the capacity", chunks[..]);
    var c = puffin_testing::connect(tasks, layers);
    puffin_testing::send(tasks, c, "GET /healthz HTTP/1.1\r\nHost: t\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    puffin_testing::recv(tasks, c, out);
    var n = 0;
    for i in out.len { if i + 8 <= out.len && out[i..i + 8] == "HTTP/1.1" { n += 1; } }
    print("max_requests 2: responses ", n, " closed ", puffin_testing::closed_by_server(tasks, c));
    out.clear();
    puffin_testing::close(c);
    puffin_testing::settle(tasks);
}

fn fault_tests() {
    print("== seeded faults");
    for seed in 3 {
        let routes = routes_table();
        puffin::setup(tasks, routes[..], puffin::Config {});
        aukio_testing::use_sim(seed + 10);
        aukio_testing::faults(seed + 10, aukio_testing::Faults { again: 300, short_io: 500, reset: 0 });
        var ok = 0;
        for i in 20 {
            let r = puffin_testing::request(tasks, layers, "GET /users/5?n=2 HTTP/1.1\r\nHost: t\r\n\r\n", out);
            if r.status == 200 && puffin_testing::body(out[..], r) == "{\"id\":5,\"name\":\"asc\",\"age\":2}" { ok += 1; } else if i < 4 { print("  status ", r.status, " raw ", out[..]); }
            out.clear();
        }
        print("seed ", seed + 10, ": ", ok, " of 20 requests answered correctly under short and spurious I/O");
    }
}

fn main() {
    aukio_testing::use_sim(1);
    let routes = routes_table();
    let problems = puffin::setup(tasks, routes[..], puffin::Config {});
    print("route problems: ", problems);
    basics();
    bodies();
    connections();
    timeouts();
    hooks();
    shutdown_tests();
    accept_tests();
    limits_tests();
    fault_tests();
    print("served ", puffin::requests_served(), " open ", puffin::open_connections());
}
