import aukio;
import src.types;
import src.http;
import src.route;
import src.state;
import src.respond;
import src.serve_fns;
import src.chunked;

// The connection's coroutines that do not depend on the application: reading a head and a body, writing a response, and the
// lingering close. They are `puffin::detail_*` coroutines. Each one returns
// a small code the generic connection coroutine acts on.

// `puffin::detail_read_head` results.
let HEAD_OK:        i64 = 0;
let HEAD_CLOSED:    i64 = 1;
let HEAD_IDLE:      i64 = 2;
let HEAD_SLOW:      i64 = 3;
let HEAD_BAD:       i64 = 4;
let HEAD_CANCELLED: i64 = 5;

// The milliseconds from `now` until `deadline` (both runtime-clock nanoseconds), at least 1.
fn puffin_ms_until(deadline: i64, now: i64) -> i64 {
    let ns = deadline - now;
    if ns <= 0 { return 1; }
    return (ns + 999999) / 1000000;
}

// Reads until the head of the next request is complete and parses it into the slot's request. `HEAD_OK` when it is;
// `HEAD_BAD` for a malformed or oversize head (the status to answer is in the slot); `HEAD_IDLE` when the keep-alive
// connection was idle too long; `HEAD_SLOW` when the head did not arrive in time; `HEAD_CLOSED` when the peer went away;
// `HEAD_CANCELLED` when the task was asked to stop while idle.
coro fn puffin::detail_read_head(si: i64) -> i64 yield aukio::Waits resume aukio::Event {
    loop {
        let s .= puffin::detail_slots[si];
        if s.rlen > 0 {
            var err = puffin::ParseErr.None;
            let rb = puffin::detail_rbuf(si);
            let hl = puffin::detail_find_head_end(rb[..s.rlen], s.scan, puffin::detail_cfg.read_buffer, err);
            if err != puffin::ParseErr.None { s.status = puffin::detail_parse_status(err); return HEAD_BAD; }
            if hl > 0 {
                let e = puffin::detail_parse_head(rb[..hl], s.req, puffin::detail_cfg.max_headers, puffin::detail_cfg.max_uri);
                if e != puffin::ParseErr.None { s.status = puffin::detail_parse_status(e); return HEAD_BAD; }
                s.req.buf = rb;
                s.req.body = "";
                s.req.start_ns = aukio::now_coarse();
                s.consumed = hl;
                return HEAD_OK;
            }
        }
        if s.rlen >= puffin::detail_cfg.read_buffer { s.status = 431; return HEAD_BAD; }
        var ms = puffin::detail_cfg.header_timeout_ms;
        if s.rlen == 0 {
            if puffin::detail_draining { return HEAD_CANCELLED; }
            ms = puffin::detail_cfg.idle_timeout_ms;
            // Idle: wait for the first byte holding no buffer, and take one only when something can be read.
            s.idle = true;
            let w = aukio::wait_readable(s.stream, ms);
            s.idle = false;
            if w == aukio::Err.TimedOut { return HEAD_IDLE; }
            if w != aukio::Err.Ok { return HEAD_CANCELLED; }
            puffin::detail_rblock_ensure(si);
        } else {
            ms = puffin_ms_until(s.head_started_ns + puffin::detail_cfg.header_timeout_ms * 1000000, aukio::now_coarse());
            s.idle = false;
        }
        let t = aukio::timeout(ms, aukio::read { s.stream, puffin::detail_rbuf(si)[s.rlen..] });
        s.idle = false;
        if !t.finished { return if s.rlen == 0 { HEAD_IDLE } else { HEAD_SLOW }; }
        let io = result(t.child);
        if io.err == aukio::Err.Cancelled { return HEAD_CANCELLED; }
        if io.err != aukio::Err.Ok || io.n == 0 { return HEAD_CLOSED; }
        if s.rlen == 0 { s.head_started_ns = aukio::now_coarse(); }
        s.rlen += io.n;
    }
}

// `puffin::detail_read_body` results.
let BODY_OK:     i64 = 0;
let BODY_CLOSED: i64 = 1;
let BODY_SLOW:   i64 = 2;
let BODY_BAD:    i64 = 3;

// Reads the request body: in place when a `Content-Length` body fits behind the head in the read buffer, otherwise into a
// body block (chunked bodies are decoded there). `BODY_OK` leaves the body in the slot's request; `BODY_BAD` has the status
// in the slot (400, 413 or 503); `BODY_SLOW` and `BODY_CLOSED` end the connection.
coro fn puffin::detail_read_body(si: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let s .= puffin::detail_slots[si];
    let cl = s.req.content_length;
    let chunked = s.req.chunked;
    if !chunked && cl == 0 { return BODY_OK; }
    let cfg .= puffin::detail_cfg;
    let deadline = aukio::now() + cfg.body_timeout_ms * 1000000;
    let head = s.consumed;
    if !chunked && cl > cfg.body_capacity { s.status = 413; return BODY_BAD; }
    if !chunked && head + cl <= cfg.read_buffer {
        // in place
        while s.rlen < head + cl {
            let t = aukio::timeout(puffin_ms_until(deadline, aukio::now()), aukio::read { s.stream, puffin::detail_rbuf(si)[s.rlen..] });
            if !t.finished { return BODY_SLOW; }
            let io = result(t.child);
            if io.err != aukio::Err.Ok || io.n == 0 { return BODY_CLOSED; }
            s.rlen += io.n;
        }
        s.req.body = puffin::detail_rbuf(si)[head..head + cl];
        s.consumed = head + cl;
        return BODY_OK;
    }
    // a body block
    let b = puffin::detail_bblock_take();
    if b < 0 { s.status = 503; return BODY_BAD; }
    s.bblock = b;
    s.in_block = true;
    let blk = puffin::detail_bblock(b);
    let have = s.rlen - head;
    if chunked {
        // everything already read behind the head is raw chunk data
        // The read buffer is fetched once: looking it up inside the loop costs a slot lookup and a slice per byte.
        let rb = puffin::detail_rbuf(si);
        aukio::copy_bytes(blk[..have], rb[head..head + have]);
        s.body_raw = have;
        s.body_dpos = 0;
        s.body_len = 0;
        s.consumed = s.rlen;
        loop {
            let r = puffin::detail_dechunk(si, blk, s.body_raw);
            if r == puffin::CHUNK_BAD { s.status = 400; return BODY_BAD; }
            if r == puffin::CHUNK_TOO_LARGE { s.status = 413; return BODY_BAD; }
            if r == puffin::CHUNK_DONE { break; }
            // more raw bytes are needed: make room by moving the unread raw bytes to the decoded end
            if s.body_raw >= cfg.body_capacity {
                let unread = s.body_raw - s.body_dpos;
                aukio::copy_bytes(blk[s.body_len..s.body_len + unread], blk[s.body_dpos..s.body_dpos + unread]);
                s.body_raw = s.body_len + unread;
                s.body_dpos = s.body_len;
                if s.body_raw >= cfg.body_capacity { s.status = 413; return BODY_BAD; }
            }
            let t = aukio::timeout(puffin_ms_until(deadline, aukio::now()), aukio::read { s.stream, blk[s.body_raw..] });
            if !t.finished { return BODY_SLOW; }
            let io = result(t.child);
            if io.err != aukio::Err.Ok || io.n == 0 { return BODY_CLOSED; }
            s.body_raw += io.n;
        }
        s.left_off = s.body_dpos;
        s.left_len = s.body_raw - s.body_dpos;
        s.req.body = blk[..s.body_len];
        return BODY_OK;
    }
    // a Content-Length body that does not fit behind the head: copy what is buffered, read the rest straight into the block
    var got = have;
    if got > cl { got = cl; }
    let rb = puffin::detail_rbuf(si);
    aukio::copy_bytes(blk[..got], rb[head..head + got]);
    s.consumed = head + got;
    while got < cl {
        let t = aukio::timeout(puffin_ms_until(deadline, aukio::now()), aukio::read { s.stream, blk[got..cl] });
        if !t.finished { return BODY_SLOW; }
        let io = result(t.child);
        if io.err != aukio::Err.Ok || io.n == 0 { return BODY_CLOSED; }
        got += io.n;
    }
    s.req.body = blk[..cl];
    return BODY_OK;
}

// Sends `100 Continue` for an `Expect: 100-continue` request, under the write timeout.
coro fn puffin::detail_send_continue(si: i64) -> bool yield aukio::Waits resume aukio::Event {
    let s .= puffin::detail_slots[si];
    let t = aukio::timeout(puffin::detail_cfg.write_timeout_ms, aukio::write_all { s.stream, "HTTP/1.1 100 Continue\r\n\r\n" });
    if !t.finished { return false; }
    return result(t.child).err == aukio::Err.Ok;
}

// Writes the composed response (head, then the body when it is held by reference), under the write timeout. False when the
// connection failed or the write timed out.
coro fn puffin::detail_send(si: i64) -> bool yield aukio::Waits resume aukio::Event {
    let s .= puffin::detail_slots[si];
    let blk = puffin::detail_wblock(s.wblock);
    let t = aukio::timeout(puffin::detail_cfg.write_timeout_ms, aukio::write_all { s.stream, blk[s.wstart..s.wstart + s.wlen] });
    if !t.finished { return false; }
    if result(t.child).err != aukio::Err.Ok { return false; }
    return true;
}

// The lingering close after an answer that left part of the request unread: close the writing half, then read and discard
// for a short while, so the peer sees the response instead of a reset.
coro fn puffin::detail_linger(si: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let s .= puffin::detail_slots[si];
    puffin::detail_rblock_ensure(si);
    aukio::shutdown_write(s.stream);
    var total = 0;
    let deadline = aukio::now() + 1000000000;
    while total < 262144 {
        let t = aukio::timeout(puffin_ms_until(deadline, aukio::now()), aukio::read { s.stream, puffin::detail_rbuf(si)[..] });
        if !t.finished { return total; }
        let io = result(t.child);
        if io.err != aukio::Err.Ok || io.n == 0 { return total; }
        total += io.n;
    }
    return total;
}
