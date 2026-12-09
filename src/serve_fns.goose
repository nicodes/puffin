import aukio;
import src.types;
import src.http;
import src.route;
import src.state;
import src.extypes;
import src.respond;
import src.hooks;
namespace puffin;

// The synchronous steps of serving a request: composing a response, the answers for failures, and the plain generic
// functions that run the hooks, extract, spawn the handler and take its result. They are not coroutines on purpose: a
// handler's frame and its input never live in the connection's frame, which therefore stays one small size however many
// handlers an application has.

// The text of the status line for `code`.
fn detail_reason(code: i64) -> const u8[:] {
    return match code {
        100 => "Continue",
        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        204 => "No Content",
        301 => "Moved Permanently",
        302 => "Found",
        303 => "See Other",
        304 => "Not Modified",
        307 => "Temporary Redirect",
        308 => "Permanent Redirect",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        409 => "Conflict",
        410 => "Gone",
        413 => "Content Too Large",
        414 => "URI Too Long",
        415 => "Unsupported Media Type",
        417 => "Expectation Failed",
        422 => "Unprocessable Content",
        429 => "Too Many Requests",
        431 => "Request Header Fields Too Large",
        500 => "Internal Server Error",
        501 => "Not Implemented",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        505 => "HTTP Version Not Supported",
        _ => "Status",
    };
}

fn detail_has_body(code: i64) -> bool { return !(code < 200 || code == 204 || code == 304); }

// A fresh writer over the slot's write block (taking one when it has none).
fn detail_writer_begin(si: i64, w: Writer&) {
    let s .= detail_slots[si];
    if s.wblock < 0 { s.wblock = detail_wblock_take(); }
    w.status = 200;
    w.ctype.clear();
    w.extra.clear();
    w.buf = detail_wblock(s.wblock);
    w.room = HEAD_ROOM;
    w.len = 0;
    w.failed = false;
    w.head_only = s.req.method == Method.Head;
    w.close = false;
}

// Puts the status line and headers in front of the body in the write buffer and records what is to be written. The
// connection closes after this response when `close` was asked for, the client wants it, the server is draining or the
// connection has reached its age or request limit.
fn detail_compose(si: i64, w: Writer&) {
    let s .= detail_slots[si];
    if w.failed {
        // The response could not be built: replace it with a plain 500.
        w.status = 500;
        w.extra.clear();
        w.ctype.clear();
        w.ctype.append("text/plain; charset=utf-8");
        w.len = 0;
        w.failed = false;
        write(w, "500 Internal Server Error\n");
    }
    var close = w.close || !s.req.keep_alive || detail_draining || detail_cfg.close_after_response || s.unread_body;
    if detail_cfg.max_requests > 0 && s.requests + 1 >= detail_cfg.max_requests { close = true; }
    if s.age_deadline > 0 && aukio::now_coarse() >= s.age_deadline { close = true; }
    s.close = close;
    s.status = w.status;
    // The head is built in a global array that keeps its capacity, so a response allocates nothing.
    let head .= detail_head;
    head.clear();
    format(head, "HTTP/1.1 ", w.status, " ", detail_reason(w.status), "\r\n");
    let bodyful = detail_has_body(w.status);
    let blen = w.len;
    if bodyful {
        if w.ctype.len > 0 && blen > 0 { format(head, "content-type: ", w.ctype[..], "\r\n"); }
        format(head, "content-length: ", blen, "\r\n");
    }
    head.append(w.extra[..]);
    if close { head.append("connection: close\r\n"); } else if s.req.minor == 0 { head.append("connection: keep-alive\r\n"); }
    head.append("\r\n");
    if head.len > w.room {
        // Cannot happen with the writer's own limits; a defensive answer all the same.
        head.clear();
        head.append("HTTP/1.1 500 Internal Server Error\r\ncontent-length: 0\r\nconnection: close\r\n\r\n");
        s.close = true;
        w.len = 0;
    }
    let start = w.room - head.len;
    aukio::copy_bytes(w.buf[start..start + head.len], head[..]);
    s.wstart = start;
    if bodyful && !w.head_only {
        s.wlen = head.len + w.len;
    } else {
        s.wlen = head.len;
    }
}

var detail_w:    Writer     = Writer { buf: detail_nobuf[..] };
var detail_head: u8[..1536] = "";

// Runs the layers' `after` hooks, bottom to top, then composes the response.
fn detail_after_all<LL>(layers: LL&, si: i64, r: Req&, w: Writer&) {
    var n = 0;
    const for <N, A> in fields<LL> { n += 1; }
    var k = 0;
    while k < n {
        var i = 0;
        const for <N, A> in fields<LL> {
            if i == n - 1 - k { puffin_after(layers.A, r, w); }
            i += 1;
        }
        k += 1;
    }
}

// Runs the layers' `before` hooks, top to bottom, until one answers.
fn detail_before_all<LL>(layers: LL&, r: Req&, w: Writer&) -> Flow {
    var flow = Flow.Continue;
    const for <N, A> in fields<LL> {
        if flow == Flow.Continue { flow = puffin_before(layers.A, r, w); }
    }
    return flow;
}

// Finishes a response that is ready in the writer: the layers' `after` hooks, then composing it.
fn detail_finish_response<LL>(layers: LL&, si: i64, w: Writer&) {
    let s .= detail_slots[si];
    detail_after_all(layers, si, s.req, w);
    detail_compose(si, w);
}

// A plain-text answer: `code`, then the reason, then why (when known), as the body.
fn detail_text_response<LL>(layers: LL&, si: i64, code: i64, why: const u8[:], close: bool) {
    let s .= detail_slots[si];
    detail_writer_begin(si, detail_w);
    detail_w.status = code;
    detail_w.close = close;
    var scratch: u8[>..] = [];
    format(scratch, code, " ", detail_reason(code));
    if why.len > 0 { format(scratch, ": ", why); }
    scratch.push('\n');
    set_content_type(detail_w, "text/plain; charset=utf-8");
    write(detail_w, scratch[..]);
    detail_finish_response(layers, si, detail_w);
}

// The status a rejection is answered with.
fn detail_rejection_status(r: Rejection) -> i64 {
    return match r {
        BadRequest => 400,
        Unauthorized => 401,
        Forbidden => 403,
        NotFound => 404,
        PayloadTooLarge => 413,
        Unsupported => 415,
        Unprocessable => 422,
        _ => 500,
    };
}

fn detail_reject<LL>(layers: LL&, si: i64, rej: Rejection) {
    detail_text_response(layers, si, detail_rejection_status(rej), detail_why[..], false);
    detail_why.clear();
}

// The `Allow` value for a bitmask of method slots.
fn detail_allow(mask: i64) -> u8[>..] {
    var s: u8[>..] = [];
    var first = true;
    for k in 7 {
        if mask & (1 << k) != 0 {
            if !first { s.append(", "); }
            first = false;
            s.append(detail_slot_name(k));
        }
    }
    return s;
}

// ---- handler kinds ----

// True when the task kind of `cells` is a handler: its one parameter is named `input`.
fn detail_is_handler<H>(cells: aukio::Cell<H>[>..]&) -> bool {
    var yes = false;
    const for <N, A> in fields<H> {
        const if N == "input" { yes = true; }
    }
    return yes;
}

// Builds the handler's input from the request: all fields extracted, or the rejection that stopped it.
fn detail_input<In>(proto: In&, r: Req&, rej: Rejection&) -> In {
    var input = default<In>();
    rej = puffin_extract_all(input, r);
    return input;
}

// Extracts, builds the frame and spawns the handler of kind `H`.
fn detail_spawn_kind<TT, H>(tasks: TT&, cells: aukio::Cell<H>[>..]&, si: i64, rej: Rejection&) {
    let s .= detail_slots[si];
    const for <N, A> in fields<H> {
        const if N == "input" {
            let proto = default<H>();
            let f = H { A: detail_input(proto.A, s.req, rej) };
            if rej == Rejection.None {
                let h = aukio::spawn(tasks, f);
                s.h_index = h.index;
                s.h_generation = h.generation;
                s.h_token = aukio::token_of(h);
                s.has_handler = true;
            }
        }
    }
}

// Takes the finished handler's result and writes it.
fn detail_finish_kind<TT, H>(tasks: TT&, cells: aukio::Cell<H>[>..]&, si: i64, w: Writer&) {
    let s .= detail_slots[si];
    const for <N, A> in fields<H> {
        const if N == "input" {
            let h = aukio::Handle<H> { s.h_index, s.h_generation };
            var res = aukio::take_result(cells, h);
            s.has_handler = false;
            puffin_respond(res, w);
        }
    }
}

// Asks the handler of kind `H` to stop (with `grace_ms` to clean up) and releases its slot when it ends.
fn detail_stop_kind<TT, H>(tasks: TT&, cells: aukio::Cell<H>[>..]&, si: i64, grace_ms: i64) {
    let s .= detail_slots[si];
    const for <N, A> in fields<H> {
        const if N == "input" {
            let h = aukio::Handle<H> { s.h_index, s.h_generation };
            aukio::cancel(tasks, h, grace_ms);
            aukio::detach(tasks, h);
            s.has_handler = false;
        }
    }
}

fn detail_spawn_route<TT>(tasks: TT&, si: i64, rej: Rejection&) {
    let kind = detail_slots[si].h_kind;
    var k = 0;
    const for <N, A> in fields<TT> {
        if k == kind { detail_spawn_kind(tasks, tasks.A, si, rej); }
        k += 1;
    }
}

fn detail_finish_route<TT>(tasks: TT&, si: i64, w: Writer&) {
    let kind = detail_slots[si].h_kind;
    var k = 0;
    const for <N, A> in fields<TT> {
        if k == kind { detail_finish_kind(tasks, tasks.A, si, w); }
        k += 1;
    }
}

fn detail_stop_route<TT>(tasks: TT&, si: i64, grace_ms: i64) {
    let kind = detail_slots[si].h_kind;
    var k = 0;
    const for <N, A> in fields<TT> {
        if k == kind { detail_stop_kind(tasks, tasks.A, si, grace_ms); }
        k += 1;
    }
}

// The index of the field of `TT` called `name`, and whether it is a handler; -1 when there is no such field.
fn detail_kind_of<TT>(tasks: TT&, name: const u8[:], handler: bool&) -> i64 {
    var idx = 0;
    var found = -1;
    const for <N, A> in fields<TT> {
        if found < 0 && name == N { found = idx; handler = detail_is_handler(tasks.A); }
        idx += 1;
    }
    return found;
}

// ---- one request, synchronously ----

// What the routing step decided.
let STEP_SEND: i64 = 0;
let STEP_BODY: i64 = 1;

// Runs the `before` hooks and routes the request. Returns `STEP_SEND` when the response is already composed (a hook
// answered, or there is no route) and `STEP_BODY` when the request goes on to its body and its handler.
fn detail_route_step<LL>(layers: LL&, si: i64) -> i64 {
    let s .= detail_slots[si];
    s.req.dry = false;
    s.req.slot = si;
    detail_writer_begin(si, detail_w);
    let early = detail_before_all(layers, s.req, detail_w);
    let has_body = s.req.chunked || s.req.content_length > 0;
    if early == Flow.Respond {
        if has_body { s.unread_body = true; }
        detail_finish_response(layers, si, detail_w);
        return STEP_SEND;
    }
    let l = detail_lookup(s.req, path(s.req));
    var route = l.route;
    if route == -2 {
        if has_body { s.unread_body = true; }
        detail_writer_begin(si, detail_w);
        set_status(detail_w, 405);
        add_header(detail_w, "allow", detail_allow(l.allow)[..]);
        set_content_type(detail_w, "text/plain; charset=utf-8");
        write(detail_w, "405 Method Not Allowed\n");
        detail_finish_response(layers, si, detail_w);
        return STEP_SEND;
    }
    if route < 0 && detail_fallback_route >= 0 { route = detail_fallback_route; s.req.nparams = 0; }
    if route < 0 {
        if has_body { s.unread_body = true; }
        detail_text_response(layers, si, 404, "", false);
        return STEP_SEND;
    }
    s.req.route = route;
    s.h_kind = detail_rinfo[route].kind;
    if s.h_kind < 0 {
        detail_text_response(layers, si, 500, "the route's handler is not a task of the task table", false);
        return STEP_SEND;
    }
    return STEP_BODY;
}

// Extracts the input and spawns the handler. Returns `STEP_SEND` when a rejection was answered, `STEP_BODY` when the
// handler is running.
fn detail_spawn_step<TT, LL>(tasks: TT&, layers: LL&, si: i64) -> i64 {
    let s .= detail_slots[si];
    var rej = Rejection.None;
    detail_why.clear();
    detail_spawn_route(tasks, si, rej);
    if rej != Rejection.None {
        detail_reject(layers, si, rej);
        return STEP_SEND;
    }
    if !s.has_handler {
        detail_text_response(layers, si, 500, "the route's handler could not be started", false);
        return STEP_SEND;
    }
    return STEP_BODY;
}

// The timeout in milliseconds that applies to the request's route.
fn detail_request_timeout(si: i64) -> i64 {
    let route = detail_slots[si].req.route;
    if route >= 0 && detail_routes[route].timeout_ms > 0 { return detail_routes[route].timeout_ms; }
    return detail_cfg.request_timeout_ms;
}

// Takes the handler's result and composes the response.
fn detail_finish_step<TT, LL>(tasks: TT&, layers: LL&, si: i64) {
    detail_writer_begin(si, detail_w);
    detail_finish_route(tasks, si, detail_w);
    detail_finish_response(layers, si, detail_w);
}

// The handler overran its timeout: stop it (with the grace period) and answer 503.
fn detail_timeout_step<TT, LL>(tasks: TT&, layers: LL&, si: i64) {
    detail_stop_route(tasks, si, detail_cfg.grace_ms);
    detail_text_response(layers, si, 503, "the request timed out", false);
}

// Releases what the request held and moves a pipelined request's bytes to the front of the read buffer.
fn detail_request_done(si: i64) {
    let s .= detail_slots[si];
    let rb = detail_rbuf(si);
    // bytes of the next request that were read behind this one
    var keep = 0;
    if s.in_block {
        // a chunked body: the next request's bytes (if any) sit in the body block
        keep = s.left_len;
        let blk = detail_bblock(s.bblock);
        aukio::copy_bytes(rb[..keep], blk[s.left_off..s.left_off + keep]);
    } else {
        keep = s.rlen - s.consumed;
        if keep < 0 { keep = 0; }
        aukio::copy_bytes(rb[..keep], rb[s.consumed..s.consumed + keep]);
    }
    detail_slot_clear_request(si);
    s.rlen = keep;
    s.scan = 0;
    s.consumed = 0;
    s.in_block = false;
    s.left_len = 0;
    s.left_off = 0;
    s.body_raw = 0;
    s.body_dpos = 0;
    s.body_len = 0;
    s.chunk_state = 0;
    s.chunk_left = 0;
    s.chunk_size_digits = 0;
    s.chunk_line = 0;
    s.chunk_trailer = 0;
    s.requests += 1;
    s.served = true;
    s.unread_body = false;
    s.req.body = "";
    detail_served += 1;
    if keep > 0 { s.head_started_ns = aukio::now_coarse(); }
    detail_rblock_trim(si);
}
