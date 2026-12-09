import aukio;
import src.types;
import src.http;
import src.state;
import src.server;
namespace puffin_testing;

// Testing on Aukio's simulation backend. A test selects the backend with `aukio_testing::use_sim(seed)`, sets the server up
// with `puffin::setup` (the routes and limits, without listening), and then drives whole connections through in-memory
// streams: the real parser, router, extractors, layers, handler tasks and timeouts, a virtual clock and no sockets. The
// client is plain test code, not a task: `connect` makes a stream pair and gives one end to a connection task, and
// `send`, `settle` and `recv` move bytes and run the tasks until they are idle. Faults come from
// `aukio_testing::faults`, and the same seed repeats a run exactly.

// The test's end of a connection.
struct Client { stream: aukio::TcpStream = aukio::TcpStream {} }

// A parsed response in a buffer of raw bytes: the status, where the body starts and how long the head is.
struct Response { ok: bool = false, status: i64 = 0, head_len: i64 = 0, body_off: i64 = 0, body_len: i64 = 0, close: bool = false }

// Opens a connection to the server: a stream pair whose far end is served by a connection task.
fn connect<TT, LL>(tasks: TT&, layers: LL&) -> Client {
    let p = aukio_testing::pipe(1048576);
    puffin::detail_attach(tasks, layers, p.b);
    settle(tasks);
    return Client { p.a };
}

// Runs the tasks until none can make progress without the clock moving.
fn settle<TT>(tasks: TT&) { aukio::poll(tasks, 100000); }

// Writes `data` to the server and lets the server read it. A write that the simulation refuses for now (`Err.Again`, from
// the pipe's size or an injected fault) is retried after the tasks have run.
fn send<TT>(tasks: TT&, c: Client&, data: const u8[:]) {
    // `sent` counts the bytes written: no slice of `data` is kept across a `settle`, because the program that calls this may
    // pass a slice of a growable global that the tasks it settles shrink (aukio-postgres's shared message buffer).
    var sent = 0;
    var stalled = 0;
    while sent < data.len && stalled < 200 {
        let w = aukio_testing::write(c.stream, data[sent..]);
        if w.err == aukio::Err.Again || (w.err == aukio::Err.Ok && w.n == 0) { stalled += 1; settle(tasks); continue; }
        if w.err != aukio::Err.Ok { break; }
        stalled = 0;
        sent += w.n;
        settle(tasks);
    }
    settle(tasks);
}

// Appends everything the server has sent so far to `out`. It keeps reading until the stream has been quiet for several
// rounds of the tasks, so injected short and spurious reads do not hide bytes that are there.
fn recv<TT>(tasks: TT&, c: Client&, out: u8[>..]&) {
    var buf: u8[4096] = [0; 4096];
    var quiet = 0;
    while quiet < 12 {
        let r = aukio_testing::read(c.stream, buf[..]);
        if r.err == aukio::Err.Ok && r.n > 0 { out.append(buf[..r.n]); quiet = 0; continue; }
        if r.err != aukio::Err.Again && r.err != aukio::Err.Ok { break; }
        if r.err == aukio::Err.Ok && r.n == 0 { break; }
        quiet += 1;
        settle(tasks);
    }
}

// True once the server has closed its end (reads see end of file).
fn closed_by_server<TT>(tasks: TT&, c: Client&) -> bool {
    var buf: u8[16] = [0; 16];
    for round in 12 {
        let r = aukio_testing::read(c.stream, buf[..]);
        if (r.err == aukio::Err.Ok && r.n == 0) || r.err == aukio::Err.Closed || r.err == aukio::Err.Reset { return true; }
        if r.err == aukio::Err.Ok { return false; }
        settle(tasks);
    }
    return false;
}

// Moves the virtual clock forward by `ms` and runs what that wakes.
fn advance<TT>(tasks: TT&, ms: i64) {
    aukio_testing::advance(ms * 1000000);
    settle(tasks);
}

// Closes the client's end.
fn close(c: Client&) { if c.stream.source != 0 { aukio::close(c.stream); } }

// Closes the client's writing half: the server sees the end of the request stream.
fn finish(c: Client&) { aukio::shutdown_write(c.stream); }

fn detail_lower(c: u8) -> u8 { return if c >= 'A' && c <= 'Z' { c + 32 } else { c }; }

// Parses the first response in `raw`.
fn parse_response(raw: const u8[:]) -> Response {
    var r = Response {};
    var e = -1;
    for i in raw.len {
        if i + 3 < raw.len && raw[i] == '\r' && raw[i + 1] == '\n' && raw[i + 2] == '\r' && raw[i + 3] == '\n' { e = i + 4; break; }
    }
    if e < 0 || raw.len < 12 { return r; }
    if raw[0..5] != "HTTP/" { return r; }
    var code = 0;
    for k in 3 { code = code * 10 + (raw[9 + k] - '0'); }
    r.status = code;
    r.head_len = e;
    r.body_off = e;
    r.ok = true;
    let cl = header(raw, r, "content-length");
    var n = 0;
    for i in cl.len { n = n * 10 + (cl[i] - '0'); }
    r.body_len = n;
    if raw.len - e < n { r.ok = false; r.body_len = raw.len - e; }
    r.close = header(raw, r, "connection") == "close";
    return r;
}

// The value of the response header `name` (lower case), or an empty slice.
fn header(raw: const u8[:], r: Response, name: const u8[:]) -> const u8[:] {
    var i = 0;
    // skip the status line
    while i + 1 < r.head_len && !(raw[i] == '\r' && raw[i + 1] == '\n') { i += 1; }
    i += 2;
    while i < r.head_len - 2 {
        var e = i;
        while e + 1 < r.head_len && !(raw[e] == '\r' && raw[e + 1] == '\n') { e += 1; }
        var colon = i;
        while colon < e && raw[colon] != ':' { colon += 1; }
        if colon - i == name.len {
            var same = true;
            for k in name.len { if detail_lower(raw[i + k]) != name[k] { same = false; } }
            if same {
                var v = colon + 1;
                while v < e && raw[v] == ' ' { v += 1; }
                return raw[v..e];
            }
        }
        i = e + 2;
    }
    return raw[0..0];
}

// The body of the response.
fn body(raw: const u8[:], r: Response) -> const u8[:] { return raw[r.body_off..r.body_off + r.body_len]; }

// One whole connection: sends `request` (which may hold several pipelined requests), closes the writing half, runs the
// tasks and appends what came back to `out`. Returns the first response in it.
fn request<TT, LL>(tasks: TT&, layers: LL&, request: const u8[:], out: u8[>..]&) -> Response {
    var c = connect(tasks, layers);
    send(tasks, c, request);
    finish(c);
    settle(tasks);
    recv(tasks, c, out);
    close(c);
    settle(tasks);
    return parse_response(out[..]);
}
