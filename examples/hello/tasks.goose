// The smallest server: two handlers. A handler is a coroutine whose single parameter is named `input`; its type says what
// the handler reads from the request, and its return type is the response.
struct Greeting { who: u8[..32] = "world" }
struct Greeted { greeting: u8[..64] }
struct HelloIn { query: puffin::Query<Greeting> }

coro fn hello(input: HelloIn) -> puffin::Json<Greeted> yield aukio::Waits resume aukio::Event {
    var g = Greeted { greeting: "hello, " };
    g.greeting.append(input.query.value.who[..]);
    return puffin::Json<Greeted> { g };
}

coro fn health(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    return puffin::text("ok");
}

// The task table: the connection and accept coroutines, then one field per handler.
root struct Tasks {
    conns:  aukio::Cell<puffin::conn<Tasks, puffin::NoLayers>>[>..]   = [],
    accept: aukio::Cell<puffin::accept<Tasks, puffin::NoLayers>>[>..] = [],
    hello:  aukio::Cell<hello>[>..]                                   = [],
    health: aukio::Cell<health>[>..]                                  = [],
}
var tasks: Tasks = Tasks { .. };
var layers = puffin::NoLayers {};
