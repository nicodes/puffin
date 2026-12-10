// A router with hundreds of sibling routes: every literal is found through the node's hash table, parameters and a
// wildcard still resolve below it, and a miss is a miss.
import aukio from "github.com/nicodes/aukio@v0.4.1";
import puffin from "../..";
import platform.aukio;

fn check(path: const u8[:], want: i64, params: i64) {
    var r = puffin::Req {};
    r.method = puffin::Method.Get;
    r.buf = path;
    r.path = puffin::Span { 0, path.len as! u16 };
    let l = puffin::detail_lookup(r, path);
    if l.route != want || r.nparams != params {
        print("FAIL ", path, " -> ", l.route, " (", r.nparams, " params), wanted ", want, " (", params, ")");
        assert(false);
    }
}

fn main() {
    var routes: puffin::Route[>..] = [];
    for n in 400 {
        var p: u8[>..] = [];
        format(p, "/r", n, "/{id}");
        routes.push(puffin::get(p[..], "h"));
    }
    routes.push(puffin::get("/{any}/tail", "h"));
    routes.push(puffin::get("/files/{*rest}", "h"));
    assert(puffin::detail_build_routes(routes[..]) == 0);
    var all = 0;
    for n in 400 {
        var p: u8[>..] = [];
        format(p, "/r", n, "/42");
        check(p[..], n, 1);
        all += 1;
    }
    check("/zzz/tail", 400, 1);
    check("/r5/", -1, 0);
    check("/r400/1", -1, 0);
    check("/r5", -1, 0);
    check("/files/a/b", 401, 1);
    check("/nothing/here", -1, 0);
    print("ok ", all, " sibling routes");
}
