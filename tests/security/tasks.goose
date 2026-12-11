// A minimal application for the hostile-input tests.
coro fn health(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return puffin::text("ok");
}
struct RawIn { body: puffin::Body }
coro fn raw(input: RawIn) -> puffin::Text yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return puffin::text("raw");
}
struct Layers { id: puffin::RequestId }
var layers = Layers { id: puffin::RequestId {} };

root struct Tasks {
    conns:  aukio::Cell<puffin::conn<Tasks, Layers>>[>..]   = [],
    accept: aukio::Cell<puffin::accept<Tasks, Layers>>[>..] = [],
    health: aukio::Cell<health>[>..]                        = [],
    raw:    aukio::Cell<raw>[>..]                           = [],
}
var tasks: Tasks = Tasks { .. };
