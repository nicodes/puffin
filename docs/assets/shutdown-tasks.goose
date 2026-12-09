// Graceful shutdown. `stopper` waits for SIGINT or SIGTERM and calls `puffin::shutdown`: the listener closes, idle
// connections close at once, each request in flight finishes (its response says `connection: close`), and after the drain
// time whatever is left is stopped. `aukio::run` returns when nothing is left to run.
var layers = puffin::NoLayers {};

coro fn slow(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    let e = aukio_sleep(3000);
    return puffin::text("finished");
}

coro fn stopper(drain_ms: i64) yield aukio::Waits resume aukio::Event {
    let s = aukio_select2(aukio_signal { 2 }, aukio_signal { 15 });
    print("signal received, draining for ", drain_ms, " ms");
    puffin::shutdown(tasks, layers, drain_ms);
}

root struct Tasks {
    conns:   aukio::Cell<puffin_conn<Tasks, puffin::NoLayers>>[>..]   = [],
    accept:  aukio::Cell<puffin_accept<Tasks, puffin::NoLayers>>[>..] = [],
    slow:    aukio::Cell<slow>[>..]                                   = [],
    stopper: aukio::Cell<stopper>[>..]                                = [],
}
var tasks: Tasks = Tasks { .. };
