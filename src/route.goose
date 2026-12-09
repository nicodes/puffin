import src.types;
import src.http;
import src.state;
namespace puffin;

// Routes and the route table: a trie of path segments held in global arrays, built once at startup.
//
// A pattern is a path whose segments are literal text, `{name}` (one non-empty segment) or `{*name}` (the rest of the path,
// last). At each segment a literal beats a parameter and a parameter beats a wildcard, with backtracking, so `/users/me`
// and `/users/{id}` coexist. There is no implicit trailing-slash redirect: `/a` and `/a/` are different paths. A path that
// matches only for other methods is a 405 with an `Allow` header; a path that matches nothing runs the fallback route or is
// a 404. A `HEAD` request runs the `GET` route when there is no `HEAD` route of its own.

// A pattern segment that matches only its own text.
let SEG_LITERAL: u8 = 0;
// A `{name}` segment, which matches any one segment of the path.
let SEG_PARAM: u8 = 1;
// A `{*rest}` segment, which matches the rest of the path.
let SEG_WILDCARD: u8 = 2;

// One node of the trie: a segment, its children and siblings, and the route each method has there.
struct detail_Node {
    kind:     u8     = 0,
    text_off: u32    = 0,
    text_len: u16    = 0,
    first:    i32    = -1,
    next:     i32    = -1,
    routes:   i32[7] = [-1; 7],
    // The hash of a literal's text, the node's one `{name}` child and one `{*name}` child (-1 for none), and, for a node
    // with many literal children, the open-addressing table that finds one by the hash of the path segment: its offset
    // in `detail_table` and its size minus one (0 for no table, and the children are then scanned).
    hash:     u64    = 0,
    param:    i32    = -1,
    wild:     i32    = -1,
    table:    i32    = 0,
    mask:     i32    = 0,
}

// What a route remembers beyond the application's copy: where its parameter names are in the text arena, in order.
struct detail_RouteInfo { nparams: i64 = 0, name_off: u32[8] = [0; 8], name_len: u16[8] = [0; 8], node: i32 = -1, kind: i64 = -1 }

var detail_nodes:  detail_Node[>..]      = [];
var detail_text:   u8[>..]               = [];
// The tables of the nodes that have one: child node indices, -1 for an empty cell.
var detail_table:  i32[>..]              = [];
var detail_routes: Route[>..]            = [];
var detail_rinfo:  detail_RouteInfo[>..] = [];
// The route that runs when nothing matches (-1 for a plain 404).
var detail_fallback_route: i64 = -1;

// The captured parameter values of the match in progress, in path order: offsets into the request path.
struct detail_Capture { n: i64 = 0, off: u16[8] = [0; 8], len: u16[8] = [0; 8] }
var detail_cap: detail_Capture = detail_Capture {};
// The first path match that lacked the requested method, for the 405 answer.
var detail_any_node: i64 = -1;

fn detail_routes_reset() {
    detail_nodes.clear();
    detail_text.clear();
    detail_table.clear();
    detail_routes.clear();
    detail_rinfo.clear();
    detail_fallback_route = -1;
    detail_nodes.push(detail_Node {});
}

// The trie slot for a method: GET 0, HEAD 1, POST 2, PUT 3, DELETE 4, PATCH 5, OPTIONS 6; -1 for any other token.
fn detail_method_slot(m: Method) -> i64 {
    return match m { Get => 0, Head => 1, Post => 2, Put => 3, Delete => 4, Patch => 5, Options => 6, _ => -1 };
}

// The name of the method in slot `i`.
fn detail_slot_name(i: i64) -> const u8[:] {
    return match i { 0 => "GET", 1 => "HEAD", 2 => "POST", 3 => "PUT", 4 => "DELETE", 5 => "PATCH", _ => "OPTIONS" };
}

fn detail_text_of(off: u32, len: u16) -> const u8[:] {
    let a = off as i64;
    return detail_text[a..a + len];
}

// FNV-1a over the bytes of a path segment or a literal.
fn detail_hash(s: const u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    for c in s { h = (h ^ c) * 1099511628211; }
    return h;
}

fn detail_text_add(s: const u8[:]) -> u32 {
    let at = detail_text.len;
    detail_text.append(s);
    return at as! u32;
}

// A route for `handler`, the name of the field of the application's task table that holds the handler task.
fn route(method: Method, pattern: const u8[:], handler: const u8[:]) -> Route {
    if pattern.len > 128 { abort("puffin::route: a pattern is at most 128 bytes"); }
    if handler.len > 48 { abort("puffin::route: a handler name is at most 48 bytes"); }
    var r = Route { method, "", "", 0, false };
    r.pattern.append(pattern);
    r.handler.append(handler);
    return r;
}

// Shorthands for `route` with each method.
fn get(pattern: const u8[:], handler: const u8[:]) -> Route { return route(Method.Get, pattern, handler); }
// A route for `POST` requests.
fn post(pattern: const u8[:], handler: const u8[:]) -> Route { return route(Method.Post, pattern, handler); }
// A route for `PUT` requests.
fn put(pattern: const u8[:], handler: const u8[:]) -> Route { return route(Method.Put, pattern, handler); }
// A route for `DELETE` requests.
fn delete(pattern: const u8[:], handler: const u8[:]) -> Route { return route(Method.Delete, pattern, handler); }
// A route for `PATCH` requests.
fn patch(pattern: const u8[:], handler: const u8[:]) -> Route { return route(Method.Patch, pattern, handler); }

// The route that runs when no path matches. It sees the request as it came, with no path parameters.
fn fallback(handler: const u8[:]) -> Route {
    var r = route(Method.Get, "", handler);
    r.fallback = true;
    return r;
}

// `r` with its own request timeout in milliseconds, instead of the configured one.
fn with_timeout(r: Route, ms: i64) -> Route {
    var c = r;
    c.timeout_ms = ms;
    return c;
}

// Appends every route of `sub` to `out` with `prefix` in front of its pattern, so a group of routes can be mounted at a
// path. A fallback route in `sub` is not mounted.
fn nest(out: Route[>..]&, prefix: const u8[:], sub: const Route[:]) {
    for i in sub.len {
        if sub[i].fallback { continue; }
        var r = sub[i];
        var p: u8[..128] = "";
        if prefix.len + r.pattern.len > 128 { abort("puffin::nest: the nested pattern is longer than 128 bytes"); }
        p.append(prefix);
        p.append(r.pattern[..]);
        r.pattern = p;
        out.push(r);
    }
}

// The route texts a problem is reported with: `METHOD pattern`.
fn detail_describe(r: Route&) -> u8[>..] {
    var s: u8[>..] = [];
    format(s, detail_slot_name(detail_method_slot(r.method)), " ", r.pattern[..]);
    return s;
}

// Finds the segment `[from, to)` of `p` that starts at `from` (after a slash): `to` is the next slash or the end.
fn detail_seg_end(p: const u8[:], from: i64) -> i64 {
    var e = from;
    while e < p.len && p[e] != '/' { e += 1; }
    return e;
}

// Adds the route `ri` (already copied into `detail_routes`) to the trie. Returns an empty string when it fits, or what is
// wrong with it.
fn detail_insert(ri: i64) -> const u8[:] {
    let r .= detail_routes[ri];
    let p: const u8[:] = r.pattern[..];
    let slot = detail_method_slot(r.method);
    if p.len == 0 || p[0] != '/' { return "a pattern starts with a slash"; }
    var node = 0;
    var pos = 1;
    var np = 0;
    let info .= detail_rinfo[ri];
    info.nparams = 0;
    while pos <= p.len && p.len > 1 {
        let e = detail_seg_end(p, pos);
        let seg = p[pos..e];
        var kind = SEG_LITERAL;
        var text = seg;
        if seg.len > 0 && seg[0] == '{' {
            if seg[seg.len - 1] != '}' || seg.len < 3 { return "a parameter segment is {name} or {*name}"; }
            if seg[1] == '*' {
                kind = SEG_WILDCARD;
                text = seg[2..seg.len - 1];
                if e != p.len { return "a {*name} segment must be the last"; }
            } else {
                kind = SEG_PARAM;
                text = seg[1..seg.len - 1];
            }
            if text.len == 0 || text.len > 24 { return "a parameter name is 1 to 24 bytes"; }
            for k in text.len {
                let c = text[k];
                if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_') { return "a parameter name is letters, digits and underscores"; }
            }
            if np >= MAX_PARAMS { return "a route has at most 8 parameters"; }
            info.name_off[np] = detail_text_add(text);
            info.name_len[np] = text.len as! u16;
            np += 1;
            info.nparams = np;
        } else {
            if seg.len > 0 && (seg[0] == ':' || seg[0] == '*') { return "write a parameter as {name}, not :name or *"; }
            for k in seg.len { if seg[k] == '{' || seg[k] == '}' { return "braces are only for whole {name} segments"; } }
        }
        // find or add the child
        var child = -1;
        var c = detail_nodes[node].first;
        while c >= 0 {
            let n .= detail_nodes[c];
            if n.kind == kind && (kind != SEG_LITERAL || detail_text_of(n.text_off, n.text_len) == text) { child = c; break; }
            c = n.next;
        }
        if child < 0 {
            var fresh = detail_Node { kind, 0, 0, -1, detail_nodes[node].first, [-1; 7], 0, -1, -1, 0, 0 };
            if kind == SEG_LITERAL {
                fresh.text_off = detail_text_add(text);
                fresh.text_len = text.len as! u16;
                fresh.hash = detail_hash(text);
            }
            detail_nodes.push(fresh);
            child = detail_nodes.len - 1;
            detail_nodes[node].first = child as i32;
            if kind == SEG_PARAM { detail_nodes[node].param = child as i32; }
            if kind == SEG_WILDCARD { detail_nodes[node].wild = child as i32; }
        }
        node = child;
        pos = e + 1;
        if e == p.len { break; }
    }
    if detail_nodes[node].routes[slot] >= 0 { return "a route for this method and path shape already exists"; }
    detail_nodes[node].routes[slot] = ri as i32;
    info.node = node as i32;
    return "";
}

// Builds the route table from the application's routes. Prints each problem as `puffin: route N (METHOD pattern): ...` and
// returns how many there were.
fn detail_build_routes(routes: const Route[:]) -> i64 {
    detail_routes_reset();
    var problems = 0;
    for i in routes.len {
        detail_routes.push(routes[i]);
        detail_rinfo.push(detail_RouteInfo {});
        if routes[i].fallback {
            if detail_fallback_route >= 0 {
                print("puffin: route ", i, " (fallback ", routes[i].handler[..], "): there is already a fallback route");
                problems += 1;
            }
            detail_fallback_route = i;
            continue;
        }
        if routes[i].method == Method.Other {
            print("puffin: route ", i, " (", routes[i].pattern[..], "): a route needs a real method");
            problems += 1;
            continue;
        }
        let why = detail_insert(i);
        if why.len > 0 {
            print("puffin: route ", i, " (", detail_describe(routes[i])[..], "): ", why);
            problems += 1;
        }
    }
    detail_index_nodes();
    return problems;
}

// Gives every node with more than `TABLE_AT` literal children a hash table, so a lookup among hundreds of sibling routes
// costs one probe, not a scan.
let TABLE_AT: i64 = 6;

fn detail_index_nodes() {
    var ni = 0;
    while ni < detail_nodes.len {
        var count = 0;
        var c = detail_nodes[ni].first;
        while c >= 0 {
            if detail_nodes[c].kind == SEG_LITERAL { count += 1; }
            c = detail_nodes[c].next;
        }
        if count > TABLE_AT {
            var size = 16;
            while size < count * 2 { size = size * 2; }
            let at = detail_table.len;
            for i in size { detail_table.push(-1); }
            c = detail_nodes[ni].first;
            while c >= 0 {
                if detail_nodes[c].kind == SEG_LITERAL {
                    var k = (detail_nodes[c].hash & ((size - 1) as u64)) as i64;
                    while detail_table[at + k] >= 0 { k = (k + 1) & (size - 1); }
                    detail_table[at + k] = c;
                }
                c = detail_nodes[c].next;
            }
            detail_nodes[ni].table = at as i32;
            detail_nodes[ni].mask = (size - 1) as i32;
        }
        ni += 1;
    }
}

// ---- matching ----

fn detail_route_at(node: i64, m: Method) -> i64 {
    let slot = detail_method_slot(m);
    if slot < 0 { return -1; }
    let n .= detail_nodes[node];
    if n.routes[slot] >= 0 { return n.routes[slot]; }
    if m == Method.Head && n.routes[0] >= 0 { return n.routes[0]; }
    return -1;
}

fn detail_has_any(node: i64) -> bool {
    for k in 7 { if detail_nodes[node].routes[k] >= 0 { return true; } }
    return false;
}

// Tries to finish at `node`: success when it has a route for the method, and remembers it for the 405 otherwise.
fn detail_finish_at(node: i64, m: Method) -> i64 {
    let r = detail_route_at(node, m);
    if r >= 0 { return r; }
    if detail_any_node < 0 && detail_has_any(node) { detail_any_node = node; }
    return -1;
}

fn detail_cap_push(off: i64, len: i64) {
    if detail_cap.n < MAX_PARAMS {
        detail_cap.off[detail_cap.n] = off as! u16;
        detail_cap.len[detail_cap.n] = len as! u16;
    }
    detail_cap.n += 1;
}

// Matches `rest` (the path without its leading slash) from `pos` below `node`; returns the route index or -1.
recursive fn detail_walk(node: i64, rest: const u8[:], base: i64, pos: i64, m: Method) -> i64 {
    let e = detail_seg_end(rest, pos);
    let seg = rest[pos..e];
    let last = e >= rest.len;
    let nd .= detail_nodes[node];
    // literals first: at most one child has this text
    var lit = -1;
    if nd.mask > 0 {
        let mask = nd.mask as i64;
        let h = detail_hash(seg);
        var k = (h & (mask as u64)) as i64;
        while lit < 0 {
            let c = detail_table[nd.table + k];
            if c < 0 { break; }
            let n .= detail_nodes[c];
            if n.hash == h && n.text_len == seg.len && detail_text_of(n.text_off, n.text_len) == seg { lit = c; }
            k = (k + 1) & mask;
        }
    } else {
        var c = nd.first;
        while c >= 0 {
            let n .= detail_nodes[c];
            if n.kind == SEG_LITERAL && n.text_len == seg.len && detail_text_of(n.text_off, n.text_len) == seg { lit = c; break; }
            c = n.next;
        }
    }
    if lit >= 0 {
        let r = if last { detail_finish_at(lit, m) } else { detail_walk(lit, rest, base, e + 1, m) };
        if r >= 0 { return r; }
    }
    // then the parameter
    if nd.param >= 0 && seg.len > 0 {
        let before = detail_cap.n;
        detail_cap_push(base + pos, seg.len);
        let r = if last { detail_finish_at(nd.param, m) } else { detail_walk(nd.param, rest, base, e + 1, m) };
        if r >= 0 { return r; }
        detail_cap.n = before;
    }
    // then the wildcard, which takes the rest of the path
    if nd.wild >= 0 && pos < rest.len {
        let before = detail_cap.n;
        detail_cap_push(base + pos, rest.len - pos);
        let r = detail_finish_at(nd.wild, m);
        if r >= 0 { return r; }
        detail_cap.n = before;
    }
    return -1;
}

// What a lookup found: `route` is the route index, -1 for no route and -2 for a path that exists for other methods, in which
// case `allow` has a bit per method slot.
struct detail_Lookup { route: i64, allow: i64 }

// Looks a request up by its method and path (as sent, without the query), and fills the request's parameters.
fn detail_lookup(r: Req&, path: const u8[:]) -> detail_Lookup {
    detail_cap.n = 0;
    detail_any_node = -1;
    r.nparams = 0;
    var found = -1;
    if path.len <= 1 {
        found = detail_finish_at(0, r.method);
    } else {
        found = detail_walk(0, path[1..], r.path.off as i64 + 1, 0, r.method);
    }
    if found >= 0 {
        let info .= detail_rinfo[found];
        var k = 0;
        while k < info.nparams && k < detail_cap.n && k < MAX_PARAMS {
            r.params[k] = Param { info.name_off[k], info.name_len[k], detail_cap.off[k], detail_cap.len[k] };
            k += 1;
        }
        r.nparams = k;
        return detail_Lookup { found, 0 };
    }
    if detail_any_node >= 0 {
        var mask = 0;
        for k in 7 { if detail_nodes[detail_any_node].routes[k] >= 0 { mask = mask | (1 << k); } }
        if mask & 1 != 0 { mask = mask | 2; }
        return detail_Lookup { -2, mask };
    }
    return detail_Lookup { -1, 0 };
}

// The value of the path parameter called `name`, and whether the route has one.
fn param(r: Req&, name: const u8[:]) -> const u8[:], bool {
    if r.dry {
        detail_wants.append(name);
        detail_wants.push('\n');
        return r.buf[0..0], true;
    }
    for k in r.nparams {
        let p = r.params[k];
        let n = detail_text_of(p.name_off, p.name_len);
        if n == name {
            return detail_slice(r.buf, p.off, p.len), true;
        }
    }
    return r.buf[0..0], false;
}
