import aukio;
import src.types;
import src.http;
import src.route;
import src.state;
import src.extypes;
import src.respond;
import src.serve_fns;
namespace puffin;

// `puffin::check`: a dry run of the whole routing setup. It builds the route table, resolves every handler name against
// the task table (suggesting the near miss for a typo), and runs each handler's extractors on an empty request that only
// records what they ask for. From that it reports, naming the route and the handler's field:
//   - a handler name that is not a handler task of the task table;
//   - a `{param}` in a pattern that the handler's `Path` has no field for, and the reverse;
//   - more than one body extractor in one input.
// The same compile-time walk makes a missing extractor or response overload a compile error, which points at Puffin's loop;
// the check is what names the app's route and field for the mistakes that can only be seen at run time.

// The edit distance between two names, for suggestions.
fn detail_distance(a: const u8[:], b: const u8[:]) -> i64 {
    if a.len > 48 || b.len > 48 { return 99; }
    var prev: i64[49] = [0; 49];
    var cur:  i64[49] = [0; 49];
    for j in b.len + 1 { prev[j] = j; }
    for i in a.len {
        cur[0] = i + 1;
        for j in b.len {
            var cost = 1;
            if a[i] == b[j] { cost = 0; }
            var best = prev[j] + cost;
            if prev[j + 1] + 1 < best { best = prev[j + 1] + 1; }
            if cur[j] + 1 < best { best = cur[j] + 1; }
            cur[j + 1] = best;
        }
        for j in b.len + 1 { prev[j] = cur[j]; }
    }
    return prev[b.len];
}

// The handler name of `TT` closest to `name`, or an empty string when none is close.
fn detail_suggest<TT>(tasks: TT&, name: const u8[:]) -> u8[..48] {
    var best: u8[..48] = "";
    var best_d = 4;
    const for <N, A> in fields<TT> {
        if detail_is_handler(tasks.A) {
            let d = detail_distance(name, N);
            if d < best_d { best_d = d; best.clear(); best.append(N); }
        }
    }
    return best;
}

// Runs the extractors of the handler kind `H` on the empty request `r`.
fn detail_dry_kind<H>(cells: aukio::Cell<H>[>..]&, r: Req&) {
    const for <N, A> in fields<H> {
        const if N == "input" {
            let proto = default<H>();
            var rej = Rejection.None;
            let f = detail_input(proto.A, r, rej);
        }
    }
}

fn detail_dry_route<TT>(tasks: TT&, kind: i64, r: Req&) {
    var k = 0;
    const for <N, A> in fields<TT> {
        if k == kind { detail_dry_kind(tasks.A, r); }
        k += 1;
    }
}

// True when the lines of `wants` (names, one per line) contain `name`.
fn detail_wants_has(name: const u8[:]) -> bool {
    var i = 0;
    let t = detail_wants[..];
    while i < t.len {
        var e = i;
        while e < t.len && t[e] != '\n' { e += 1; }
        if t[i..e] == name { return true; }
        i = e + 1;
    }
    return false;
}

// Checks the routes against the task table `tasks`. Builds the route table as a side effect (`serve` and `setup` call
// this), prints every problem and returns how many there were. Call it at startup to see them without serving.
fn check<TT>(tasks: TT&, routes: const Route[:]) -> i64 {
    var problems = detail_build_routes(routes);
    for i in routes.len {
        let r = routes[i];
        var handler = false;
        let kind = detail_kind_of(tasks, r.handler[..], handler);
        if kind < 0 || !handler {
            problems += 1;
            var why: u8[>..] = [];
            if kind < 0 { format(why, "the task table has no field called ", r.handler[..]); }
            else { format(why, "the task table's field ", r.handler[..], " is not a handler (its parameter must be named input)"); }
            let hint = detail_suggest(tasks, r.handler[..]);
            if hint.len > 0 { format(why, "; did you mean ", hint[..], "?"); }
            print("puffin: route ", i, " (", detail_describe(r)[..], "): ", why[..]);
            continue;
        }
        detail_rinfo[i].kind = kind;
        // the dry run
        detail_wants.clear();
        var dry = Req {};
        dry.dry = true;
        detail_dry_route(tasks, kind, dry);
        if !r.fallback {
            let info .= detail_rinfo[i];
            for k in info.nparams {
                let pname = detail_text_of(info.name_off[k], info.name_len[k]);
                if !detail_wants_has(pname) {
                    problems += 1;
                    print("puffin: route ", i, " (", detail_describe(r)[..], "): the pattern has {", pname, "} but the input of ", r.handler[..], " has no Path field called ", pname);
                }
            }
        }
        var t = 0;
        let w = detail_wants[..];
        var a = 0;
        while a < w.len {
            var e = a;
            while e < w.len && w[e] != '\n' { e += 1; }
            let want = w[a..e];
            var in_pattern = false;
            if !r.fallback {
                let info .= detail_rinfo[i];
                for k in info.nparams {
                    if detail_text_of(info.name_off[k], info.name_len[k]) == want { in_pattern = true; }
                }
            }
            if !in_pattern {
                problems += 1;
                print("puffin: route ", i, " (", detail_describe(r)[..], "): the input of ", r.handler[..], " reads the path parameter ", want, ", which the pattern does not have");
            }
            a = e + 1;
        }
        if dry.bodies > 1 {
            problems += 1;
            print("puffin: route ", i, " (", detail_describe(r)[..], "): the input of ", r.handler[..], " has ", dry.bodies, " body extractors; at most one is allowed");
        }
    }
    return problems;
}
