import aukio;
import src.types;
import src.http;
import src.route;
import src.state;
import src.extypes;
import src.respond;
import src.serve_fns;
import src.check;
namespace puffin;

// Serving: starting the accept loop, attaching connections, shutting down, and the configuration checks.

// Checks the configuration; stops with a message for a value the server cannot work with.
fn detail_check_config(c: Config&) {
    if c.read_buffer < 512 || c.read_buffer > 65535 { abort("puffin: read_buffer must be 512 to 65535 bytes"); }
    if c.write_buffer < HEAD_ROOM + 256 { abort("puffin: write_buffer must hold the response head (1280 bytes) and some body"); }
    if c.body_capacity < 1024 || c.max_bodies < 1 { abort("puffin: body_capacity must be at least 1024 bytes and max_bodies at least 1"); }
    if c.max_conns < 1 { abort("puffin: max_conns must be at least 1"); }
    if c.max_headers < 1 || c.max_headers > MAX_HEADERS { abort("puffin: max_headers must be 1 to 64"); }
    if c.header_timeout_ms < 1 || c.idle_timeout_ms < 1 || c.body_timeout_ms < 1 || c.request_timeout_ms < 1 || c.write_timeout_ms < 1 {
        abort("puffin: every timeout must be at least 1 millisecond");
    }
}

// Starts a connection task for `stream` and gives it a slot.
fn detail_attach<TT, LL>(tasks: TT&, layers: LL&, stream: aukio::TcpStream) {
    var st = stream;
    aukio::set_nodelay(st, true);
    let si = detail_slot_take(st);
    let h = aukio::spawn(tasks, puffin::conn<TT, LL> { tasks, layers, si });
    let s .= detail_slots[si];
    s.c_index = h.index;
    s.c_generation = h.generation;
    s.has_task = true;
    aukio::detach(tasks, h);
}

// Prepares the server's state and route table without listening: for tests that attach streams themselves and for `serve`.
// Returns the number of problems found with the routes (each printed).
fn setup<TT>(tasks: TT&, routes: const Route[:], cfg: Config) -> i64 {
    detail_check_config(cfg);
    detail_state_reset(cfg);
    detail_rng = 88172645463325252 ^ (aukio::now() as! u64) ^ 1442695040888963407;
    if detail_rng == 0 { detail_rng = 1; }
    return check(tasks, routes);
}

// Starts the server: checks the routes (a problem stops the program with the problems listed), listens on the configured
// port and starts the accept loop. Returns `Err.Ok`, or the error of the listen (for example `Err.AddrInUse`). Run the
// tasks afterwards with `aukio::run`.
fn serve<TT, LL>(tasks: TT&, layers: LL&, routes: const Route[:], cfg: Config) -> aukio::Err {
    let problems = setup(tasks, routes, cfg);
    if problems > 0 { abort("puffin: the routes have problems, listed above"); }
    let addr = if cfg.loopback { aukio::localhost_v4(cfg.port) } else { aukio::any_v4(cfg.port) };
    let l = aukio::tcp_listen(addr, cfg.backlog);
    if l.err != aukio::Err.Ok { return l.err; }
    detail_listener = l.listener;
    detail_has_listener = true;
    let h = aukio::spawn(tasks, puffin::accept<TT, LL> { tasks, layers });
    detail_acc_index = h.index;
    detail_acc_generation = h.generation;
    detail_acc_live = true;
    aukio::detach(tasks, h);
    return aukio::Err.Ok;
}

// The address the server listens on (useful after listening on port 0).
fn local_addr() -> aukio::AddrResult {
    if !detail_has_listener { return aukio::AddrResult { aukio::Err.Invalid, aukio::Addr {} }; }
    return aukio::local_addr(detail_listener);
}

// Starts a graceful shutdown: stops accepting, closes idle connections at once, lets each request in flight finish and then
// close, and after `drain_ms` milliseconds stops whatever is still open. It returns immediately; the tasks keep running
// until everything has drained, so call it from a task (after a signal, say) or between polls, and keep running them.
fn shutdown<TT, LL>(tasks: TT&, layers: LL&, drain_ms: i64) {
    if detail_draining { return; }
    detail_draining = true;
    detail_drain_deadline = aukio::now() + drain_ms * 1000000;
    if detail_acc_live {
        aukio::cancel(tasks, aukio::Handle<puffin::accept<TT, LL>> { detail_acc_index, detail_acc_generation }, 0);
    }
    var si = 0;
    while si < detail_slots.len {
        let s .= detail_slots[si];
        if s.used && s.has_task && s.idle {
            aukio::cancel(tasks, aukio::Handle<puffin::conn<TT, LL>> { s.c_index, s.c_generation }, 0);
        }
        si += 1;
    }
}

// At the drain deadline: stops every connection that is still open, and its handler.
fn detail_force_close<TT, LL>(tasks: TT&, layers: LL&) {
    var si = 0;
    while si < detail_slots.len {
        let s .= detail_slots[si];
        if s.used {
            if s.has_handler { detail_stop_route(tasks, si, detail_cfg.grace_ms); }
            if s.has_task {
                aukio::kill(tasks, aukio::Handle<puffin::conn<TT, LL>> { s.c_index, s.c_generation });
                s.has_task = false;
            }
            detail_slot_release(si);
        }
        si += 1;
    }
}

// True when the server has no open connection and is not accepting.
fn drained() -> bool { return detail_open == 0 && !detail_acc_live; }

// The number of connections open now.
fn open_connections() -> i64 { return detail_open; }

// The number of requests answered since the server started.
fn requests_served() -> i64 { return detail_served; }
