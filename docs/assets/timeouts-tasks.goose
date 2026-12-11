// Timeouts. Every request has a deadline (`request_timeout_ms`, 30 s by default), and a route can set its own with
// `puffin::with_timeout`. When it passes, the client gets 503 at once and the handler is cancelled: its `aukio::sleep` returns
// `Err.Cancelled`, it may clean up for `grace_ms`, and then it is stopped. Slow clients are bounded too: the whole head
// must arrive within `header_timeout_ms`, the body within `body_timeout_ms`, and an idle keep-alive connection closes
// after `idle_timeout_ms`.
var cleanups: i64 = 0;

struct Wait { ms: i64 = 100 }
struct WaitIn { query: puffin::Query<Wait> }

coro fn wait(input: WaitIn) -> puffin::Text yield aukio::Waits resume aukio::Event {
    let e = aukio::sleep(input.query.value.ms);
    if e == aukio::Err.Cancelled {
        // cancelled by the deadline: release what the handler holds, quickly
        cleanups += 1;
        return puffin::text("cancelled");
    }
    return puffin::text("done");
}
coro fn count(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    return puffin::text(if cleanups == 0 { "0 cleanups" } else { "cleanups happened" });
}

root struct Tasks {
    conns:  aukio::Cell<puffin::conn<Tasks, puffin::NoLayers>>[>..]   = [],
    accept: aukio::Cell<puffin::accept<Tasks, puffin::NoLayers>>[>..] = [],
    wait:   aukio::Cell<wait>[>..]                                    = [],
    count:  aukio::Cell<count>[>..]                                   = [],
}
var tasks: Tasks = Tasks { .. };
var layers = puffin::NoLayers {};
