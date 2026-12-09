import aukio;
import src.types;
namespace puffin;

// The server's global state: the connection slots, the buffer arenas and the counters. Puffin keeps one server per
// thread, in globals, because Goose tasks cannot share references any other way; `serve` resets all of it.

var detail_cfg:        Config    = Config {};
var detail_slots:      Slot[>..] = [];
var detail_free_slots: i64[>..<] = [];
// Read blocks, handed out while a connection has bytes to read or a request to serve and taken back once it is idle again, so
// an idle keep-alive connection holds none. A growable array never moves, so slices of it stay valid however many open.
var detail_rarena: u8[>..]   = [];
var detail_rfree:  i64[>..<] = [];
var detail_rcount: i64       = 0;
var detail_rused:  i64       = 0;
// Write blocks and body blocks, handed out while a response is written or a request body is held.
var detail_warena: u8[>..]   = [];
var detail_barena: u8[>..]   = [];
var detail_wfree:  i64[>..<] = [];
var detail_bfree:  i64[>..<] = [];
// The arenas never shrink (Goose forbids clearing an array that storage may hold slices of), so a new server whose buffer
// sizes differ starts a new region at the end of each one; the region's start and block size are kept here.
var detail_rregion: i64 = 0;
var detail_rsize:   i64 = 0;
var detail_wregion: i64 = 0;
var detail_wsize:   i64 = 0;
var detail_bregion: i64 = 0;
var detail_bsize:   i64 = 0;
var detail_wcount:  i64 = 0;
var detail_bcount:  i64 = 0;
var detail_wused:   i64 = 0;
var detail_bused:   i64 = 0;
// Connections open now, and requests answered since `serve`.
var detail_open:         i64                = 0;
var detail_served:       i64                = 0;
var detail_listener:     aukio::TcpListener = aukio::TcpListener {};
var detail_has_listener: bool               = false;
var detail_draining:     bool               = false;
// The accept task, so shutdown can stop it, and whether it is still alive.
var detail_acc_index:      u32  = 0;
var detail_acc_generation: u32  = 0;
var detail_acc_live:       bool = false;
var detail_drain_deadline: i64  = 0;
// Woken when a slot frees, so a full pool resumes accepting.
var detail_freed: aukio::Notify = aukio::Notify {};
var detail_rng:   u64           = 88172645463325252;
// Scratch for percent-decoding and for encoding responses; used inside one synchronous step, never across a wait.
var detail_dec:     u8[>..] = [];
var detail_dec2:    u8[>..] = [];
var detail_scratch: u8[>..] = [];
// The parameter names the dry run found, one per line.
var detail_wants: u8[>..] = [];
// Why the extraction in progress failed, for the answer's body.
var detail_why: u8[..160] = "";

let HEAD_ROOM: i64 = 1280;
// A buffer for a writer that has none yet.
var detail_nobuf: u8[1] = [0];

fn detail_state_reset(cfg: Config) {
    detail_cfg = cfg;
    // Connection frames hold references to slots, so the slots are never removed: every one is made free instead.
    detail_free_slots.clear();
    var i = detail_slots.len;
    while i > 0 {
        i -= 1;
        detail_slots[i].used = false;
        detail_free_slots.push(i);
    }
    if detail_rsize != cfg.read_buffer { detail_rregion = detail_rarena.len; detail_rsize = cfg.read_buffer; }
    detail_rfree.clear();
    detail_rcount = 0;
    detail_rused = 0;
    if detail_wsize != cfg.write_buffer { detail_wregion = detail_warena.len; detail_wsize = cfg.write_buffer; }
    if detail_bsize != cfg.body_capacity { detail_bregion = detail_barena.len; detail_bsize = cfg.body_capacity; }
    detail_wfree.clear();
    detail_bfree.clear();
    detail_wcount = 0;
    detail_bcount = 0;
    detail_wused = 0;
    detail_bused = 0;
    detail_open = 0;
    detail_served = 0;
    detail_has_listener = false;
    detail_draining = false;
    detail_acc_live = false;
    detail_drain_deadline = 0;
    detail_freed = aukio::Notify {};
}

// A pseudo-random number (xorshift64*), for ids and the jitter of connection ages. Seeded from the clock at `serve`.
fn detail_rand() -> u64 {
    var x = detail_rng;
    x = x ^ (x >> 12);
    x = x ^ (x << 25);
    x = x ^ (x >> 27);
    detail_rng = x;
    return x * 2685821657736338717;
}

// ---- slots ----

// Takes a slot for a new connection. It holds no read block until bytes arrive.
fn detail_slot_take(stream: aukio::TcpStream) -> i64 {
    var si = -1;
    if detail_free_slots.len > 0 {
        si = detail_free_slots.pop();
    } else {
        si = detail_slots.len;
        detail_slots.push(Slot {});
    }
    detail_slots[si] = Slot {};
    let s .= detail_slots[si];
    s.stream = stream;
    s.used = true;
    s.opened_ns = aukio::now();
    s.age_deadline = 0;
    if detail_cfg.max_age_ms > 0 {
        let jitter = (detail_rand() % (detail_cfg.max_age_ms as u64 / 10 + 1)) as i64;
        s.age_deadline = s.opened_ns + (detail_cfg.max_age_ms + jitter) * 1000000;
    }
    detail_open += 1;
    return si;
}

// A read block, for a connection that is about to read.
fn detail_rblock_take() -> i64 {
    var b = -1;
    if detail_rfree.len > 0 {
        b = detail_rfree.pop();
    } else {
        b = detail_rcount;
        detail_rcount += 1;
        while detail_rarena.len < detail_rregion + detail_rcount * detail_rsize { detail_rarena.push(0); }
    }
    detail_rused += 1;
    return b;
}

fn detail_rblock_give(b: i64) {
    detail_rfree.push(b);
    detail_rused -= 1;
}

// The slot's read buffer; the slot must hold a block.
fn detail_rbuf(si: i64) -> u8[:] {
    let a = detail_rregion + detail_slots[si].rblock * detail_rsize;
    return detail_rarena[a..a + detail_cfg.read_buffer];
}

// Takes the read block of a slot that has none.
fn detail_rblock_ensure(si: i64) {
    if detail_slots[si].rblock < 0 { detail_slots[si].rblock = detail_rblock_take(); }
}

// Gives the slot's read block back when no bytes are waiting in it.
fn detail_rblock_trim(si: i64) {
    let s .= detail_slots[si];
    if s.rblock >= 0 && s.rlen == 0 {
        detail_rblock_give(s.rblock);
        s.rblock = -1;
    }
}

// ---- write and body blocks ----

fn detail_wblock_take() -> i64 {
    var b = -1;
    if detail_wfree.len > 0 {
        b = detail_wfree.pop();
    } else {
        b = detail_wcount;
        detail_wcount += 1;
        while detail_warena.len < detail_wregion + detail_wcount * detail_wsize { detail_warena.push(0); }
    }
    detail_wused += 1;
    return b;
}

fn detail_wblock_give(b: i64) {
    detail_wfree.push(b);
    detail_wused -= 1;
}

fn detail_wblock(b: i64) -> u8[:] {
    let a = detail_wregion + b * detail_wsize;
    return detail_warena[a..a + detail_wsize];
}

// A body block, or -1 when `max_bodies` are in use.
fn detail_bblock_take() -> i64 {
    var b = -1;
    if detail_bfree.len > 0 {
        b = detail_bfree.pop();
    } else if detail_bcount < detail_cfg.max_bodies {
        b = detail_bcount;
        detail_bcount += 1;
        while detail_barena.len < detail_bregion + detail_bcount * detail_bsize { detail_barena.push(0); }
    } else {
        return -1;
    }
    detail_bused += 1;
    return b;
}

fn detail_bblock_give(b: i64) {
    detail_bfree.push(b);
    detail_bused -= 1;
}

fn detail_bblock(b: i64) -> u8[:] {
    let a = detail_bregion + b * detail_bsize;
    return detail_barena[a..a + detail_bsize];
}

// Gives back what a slot holds for the request just served: its write block and body block.
fn detail_slot_clear_request(si: i64) {
    let s .= detail_slots[si];
    if s.wblock >= 0 { detail_wblock_give(s.wblock); s.wblock = -1; }
    if s.bblock >= 0 { detail_bblock_give(s.bblock); s.bblock = -1; }
    s.has_handler = false;
}

// Closes the connection if it is open and frees the slot.
fn detail_slot_release(si: i64) {
    detail_slot_clear_request(si);
    let s .= detail_slots[si];
    if !s.used { return; }
    if s.rblock >= 0 { detail_rblock_give(s.rblock); s.rblock = -1; }
    if s.stream.source != 0 { aukio::close(s.stream); }
    s.used = false;
    s.has_task = false;
    detail_free_slots.push(si);
    detail_open -= 1;
    aukio::notify_one(detail_freed);
}
