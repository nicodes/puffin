// The application the simulation tests serve: handlers of every extractor and response kind, layers, and a task table.
import std;

enum Sort { Asc, Desc }
fn puffin_json_put(out: u8[>..]&, v: Sort&) { puffin_json_enum_put(out, v); }
fn puffin_json_get(r: puffin::JsonReader&, v: Sort&) { puffin_json_enum_get(r, v); }
fn puffin_scalar(dst: Sort&, s: const u8[:]) -> bool { return puffin_scalar_enum(dst, s); }

struct UserId { id: i64 }
struct Page { n: i64 = 1, sort: Sort = Sort.Asc, q: u8[..32] = "" }
struct NewUser { name: u8[..32], age: i64 = 18 }
struct User { id: i64, name: u8[..32], age: i64 }
struct Trace { x_trace: u8[..32] = "" }

struct GetUser { path: puffin::Path<UserId>, page: puffin::Query<Page> }
struct PostUser { body: puffin::Json<NewUser> }
struct Hdr { h: puffin::Headers<Trace> }
struct Secret { who: puffin::Bearer }
struct RawIn { body: puffin::Body }
struct Both { a: puffin::Json<NewUser>, b: puffin::Body }
struct FormIn { f: puffin::Form<Page> }
struct PostPath { path: puffin::Path<UserId>, body: puffin::Json<NewUser> }

coro fn get_user(input: GetUser) -> puffin::Json<User> yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    var u = User { id: input.path.value.id, name: "", age: input.page.value.n };
    u.name.append(if input.page.value.sort == Sort.Desc { "desc" } else { "asc" });
    return puffin::Json<User> { u };
}
coro fn post_user(input: PostUser) -> puffin::WithStatus<puffin::Json<User>> yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    var u = User { id: 1, name: "", age: input.body.value.age };
    u.name.append(input.body.value.name[..]);
    return puffin::with_status(201, puffin::Json<User> { u });
}
coro fn echo_header(input: Hdr) -> puffin::Json<Trace> yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return puffin::Json<Trace> { input.h.value };
}
coro fn secret(input: Secret) -> puffin::Status yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return puffin::status(if input.who.token[..] == "letmein" { 204 } else { 403 });
}
var raw_seen: i64 = 0;
coro fn raw(input: RawIn) -> puffin::Json<User> yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    raw_seen += 1;
    return puffin::Json<User> { User { id: puffin::bytes(input.body).len, name: "raw", age: 0 } };
}
coro fn health(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return puffin::text("ok");
}
coro fn slow(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    let e = aukio::sleep(5000);
    if e != aukio::Err.Ok { cleaned += 1; return puffin::text("cancelled"); }
    return puffin::text("slow done");
}
var cleaned: i64 = 0;
coro fn redirect(input: puffin::None) -> puffin::Redirect yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return puffin::redirect("/healthz");
}
coro fn form(input: FormIn) -> puffin::Json<Page> yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return puffin::Json<Page> { input.f.value };
}
coro fn missing(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return puffin::text("fallback");
}
coro fn put_user(input: PostPath) -> puffin::Json<User> yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return puffin::Json<User> { User { id: input.path.value.id, name: "", age: input.body.value.age } };
}
// A test client that connects to the server's listener, so the accept loop runs too.
coro fn dial(period: i64) -> aukio::TcpStream yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    let a = puffin::local_addr();
    let e = aukio::connect(stream, a.addr);
    return stream;
}
// A task that is not a handler: its parameter is not called input, so routes cannot name it.
coro fn background(period: i64) yield aukio::Waits resume aukio::Event {
    let e = aukio::sleep(period);
}

struct Layers { id: puffin::RequestId, cors: puffin::Cors }
var layers = Layers { id: puffin::RequestId {}, cors: puffin::Cors { origins: "https://app.example", methods: "GET, POST", headers: "content-type", max_age: 60, credentials: false } };

root struct Tasks {
    conns:       aukio::Cell<puffin::conn<Tasks, Layers>>[>..]   = [],
    accept:      aukio::Cell<puffin::accept<Tasks, Layers>>[>..] = [],
    get_user:    aukio::Cell<get_user>[>..]                      = [],
    post_user:   aukio::Cell<post_user>[>..]                     = [],
    echo_header: aukio::Cell<echo_header>[>..]                   = [],
    secret:      aukio::Cell<secret>[>..]                        = [],
    raw:         aukio::Cell<raw>[>..]                           = [],
    health:      aukio::Cell<health>[>..]                        = [],
    slow:        aukio::Cell<slow>[>..]                          = [],
    redirect:    aukio::Cell<redirect>[>..]                      = [],
    form:        aukio::Cell<form>[>..]                          = [],
    missing:     aukio::Cell<missing>[>..]                       = [],
    put_user:    aukio::Cell<put_user>[>..]                      = [],
    background:  aukio::Cell<background>[>..]                    = [],
    dial:        aukio::Cell<dial>[>..]                          = [],
}
var tasks: Tasks = Tasks { .. };
