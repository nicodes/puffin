import src.types;
import src.http;
import src.state;
import src.respond;
import src.hooks;

// The built-in layers' overloads.

fn puffin_before(l: puffin::NoLayers&, r: puffin::Req&, w: puffin::Writer&) -> puffin::Flow { return puffin::Flow.Continue; }
fn puffin_after(l: puffin::NoLayers&, r: puffin::Req&, w: puffin::Writer&) {}

fn puffin_before(l: puffin::RequestId&, r: puffin::Req&, w: puffin::Writer&) -> puffin::Flow {
    r.id = puffin::detail_rand();
    return puffin::Flow.Continue;
}
fn puffin_after(l: puffin::RequestId&, r: puffin::Req&, w: puffin::Writer&) {
    let given = puffin::header(r, "x-request-id");
    var ok = given.len > 0 && given.len <= 64;
    for i in given.len { if given[i] <= 32 || given[i] >= 127 { ok = false; } }
    if ok { puffin::add_header(w, "x-request-id", given); } else { puffin::add_header(w, "x-request-id", puffin::detail_hex_into(w, r.id)[..]); }
}

fn puffin_before(l: puffin::AccessLog&, r: puffin::Req&, w: puffin::Writer&) -> puffin::Flow { return puffin::Flow.Continue; }
fn puffin_after(l: puffin::AccessLog&, r: puffin::Req&, w: puffin::Writer&) {
    if !l.enabled { return; }
    let us = (aukio::now() - r.start_ns) / 1000;
    print(puffin::detail_slot_name(puffin::detail_method_slot(r.method)), " ", puffin::path(r), " ", w.status, " ", us, "us");
}

fn puffin_before(l: puffin::Cors&, r: puffin::Req&, w: puffin::Writer&) -> puffin::Flow {
    let origin = puffin::header(r, "origin");
    if r.method != puffin::Method.Options || origin.len == 0 || !puffin::has_header(r, "access-control-request-method") { return puffin::Flow.Continue; }
    if !puffin::detail_origin_allowed(l.origins[..], origin) { return puffin::Flow.Continue; }
    puffin::set_status(w, 204);
    puffin::add_header(w, "access-control-allow-methods", l.methods[..]);
    puffin::add_header(w, "access-control-allow-headers", l.headers[..]);
    var age: u8[>..] = [];
    format(age, l.max_age);
    puffin::add_header(w, "access-control-max-age", age[..]);
    return puffin::Flow.Respond;
}
fn puffin_after(l: puffin::Cors&, r: puffin::Req&, w: puffin::Writer&) {
    let origin = puffin::header(r, "origin");
    if origin.len == 0 || !puffin::detail_origin_allowed(l.origins[..], origin) { return; }
    if l.origins[..] == "*" && !l.credentials {
        puffin::add_header(w, "access-control-allow-origin", "*");
    } else {
        puffin::add_header(w, "access-control-allow-origin", origin);
        puffin::add_header(w, "vary", "origin");
    }
    if l.credentials { puffin::add_header(w, "access-control-allow-credentials", "true"); }
}
