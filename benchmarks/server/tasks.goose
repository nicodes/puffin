// tasks.goose: the handlers of the comparison server.
struct Greeting { who: u8[..32] = "world" }
struct Greeted { greeting: u8[..64] }
struct HelloIn { query: puffin::Query<Greeting> }

struct Item { id: i64, name: u8[..32], ok: bool }
struct Page { items: Item[..16] = [] }
fn puffin_json_put(out: u8[>..]&, v: Item[..16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: Item[..16]&) { puffin_json_get_limited(r, v, default<Item>()); }

struct Ids { id: i64, post: i64 }
struct UserIn { path: puffin::Path<Ids> }
struct UserOut { id: i64, post: i64 }

struct Search { q: u8[..32] = "", page: i64 = 1, limit: i64 = 20 }
struct SearchIn { query: puffin::Query<Search> }
struct SearchOut { q: u8[..32], page: i64, limit: i64 }

struct UploadIn { body: puffin::Body }
struct Len { len: i64 }

struct OneId { id: i64 }
struct OneIn { path: puffin::Path<OneId> }
struct One { id: i64 }

coro fn health(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    return puffin::text("ok");
}

coro fn hello(input: HelloIn) -> puffin::Json<Greeted> yield aukio::Waits resume aukio::Event {
    var g = Greeted { greeting: "hello, " };
    g.greeting.append(input.query.value.who[..]);
    return puffin::Json<Greeted> { g };
}

coro fn page(input: puffin::None) -> puffin::Json<Page> yield aukio::Waits resume aukio::Event {
    var p = Page {};
    for i in 16 {
        var name:   u8[..32] = "item number ";
        var digits: u8[>..]  = [];
        format(digits, i);
        name.append(digits[..]);
        p.items.push(Item { i, name, i % 2 == 0 });
    }
    return puffin::Json<Page> { p };
}

coro fn user(input: UserIn) -> puffin::Json<UserOut> yield aukio::Waits resume aukio::Event {
    return puffin::Json<UserOut> { UserOut { input.path.value.id, input.path.value.post } };
}

coro fn search(input: SearchIn) -> puffin::Json<SearchOut> yield aukio::Waits resume aukio::Event {
    let q = input.query.value;
    return puffin::Json<SearchOut> { SearchOut { q.q, q.page, q.limit } };
}

coro fn upload(input: UploadIn) -> puffin::Json<Len> yield aukio::Waits resume aukio::Event {
    return puffin::Json<Len> { Len { puffin::bytes(input.body).len } };
}

coro fn item(input: OneIn) -> puffin::Json<One> yield aukio::Waits resume aukio::Event {
    return puffin::Json<One> { One { input.path.value.id } };
}

struct Kb { kb: i64 }
struct BlobIn { path: puffin::Path<Kb> }
var blob_bytes: u8[524288] = [120; 524288];

coro fn blob(input: BlobIn) -> puffin::Text yield aukio::Waits resume aukio::Event {
    var n = input.path.value.kb * 1024;
    if n > 524288 { n = 524288; }
    return puffin::text(blob_bytes[..n]);
}

var layers = puffin::NoLayers {};

root struct Tasks {
    conns:  aukio::Cell<puffin::conn<Tasks, puffin::NoLayers>>[>..]   = [],
    accept: aukio::Cell<puffin::accept<Tasks, puffin::NoLayers>>[>..] = [],
    health: aukio::Cell<health>[>..]                                  = [],
    hello:  aukio::Cell<hello>[>..]                                   = [],
    page:   aukio::Cell<page>[>..]                                    = [],
    user:   aukio::Cell<user>[>..]                                    = [],
    search: aukio::Cell<search>[>..]                                  = [],
    upload: aukio::Cell<upload>[>..]                                  = [],
    item:   aukio::Cell<item>[>..]                                    = [],
    blob:   aukio::Cell<blob>[>..]                                    = [],
}
var tasks: Tasks = Tasks { .. };
