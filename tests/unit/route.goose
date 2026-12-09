import aukio from "github.com/nicodes/aukio@v0.4.0";
import puffin from "../..";
import platform.aukio;

fn probe(method: puffin::Method, path: const u8[:]) {
    var r = puffin::Req {};
    r.method = method;
    r.buf = path;
    r.path = puffin::Span { 0, path.len as! u16 };
    let l = puffin::detail_lookup(r, path);
    var s: u8[>..] = [];
    format(s, path, " -> ", l.route, " allow ", l.allow);
    for k in r.nparams { let v, ok = puffin::param(r, puffin::detail_text_of(r.params[k].name_off, r.params[k].name_len)); format(s, " ", v); }
    print(s[..]);
}
fn main() {
    let routes = [
        puffin::get("/", "root"),
        puffin::get("/users/me", "me"),
        puffin::get("/users/{id}", "user"),
        puffin::post("/users/{id}", "post_user"),
        puffin::get("/users/{id}/posts/{pid}", "post"),
        puffin::get("/files/{*rest}", "files"),
        puffin::get("/a/", "slash"),
    ];
    print(puffin::detail_build_routes(routes[..]));
    probe(puffin::Method.Get, "/");
    probe(puffin::Method.Get, "/users/me");
    probe(puffin::Method.Get, "/users/7");
    probe(puffin::Method.Post, "/users/7");
    probe(puffin::Method.Delete, "/users/7");
    probe(puffin::Method.Get, "/users/7/posts/9");
    probe(puffin::Method.Get, "/files/a/b/c");
    probe(puffin::Method.Get, "/files/");
    probe(puffin::Method.Head, "/users/7");
    probe(puffin::Method.Get, "/a/");
    probe(puffin::Method.Get, "/a");
    probe(puffin::Method.Get, "/nothing");
    let bad = [puffin::get("/x/{id}", "a"), puffin::get("/x/{name}", "b"), puffin::get("/y/:id", "c"), puffin::get("/z/{*r}/q", "d"), puffin::get("nope", "e")];
    print(puffin::detail_build_routes(bad[..]));
}
