import src.types;
import src.http;
import src.route;
import src.state;
import src.jsonapi;
import src.json;
import std;

// Extraction. A handler takes one input struct, and every field of it is filled by the overload of `puffin_extract` for
// that field's type. Puffin supplies overloads for `Path<T>`, `Query<T>`, `Headers<T>`, `Form<T>`, `Json<T>`, `Body`,
// `Bearer` and `None`; an application adds its own for any type of its own:
//
//     fn puffin_extract(f: Session&, r: puffin::Req&) -> puffin::Rejection { ... }
//
// The overloads are top-level functions, because Goose finds an overload by name and an application's cannot live in
// Puffin's namespace. The first failure stops extraction, and its rejection becomes the response.
//
// Extraction runs in two phases. In phase 0 every field that reads the head runs, and a body extractor answers
// `Rejection.Deferred`; in phase 1 the body extractors run, after the head has been checked. The whole struct is filled
// before the handler starts, so a rejected request never runs a handler.

// ---- decoding values ----

// Replaces `%XX` escapes (and, when `plus`, `+` as a space) in `s`, appending to the scratch buffer `out`. False for an
// escape that is not two hex digits.
fn puffin_decode(s: const u8[:], plus: bool, out: u8[>..]&) -> bool {
    out.clear();
    var i = 0;
    while i < s.len {
        let c = s[i];
        if c == '%' {
            if i + 2 >= s.len { return false; }
            let a = puffin::detail_hex(s[i + 1]);
            let b = puffin::detail_hex(s[i + 2]);
            if a < 0 || b < 0 { return false; }
            out.push((a * 16 + b) as! u8);
            i += 3;
        } else if c == '+' && plus {
            out.push(' ');
            i += 1;
        } else {
            out.push(c);
            i += 1;
        }
    }
    return true;
}

// Reads `s` as an integer in `lo..=hi`.
fn puffin_int(s: const u8[:], lo: i64, hi: i64, dst: i64&) -> bool {
    if s.len == 0 || s.len > 19 { return false; }
    var i = 0;
    var neg = false;
    if s[0] == '-' { neg = true; i = 1; } else if s[0] == '+' { i = 1; }
    if i >= s.len || s.len - i > 18 { return false; }
    var n = 0;
    while i < s.len {
        if s[i] < '0' || s[i] > '9' { return false; }
        n = n * 10 + (s[i] - '0');
        i += 1;
    }
    if neg { n = -n; }
    if n < lo || n > hi { return false; }
    dst = n;
    return true;
}

// One value of a path parameter, query pair, form field or header, already percent-decoded, into the field's type.
fn puffin_scalar(dst: i64&, s: const u8[:]) -> bool { return puffin_int(s, -9223372036854775807, 9223372036854775807, dst); }
fn puffin_scalar(dst: i32&, s: const u8[:]) -> bool { var v = 0; if !puffin_int(s, -2147483648, 2147483647, v) { return false; } dst = v as! i32; return true; }
fn puffin_scalar(dst: i16&, s: const u8[:]) -> bool { var v = 0; if !puffin_int(s, -32768, 32767, v) { return false; } dst = v as! i16; return true; }
fn puffin_scalar(dst: i8&, s: const u8[:]) -> bool { var v = 0; if !puffin_int(s, -128, 127, v) { return false; } dst = v as! i8; return true; }
fn puffin_scalar(dst: u64&, s: const u8[:]) -> bool { var v = 0; if !puffin_int(s, 0, 9223372036854775807, v) { return false; } dst = v as! u64; return true; }
fn puffin_scalar(dst: u32&, s: const u8[:]) -> bool { var v = 0; if !puffin_int(s, 0, 4294967295, v) { return false; } dst = v as! u32; return true; }
fn puffin_scalar(dst: u16&, s: const u8[:]) -> bool { var v = 0; if !puffin_int(s, 0, 65535, v) { return false; } dst = v as! u16; return true; }
fn puffin_scalar(dst: u8&, s: const u8[:]) -> bool { var v = 0; if !puffin_int(s, 0, 255, v) { return false; } dst = v as! u8; return true; }
fn puffin_scalar(dst: f64&, s: const u8[:]) -> bool { let v, ok = parse_flt(s); if ok { dst = v; } return ok; }
fn puffin_scalar(dst: bool&, s: const u8[:]) -> bool {
    if s == "true" || s == "1" { dst = true; return true; }
    if s == "false" || s == "0" { dst = false; return true; }
    return false;
}
// The scalar for an enum without payloads: the variant's name. One line per enum in the application.
fn puffin_scalar_enum<E>(dst: E&, s: const u8[:]) -> bool {
    var hit = false;
    const for <N, V> in variants<E> { if s == N { dst = V; hit = true; } }
    return hit;
}
fn puffin_scalar(dst: u8[..16]&, s: const u8[:]) -> bool { dst.clear(); if s.len > 16 { return false; } dst.append(s); return true; }
fn puffin_scalar(dst: u8[..32]&, s: const u8[:]) -> bool { dst.clear(); if s.len > 32 { return false; } dst.append(s); return true; }
fn puffin_scalar(dst: u8[..64]&, s: const u8[:]) -> bool { dst.clear(); if s.len > 64 { return false; } dst.append(s); return true; }
fn puffin_scalar(dst: u8[..128]&, s: const u8[:]) -> bool { dst.clear(); if s.len > 128 { return false; } dst.append(s); return true; }
fn puffin_scalar(dst: u8[..256]&, s: const u8[:]) -> bool { dst.clear(); if s.len > 256 { return false; } dst.append(s); return true; }
fn puffin_scalar(dst: u8[..512]&, s: const u8[:]) -> bool { dst.clear(); if s.len > 512 { return false; } dst.append(s); return true; }
fn puffin_scalar(dst: u8[..1024]&, s: const u8[:]) -> bool { dst.clear(); if s.len > 1024 { return false; } dst.append(s); return true; }
fn puffin_scalar(dst: u8[..4096]&, s: const u8[:]) -> bool { dst.clear(); if s.len > 4096 { return false; } dst.append(s); return true; }

// Decodes the raw value `raw` into `dst`, percent-decoding it first when it contains an escape or, for forms, a plus.
fn puffin_decode_into<A>(dst: A&, raw: const u8[:], plus: bool) -> bool {
    var needs = false;
    for i in raw.len { if raw[i] == '%' || (plus && raw[i] == '+') { needs = true; } }
    if !needs { return puffin_scalar(dst, raw); }
    var dec: u8[>..] = [];
    if !puffin_decode(raw, plus, dec) { return false; }
    return puffin_scalar(dst, dec[..]);
}

// ---- Path<T> ----

// Every field of `T` is filled from the `{name}` of the same name; a route without it is a bug the check reports, and a
// request that reaches such a handler gets a 404.
fn puffin_extract<T>(f: puffin::Path<T>&, r: puffin::Req&) -> puffin::Rejection {
    const for <N, A> in fields<T> {
        let v, found = puffin::param(r, N);
        if !r.dry {
            if !found { puffin::detail_fail("path parameter ", N, " is not in the route"); return puffin::Rejection.NotFound; }
            if !puffin_decode_into(f.value.A, v, false) { puffin::detail_fail("path parameter ", N, " is not valid"); return puffin::Rejection.BadRequest; }
        }
    }
    return puffin::Rejection.None;
}

// ---- Query<T> and Form<T> ----

// The raw value of `key` in a query string or form body, and whether it is there. Keys are compared after decoding.
fn puffin_pair_get(q: const u8[:], key: const u8[:], plus: bool) -> const u8[:], bool {
    var i = 0;
    while i <= q.len {
        var e = i;
        while e < q.len && q[e] != '&' { e += 1; }
        if e > i {
            var eq = i;
            while eq < e && q[eq] != '=' { eq += 1; }
            let k = q[i..eq];
            var same = false;
            var plain = true;
            for n in k.len { if k[n] == '%' || k[n] == '+' { plain = false; } }
            if plain { same = k == key; }
            else { var d2: u8[>..] = []; if puffin_decode(k, plus, d2) { same = d2[..] == key; } }
            if same { return q[(if eq < e { eq + 1 } else { e })..e], true; }
        }
        i = e + 1;
    }
    return q[0..0], false;
}

// Fills every field of `T` from the pairs of `q`. A field with a default is optional; any other is required.
fn puffin_pairs_into<T>(f: T&, q: const u8[:], plus: bool, r: puffin::Req&) -> puffin::Rejection {
    const for <N, A> in fields<T> {
        if !r.dry {
            let v, found = puffin_pair_get(q, N, plus);
            if found {
                if !puffin_decode_into(f.A, v, plus) { puffin::detail_fail("parameter ", N, " is not valid"); return puffin::Rejection.BadRequest; }
            } else {
                const if !has_default<A> { puffin::detail_fail("parameter ", N, " is missing"); return puffin::Rejection.BadRequest; }
            }
        }
    }
    return puffin::Rejection.None;
}

fn puffin_extract<T>(f: puffin::Query<T>&, r: puffin::Req&) -> puffin::Rejection {
    return puffin_pairs_into(f.value, puffin::query(r), true, r);
}

fn puffin_extract<T>(f: puffin::Form<T>&, r: puffin::Req&) -> puffin::Rejection {
    if r.phase == 0 || r.dry { if r.phase == 0 { r.bodies += 1; } return puffin::Rejection.Deferred; }
    let ct = puffin::header(r, "content-type");
    if !puffin::detail_media(ct, "application/x-www-form-urlencoded") { puffin::detail_fail("expected Content-Type: application/x-www-form-urlencoded"); return puffin::Rejection.Unsupported; }
    return puffin_pairs_into(f.value, puffin::body(r), true, r);
}

// ---- Headers<T> ----

// Fills every field of `T` from the header named like it, with underscores written as hyphens: `x_request_id` reads
// `X-Request-Id`. A field with a default is optional.
fn puffin_extract<T>(f: puffin::Headers<T>&, r: puffin::Req&) -> puffin::Rejection {
    const for <N, A> in fields<T> {
        if !r.dry {
            var name: u8[..48] = "";
            name.append(N);
            for i in name.len { if name[i] == '_' { name[i] = '-'; } }
            if puffin::has_header(r, name[..]) {
                if !puffin_decode_into(f.value.A, puffin::header(r, name[..]), false) { puffin::detail_fail("header ", name[..], " is not valid"); return puffin::Rejection.BadRequest; }
            } else {
                const if !has_default<A> { puffin::detail_fail("header ", name[..], " is missing"); return puffin::Rejection.BadRequest; }
            }
        }
    }
    return puffin::Rejection.None;
}

// ---- Bearer, None, Body ----

// The token of an `Authorization: Bearer <token>` header; a request without one is a 401.
fn puffin_extract(f: puffin::Bearer&, r: puffin::Req&) -> puffin::Rejection {
    if r.dry { return puffin::Rejection.None; }
    let h = puffin::header(r, "authorization");
    if h.len < 8 || !puffin::detail_ieq(h[0..7], "bearer ") { puffin::detail_fail("expected Authorization: Bearer <token>"); return puffin::Rejection.Unauthorized; }
    var a = 7;
    while a < h.len && h[a] == ' ' { a += 1; }
    if a >= h.len || h.len - a > 256 { puffin::detail_fail("the bearer token is missing or too long"); return puffin::Rejection.Unauthorized; }
    f.token.clear();
    f.token.append(h[a..]);
    return puffin::Rejection.None;
}

fn puffin_extract(f: puffin::None&, r: puffin::Req&) -> puffin::Rejection { return puffin::Rejection.None; }

// The raw request body, as a slice of the connection's buffer that stays valid while the handler runs.
fn puffin_extract(f: puffin::Body&, r: puffin::Req&) -> puffin::Rejection {
    if r.phase == 0 || r.dry { if r.phase == 0 { r.bodies += 1; } return puffin::Rejection.Deferred; }
    f.slot = r.slot;
    return puffin::Rejection.None;
}

// ---- Json<T> ----

fn puffin_extract<T>(f: puffin::Json<T>&, r: puffin::Req&) -> puffin::Rejection {
    if r.phase == 0 || r.dry { if r.phase == 0 { r.bodies += 1; } return puffin::Rejection.Deferred; }
    if !puffin::detail_media(puffin::header(r, "content-type"), "application/json") {
        puffin::detail_fail("expected Content-Type: application/json");
        return puffin::Rejection.Unsupported;
    }
    var rd = puffin::JsonReader { puffin::body(r) };
    puffin_json_get(rd, f.value);
    puffin_json_ws(rd);
    if rd.err || rd.pos != rd.text.len {
        puffin::detail_fail("the body is not valid JSON of the expected shape");
        return puffin::Rejection.Unprocessable;
    }
    return puffin::Rejection.None;
}

// ---- walking an input struct ----

// Fills the fields of the handler's input in two phases (see the top of this file). The first failure is returned.
fn puffin_extract_all<In>(input: In&, r: puffin::Req&) -> puffin::Rejection {
    var rej = puffin::Rejection.None;
    var mask: u64 = 0;
    var i:    u64 = 0;
    r.phase = 0;
    const for <N, A> in fields<In> {
        if rej == puffin::Rejection.None || r.dry {
            let x = puffin_extract(input.A, r);
            if x == puffin::Rejection.Deferred { mask = mask | (1 << i); } else { rej = x; }
        }
        i += 1;
    }
    r.phase = 1;
    i = 0;
    const for <N, A> in fields<In> {
        if (rej == puffin::Rejection.None || r.dry) && ((mask >> i) & 1) == 1 { rej = puffin_extract(input.A, r); }
        i += 1;
    }
    return rej;
}
