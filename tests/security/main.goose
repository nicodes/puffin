// Hostile input: request smuggling and desynchronisation attempts, protocol abuse, and a seeded fuzz of mutated requests.
// Every case must end in a valid response or a closed connection, and the server must hold no connection afterwards.
import aukio from "github.com/nicodes/aukio@v0.4.0";
import puffin from "../..";
import platform.aukio;
import tasks;

var out:  u8[>..] = [];
var seed: u64     = 88172645463325252;

fn rnd() -> u64 {
    seed = seed ^ (seed << 13);
    seed = seed ^ (seed >> 7);
    seed = seed ^ (seed << 17);
    return seed;
}

// How many HTTP responses are in `out`.
fn responses() -> i64 {
    var n = 0;
    for i in out.len { if i + 9 <= out.len && out[i..i + 9] == "HTTP/1.1 " { n += 1; } }
    return n;
}

fn case(label: const u8[:], raw: const u8[:]) {
    let r = puffin_testing::request(tasks, layers, raw, out);
    print(label, ": status ", r.status, " responses ", responses(), " close ", r.close, " open ", puffin::open_connections());
    out.clear();
}

fn main() {
    aukio_testing::use_sim(7);
    let routes = [puffin::get("/healthz", "health"), puffin::post("/raw", "raw")];
    puffin::setup(tasks, routes[..], puffin::Config { read_buffer: 1024, body_capacity: 4096, max_headers: 16, max_uri: 128 });
    print("== desynchronisation: one request must never become two");
    case("content-length then chunked", "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 6\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    case("chunked then content-length", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\nContent-Length: 6\r\n\r\n0\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    case("obfuscated transfer-encoding", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding : chunked\r\nContent-Length: 4\r\n\r\n0\r\n\r\n");
    case("tab before value", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding:\tchunked\r\n\r\n0\r\n\r\n");
    case("two content-lengths", "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 0\r\nContent-Length: 40\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    case("comma list of lengths", "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 0, 40\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    case("chunk size with sign", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n+5\r\nhello\r\n0\r\n\r\n");
    case("chunk size too long", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n00000000000000000000005\r\nhello\r\n0\r\n\r\n");
    case("chunk size overflow", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\nFFFFFFFFFFFFFFFFF\r\nhello\r\n0\r\n\r\n");
    case("bare line feed in chunk head", "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n5\nhello\r\n0\r\n\r\n");
    case("request line with bare cr", "GET /healthz\rX HTTP/1.1\r\nHost: t\r\n\r\n");
    case("header with bare cr", "GET /healthz HTTP/1.1\r\nHost: t\rX: y\r\n\r\n");
    case("space in header name", "GET /healthz HTTP/1.1\r\nHo st: t\r\n\r\n");
    case("missing host", "GET /healthz HTTP/1.1\r\n\r\n");
    case("two hosts", "GET /healthz HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n");
    case("pipelined after an error", "GET /healthz HTTP/1.1\r\nHost: t\r\nContent-Length: x\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    print("== abuse");
    case("nul in path", "GET /heal\x00thz HTTP/1.1\r\nHost: t\r\n\r\n");
    case("encoded nul in path", "GET /%00 HTTP/1.1\r\nHost: t\r\n\r\n");
    case("raw high bytes in header", "GET /healthz HTTP/1.1\r\nHost: t\r\nX: \xff\xfe\r\n\r\n");
    case("expect something else", "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 1\r\nExpect: magic\r\n\r\nx");
    case("connect method", "CONNECT t:443 HTTP/1.1\r\nHost: t\r\n\r\n");
    case("trace method", "TRACE /healthz HTTP/1.1\r\nHost: t\r\n\r\n");
    case("http 0.9 style", "GET /healthz\r\n\r\n");
    case("http 2 preface", "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
    case("tls client hello", "\x16\x03\x01\x02\x00\x01\x00\x01\xfc\x03\x03");
    case("only crlf", "\r\n\r\n\r\n\r\n");
    case("empty", "");
    case("one huge header value", "GET /healthz HTTP/1.1\r\nHost: t\r\nX: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\r\n\r\n");
    print("== seeded fuzz: mutated valid requests");
    let corpus = [
        "GET /healthz HTTP/1.1\r\nHost: t\r\nAccept: */*\r\n\r\n",
        "POST /raw HTTP/1.1\r\nHost: t\r\nContent-Length: 11\r\n\r\nhello world",
        "POST /raw HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
        "GET /healthz?a=1&b=%20 HTTP/1.1\r\nHost: t\r\nConnection: keep-alive\r\n\r\nGET /healthz HTTP/1.1\r\nHost: t\r\n\r\n",
    ];
    var answered = 0;
    var closed_silently = 0;
    var internal = 0;
    var statuses = [0; 6];
    for round in 600 {
        var m: u8[>..] = [];
        m.append(corpus[(rnd() % 4) as i64]);
        let edits = 1 + (rnd() % 4) as i64;
        for e in edits {
            let at = (rnd() % (m.len as u64 + 1)) as i64;
            let kind = rnd() % 4;
            if kind == 0 && m.len > 1 && at < m.len { m[at] = (rnd() & 255) as! u8; }
            else if kind == 1 && at < m.len { m[at] = "\r\n :;,-0aZ"[(rnd() % 10) as i64]; }
            else if kind == 2 { var t: u8[>..] = []; t.append(m[..at]); t.push((rnd() & 255) as! u8); t.append(m[at..]); m.clear(); m.append(t[..]); }
            else if at + 1 < m.len { var t: u8[>..] = []; t.append(m[..at]); t.append(m[at + 1..]); m.clear(); m.append(t[..]); }
        }
        let r = puffin_testing::request(tasks, layers, m[..], out);
        let n = responses();
        if r.status == 500 || r.status == 503 { internal += 1; }
        if n > 0 { answered += 1; statuses[(r.status / 100) as i64 % 6] += 1; } else { closed_silently += 1; }
        // a response, when there is one, must be well formed
        if n > 0 && (!r.ok && r.body_len > 0 && out.len < r.head_len) { print("malformed response in round ", round); }
        out.clear();
        if puffin::open_connections() != 0 { print("round ", round, " leaked a connection"); }
    }
    print("answered ", answered, " closed without a response ", closed_silently, " by class 2xx ", statuses[2], " 4xx ", statuses[4], " 5xx ", statuses[5], " internal errors ", internal);
    print("held by the runtime: ", aukio_testing::held());
}
