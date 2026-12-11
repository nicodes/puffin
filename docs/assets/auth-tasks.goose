// Authentication as a layer. `ApiKey` is the application's own layer: its `before` hook runs for every request, before routing,
// and answers 401 itself when the key is wrong, so no handler runs. `/me` also reads the token with the `Bearer` extractor,
// to show that the two compose. The key comes from the environment in `main`.
struct ApiKey { key: u8[..64] = "" }

fn puffin_before(l: ApiKey&, r: puffin::Req&, w: puffin::Writer&) -> puffin::Flow {
    // the health check is open
    if puffin::path(r) == "/healthz" { return puffin::Flow.Continue; }
    let h = puffin::header(r, "authorization");
    if h.len > 7 && h[0..7] == "Bearer " && h[7..] == l.key[..] { return puffin::Flow.Continue; }
    puffin::set_status(w, 401);
    puffin::add_header(w, "www-authenticate", "Bearer realm=\"example\"");
    puffin::write(w, "401 Unauthorized\n");
    return puffin::Flow.Respond;
}
fn puffin_after(l: ApiKey&, r: puffin::Req&, w: puffin::Writer&) {}

struct Who { name: u8[..16] }
struct MeIn { token: puffin::Bearer }

coro fn me(input: MeIn) -> puffin::Json<Who> yield aukio::Waits resume aukio::Event {
    var w = Who { name: "key holder" };
    return puffin::Json<Who> { w };
}
coro fn health(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    return puffin::text("ok");
}

struct Layers { id: puffin::RequestId, auth: ApiKey }
root struct Tasks {
    conns:  aukio::Cell<puffin::conn<Tasks, Layers>>[>..]   = [],
    accept: aukio::Cell<puffin::accept<Tasks, Layers>>[>..] = [],
    me:     aukio::Cell<me>[>..]                            = [],
    health: aukio::Cell<health>[>..]                        = [],
}
var tasks: Tasks = Tasks { .. };
var layers = Layers { id: puffin::RequestId {}, auth: ApiKey {} };
