import src.types;
import src.jsonapi;
import std;

// A JSON encoder and decoder over Goose structs, in pure Goose. A struct is an object (its field names are the keys), a
// limited string `u8[..N]` is a string, a limited or fixed array is an array, an enum with no payloads is its variant's
// name as a string, and numbers and booleans are what they look like. Decoding is strict (RFC 8259 syntax, no trailing
// text) and into fixed-size values: a field with no default must be present, an unknown key is skipped, a string longer
// than its capacity is an error.
//
// The encoder is `puffin_json_put(out, value)` and the decoder `puffin_json_get(reader, value)`. They are top-level
// overloads, so an application adds its own the same way Puffin does. Limited strings come in capacities 16, 32, 64, 128,
// 256, 512, 1024 and 4096, limited arrays `T[..N]` in 4 to 256 and fixed arrays `T[N]` in a few sizes; for any other
// size add a one-line overload next to the application's types, as `puffin::puffin_json_enum_put` shows for enums.

// The decoder's state: the text, the position and whether anything went wrong.

fn puffin_json_ws(r: puffin::JsonReader&) {
    while r.pos < r.text.len {
        let c = r.text[r.pos];
        if c == ' ' || c == '\n' || c == '\r' || c == '\t' { r.pos += 1; } else { break; }
    }
}

fn puffin_json_peek(r: puffin::JsonReader&) -> u8 {
    puffin_json_ws(r);
    if r.pos < r.text.len { return r.text[r.pos]; }
    return 0;
}

fn puffin_json_eat(r: puffin::JsonReader&, ch: u8) -> bool {
    puffin_json_ws(r);
    if r.pos < r.text.len && r.text[r.pos] == ch { r.pos += 1; return true; }
    r.err = true;
    return false;
}

// ---- encoding ----

fn puffin_json_hex(c: u8) -> u8 { return "0123456789abcdef"[c & 15]; }

// Writes `s` as a JSON string with the escapes the syntax requires.
fn puffin_json_put_text(out: u8[>..]&, s: const u8[:]) {
    out.push('"');
    for i in s.len {
        let c = s[i];
        if c == '"' || c == '\\' { out.push('\\'); out.push(c); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c < 0x20 { out.append("\\u00"); out.push(puffin_json_hex(c >> 4)); out.push(puffin_json_hex(c)); }
        else { out.push(c); }
    }
    out.push('"');
}

fn puffin_json_put(out: u8[>..]&, v: i64&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: i32&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: i16&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: i8&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: u64&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: u32&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: u16&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: u8&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: f64&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: f32&) { format(out, v); }
fn puffin_json_put(out: u8[>..]&, v: bool&) { out.append(if v { "true" } else { "false" }); }

// The encoder for an enum without payloads: its variant's name as a string. An application writes one line per enum,
// `fn puffin_json_put(out: u8[>..]&, v: Sort&) { puffin::puffin_json_enum_put(out, v); }`.
fn puffin_json_enum_put<E>(out: u8[>..]&, v: E&) {
    out.push('"');
    match v {
        const for <N, V> in variants<E> { V => { out.append(N); }, },
    }
    out.push('"');
}

// Any struct: an object with one key per field.
fn puffin_json_put<T>(out: u8[>..]&, v: T&) {
    out.push('{');
    var first = true;
    const for <N, A> in fields<T> {
        if !first { out.push(','); }
        first = false;
        out.push('"');
        out.append(N);
        out.append("\":");
        puffin_json_put(out, v.A);
    }
    out.push('}');
}

fn puffin_json_put(out: u8[>..]&, v: u8[..16]&) { puffin_json_put_text(out, v[..]); }
fn puffin_json_put(out: u8[>..]&, v: u8[..32]&) { puffin_json_put_text(out, v[..]); }
fn puffin_json_put(out: u8[>..]&, v: u8[..64]&) { puffin_json_put_text(out, v[..]); }
fn puffin_json_put(out: u8[>..]&, v: u8[..128]&) { puffin_json_put_text(out, v[..]); }
fn puffin_json_put(out: u8[>..]&, v: u8[..256]&) { puffin_json_put_text(out, v[..]); }
fn puffin_json_put(out: u8[>..]&, v: u8[..512]&) { puffin_json_put_text(out, v[..]); }
fn puffin_json_put(out: u8[>..]&, v: u8[..1024]&) { puffin_json_put_text(out, v[..]); }
fn puffin_json_put(out: u8[>..]&, v: u8[..4096]&) { puffin_json_put_text(out, v[..]); }

// ---- decoding ----

// Reads a number's text (sign, digits, fraction and exponent) and returns it.
fn puffin_json_number(r: puffin::JsonReader&) -> const u8[:] {
    puffin_json_ws(r);
    let start = r.pos;
    while r.pos < r.text.len {
        let c = r.text[r.pos];
        if (c >= '0' && c <= '9') || c == '-' || c == '+' || c == '.' || c == 'e' || c == 'E' { r.pos += 1; } else { break; }
    }
    if r.pos == start { r.err = true; }
    return r.text[start..r.pos];
}

// Reads an integer in `lo..=hi`.
fn puffin_json_int(r: puffin::JsonReader&, lo: i64, hi: i64) -> i64 {
    let t = puffin_json_number(r);
    if r.err { return 0; }
    var i = 0;
    var neg = false;
    if t.len > 0 && t[0] == '-' { neg = true; i = 1; }
    if i >= t.len || t.len - i > 18 { r.err = true; return 0; }
    if t[i] == '0' && t.len - i > 1 { r.err = true; return 0; }
    var n = 0;
    while i < t.len {
        if t[i] < '0' || t[i] > '9' { r.err = true; return 0; }
        n = n * 10 + (t[i] - '0');
        i += 1;
    }
    if neg { n = -n; }
    if n < lo || n > hi { r.err = true; return 0; }
    return n;
}

// Appends the UTF-8 encoding of the code point `cp` to the limited string `dst` (capacity `cap`); false when it is full.
fn puffin_json_utf8(dst: u8[:], len: i64&, cap: i64, cp: i64) -> bool {
    var n = 1;
    if cp >= 0x10000 { n = 4; } else if cp >= 0x800 { n = 3; } else if cp >= 0x80 { n = 2; }
    if len + n > cap { return false; }
    if n == 1 { dst[len] = cp as! u8; }
    else if n == 2 { dst[len] = (0xC0 | (cp >> 6)) as! u8; dst[len + 1] = (0x80 | (cp & 0x3F)) as! u8; }
    else if n == 3 { dst[len] = (0xE0 | (cp >> 12)) as! u8; dst[len + 1] = (0x80 | ((cp >> 6) & 0x3F)) as! u8; dst[len + 2] = (0x80 | (cp & 0x3F)) as! u8; }
    else { dst[len] = (0xF0 | (cp >> 18)) as! u8; dst[len + 1] = (0x80 | ((cp >> 12) & 0x3F)) as! u8; dst[len + 2] = (0x80 | ((cp >> 6) & 0x3F)) as! u8; dst[len + 3] = (0x80 | (cp & 0x3F)) as! u8; }
    len += n;
    return true;
}

fn puffin_json_hex4(r: puffin::JsonReader&) -> i64 {
    if r.pos + 4 > r.text.len { r.err = true; return 0; }
    var v = 0;
    for k in 4 {
        let c = r.text[r.pos + k];
        var d = -1;
        if c >= '0' && c <= '9' { d = c - '0'; } else if c >= 'a' && c <= 'f' { d = (c - 'a') as i64 + 10; } else if c >= 'A' && c <= 'F' { d = (c - 'A') as i64 + 10; }
        if d < 0 { r.err = true; return 0; }
        v = v * 16 + d;
    }
    r.pos += 4;
    return v;
}

// Reads a string into the bytes `dst` (a limited string's capacity), unescaping it; returns its length.
fn puffin_json_string_into(r: puffin::JsonReader&, dst: u8[:], cap: i64) -> i64 {
    puffin_json_ws(r);
    if r.pos >= r.text.len || r.text[r.pos] != '"' { r.err = true; return 0; }
    r.pos += 1;
    var len = 0;
    loop {
        if r.pos >= r.text.len { r.err = true; return len; }
        var c = r.text[r.pos];
        r.pos += 1;
        if c == '"' { return len; }
        if c < 0x20 { r.err = true; return len; }
        if c == '\\' {
            if r.pos >= r.text.len { r.err = true; return len; }
            let e = r.text[r.pos];
            r.pos += 1;
            if e == 'n' { c = '\n'; } else if e == 't' { c = '\t'; } else if e == 'r' { c = '\r'; } else if e == 'b' { c = 8; } else if e == 'f' { c = 12; }
            else if e == '"' || e == '\\' || e == '/' { c = e; }
            else if e == 'u' {
                var cp = puffin_json_hex4(r);
                if r.err { return len; }
                if cp >= 0xD800 && cp < 0xDC00 {
                    if r.pos + 6 > r.text.len || r.text[r.pos] != '\\' || r.text[r.pos + 1] != 'u' { r.err = true; return len; }
                    r.pos += 2;
                    let lo = puffin_json_hex4(r);
                    if r.err || lo < 0xDC00 || lo > 0xDFFF { r.err = true; return len; }
                    cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                } else if cp >= 0xDC00 && cp <= 0xDFFF { r.err = true; return len; }
                if !puffin_json_utf8(dst, len, cap, cp) { r.err = true; return len; }
                continue;
            } else { r.err = true; return len; }
        }
        if len >= cap { r.err = true; return len; }
        dst[len] = c;
        len += 1;
    }
}

// Reads a string and returns its raw (still escaped) bytes: for keys, which are compared as written.
fn puffin_json_raw_string(r: puffin::JsonReader&) -> const u8[:] {
    puffin_json_ws(r);
    if r.pos >= r.text.len || r.text[r.pos] != '"' { r.err = true; return r.text[0..0]; }
    r.pos += 1;
    let start = r.pos;
    while r.pos < r.text.len && r.text[r.pos] != '"' {
        if r.text[r.pos] < 0x20 { r.err = true; return r.text[0..0]; }
        if r.text[r.pos] == '\\' { r.pos += 1; }
        r.pos += 1;
    }
    if r.pos >= r.text.len { r.err = true; return r.text[0..0]; }
    let s = r.text[start..r.pos];
    r.pos += 1;
    return s;
}

// Skips one value of any shape, at most 64 levels deep.
fn puffin_json_skip(r: puffin::JsonReader&) {
    let c = puffin_json_peek(r);
    if c == '"' { let s = puffin_json_raw_string(r); return; }
    if c == '{' || c == '[' {
        var depth = 0;
        while r.pos < r.text.len {
            let d = r.text[r.pos];
            if d == '"' { let s = puffin_json_raw_string(r); if r.err { return; } continue; }
            if d == '{' || d == '[' { depth += 1; if depth > 64 { r.err = true; return; } }
            if d == '}' || d == ']' { depth -= 1; }
            r.pos += 1;
            if depth == 0 { return; }
        }
        r.err = true;
        return;
    }
    if c == 't' { if r.pos + 4 <= r.text.len && r.text[r.pos..r.pos + 4] == "true" { r.pos += 4; return; } r.err = true; return; }
    if c == 'f' { if r.pos + 5 <= r.text.len && r.text[r.pos..r.pos + 5] == "false" { r.pos += 5; return; } r.err = true; return; }
    if c == 'n' { if r.pos + 4 <= r.text.len && r.text[r.pos..r.pos + 4] == "null" { r.pos += 4; return; } r.err = true; return; }
    let t = puffin_json_number(r);
}

fn puffin_json_get(r: puffin::JsonReader&, v: i64&) { v = puffin_json_int(r, -9223372036854775807, 9223372036854775807); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32&) { v = puffin_json_int(r, -2147483648, 2147483647) as! i32; }
fn puffin_json_get(r: puffin::JsonReader&, v: i16&) { v = puffin_json_int(r, -32768, 32767) as! i16; }
fn puffin_json_get(r: puffin::JsonReader&, v: i8&) { v = puffin_json_int(r, -128, 127) as! i8; }
fn puffin_json_get(r: puffin::JsonReader&, v: u64&) { v = puffin_json_int(r, 0, 9223372036854775807) as! u64; }
fn puffin_json_get(r: puffin::JsonReader&, v: u32&) { v = puffin_json_int(r, 0, 4294967295) as! u32; }
fn puffin_json_get(r: puffin::JsonReader&, v: u16&) { v = puffin_json_int(r, 0, 65535) as! u16; }
fn puffin_json_get(r: puffin::JsonReader&, v: u8&) { v = puffin_json_int(r, 0, 255) as! u8; }
fn puffin_json_get(r: puffin::JsonReader&, v: f64&) {
    let t = puffin_json_number(r);
    if r.err { return; }
    let x, ok = parse_flt(t);
    if !ok { r.err = true; } else { v = x; }
}
fn puffin_json_get(r: puffin::JsonReader&, v: f32&) {
    let t = puffin_json_number(r);
    if r.err { return; }
    let x, ok = parse_flt(t);
    if !ok { r.err = true; } else { v = x as f32; }
}
fn puffin_json_get(r: puffin::JsonReader&, v: bool&) {
    let c = puffin_json_peek(r);
    if c == 't' && r.pos + 4 <= r.text.len && r.text[r.pos..r.pos + 4] == "true" { v = true; r.pos += 4; }
    else if c == 'f' && r.pos + 5 <= r.text.len && r.text[r.pos..r.pos + 5] == "false" { v = false; r.pos += 5; }
    else { r.err = true; }
}

// The decoder for an enum without payloads: the variant named by a string. One line per enum, like `puffin_json_enum_put`.
fn puffin_json_enum_get<E>(r: puffin::JsonReader&, v: E&) {
    let s = puffin_json_raw_string(r);
    if r.err { return; }
    var hit = false;
    const for <N, V> in variants<E> { if s == N { v = V; hit = true; } }
    if !hit { r.err = true; }
}

// Any struct: an object. Keys may come in any order; a field without a default must be present.
fn puffin_json_get<T>(r: puffin::JsonReader&, v: T&) {
    if !puffin_json_eat(r, '{') { return; }
    r.depth += 1;
    if r.depth > 32 { r.err = true; return; }
    var seen: u64 = 0;
    if puffin_json_peek(r) == '}' {
        r.pos += 1;
    } else {
        loop {
            let key = puffin_json_raw_string(r);
            if !puffin_json_eat(r, ':') { return; }
            var hit = false;
            var idx: u64 = 0;
            const for <N, A> in fields<T> {
                if !hit && key == N {
                    hit = true;
                    seen = seen | (1 << idx);
                    puffin_json_get(r, v.A);
                }
                idx += 1;
            }
            if !hit { puffin_json_skip(r); }
            if r.err { return; }
            let c = puffin_json_peek(r);
            r.pos += 1;
            if c == '}' { break; }
            if c != ',' { r.err = true; return; }
        }
    }
    var idx: u64 = 0;
    const for <N, A> in fields<T> {
        const if !has_default<A> {
            if (seen >> idx) & 1 == 0 { r.err = true; }
        }
        idx += 1;
    }
    r.depth -= 1;
}

fn puffin_json_get(r: puffin::JsonReader&, v: u8[..16]&) { var tmp: u8[16] = [0; 16]; let n = puffin_json_string_into(r, tmp[..], 16); v.clear(); v.append(tmp[..n]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u8[..32]&) { var tmp: u8[32] = [0; 32]; let n = puffin_json_string_into(r, tmp[..], 32); v.clear(); v.append(tmp[..n]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u8[..64]&) { var tmp: u8[64] = [0; 64]; let n = puffin_json_string_into(r, tmp[..], 64); v.clear(); v.append(tmp[..n]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u8[..128]&) { var tmp: u8[128] = [0; 128]; let n = puffin_json_string_into(r, tmp[..], 128); v.clear(); v.append(tmp[..n]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u8[..256]&) { var tmp: u8[256] = [0; 256]; let n = puffin_json_string_into(r, tmp[..], 256); v.clear(); v.append(tmp[..n]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u8[..512]&) { var tmp: u8[512] = [0; 512]; let n = puffin_json_string_into(r, tmp[..], 512); v.clear(); v.append(tmp[..n]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u8[..1024]&) { var tmp: u8[1024] = [0; 1024]; let n = puffin_json_string_into(r, tmp[..], 1024); v.clear(); v.append(tmp[..n]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u8[..4096]&) { var tmp: u8[4096] = [0; 4096]; let n = puffin_json_string_into(r, tmp[..], 4096); v.clear(); v.append(tmp[..n]); }

// Arrays. Goose does not rank one generic pattern above another, so a generic overload for `T[..N]` would be ambiguous with
// the one for structs; the arrays of numbers and booleans below are written out, and an array of anything else takes two
// lines in the application, `fn puffin_json_put(out: u8[>..]&, v: Entry[..50]&) { puffin::puffin_json_put_items(out, v[..]); }` and
// `fn puffin_json_get(r: puffin::puffin::JsonReader&, v: Entry[..50]&) { puffin::puffin_json_get_limited(r, v, default<Entry>()); }`.

// Writes the elements of `items` as a JSON array.
fn puffin_json_put_items<T>(out: u8[>..]&, items: T[:]) {
    out.push('[');
    for i in items.len {
        if i > 0 { out.push(','); }
        puffin_json_put(out, items[i]);
    }
    out.push(']');
}

// Reads a JSON array into the limited array `v`, pushing `proto` for each element and decoding into it.
fn puffin_json_get_limited<A, T>(r: puffin::JsonReader&, v: A&, proto: T) {
    v.clear();
    if !puffin_json_eat(r, '[') { return; }
    if puffin_json_peek(r) == ']' { r.pos += 1; return; }
    loop {
        if v.len >= v.cap { r.err = true; return; }
        v.push(proto);
        puffin_json_get(r, v[v.len - 1]);
        if r.err { return; }
        let ch = puffin_json_peek(r);
        r.pos += 1;
        if ch == ']' { return; }
        if ch != ',' { r.err = true; return; }
    }
}

// Reads a JSON array into the fixed array `v`, which it must fill exactly.
fn puffin_json_get_fixed<A>(r: puffin::JsonReader&, v: A&) {
    if !puffin_json_eat(r, '[') { return; }
    for i in v.len {
        if i > 0 { if !puffin_json_eat(r, ',') { return; } }
        puffin_json_get(r, v[i]);
        if r.err { return; }
    }
    puffin_json_eat(r, ']');
}

fn puffin_json_put(out: u8[>..]&, v: i64[..4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[..4]&) { puffin_json_get_limited(r, v, default<i64>()); }
fn puffin_json_put(out: u8[>..]&, v: i64[..8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[..8]&) { puffin_json_get_limited(r, v, default<i64>()); }
fn puffin_json_put(out: u8[>..]&, v: i64[..16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[..16]&) { puffin_json_get_limited(r, v, default<i64>()); }
fn puffin_json_put(out: u8[>..]&, v: i64[..32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[..32]&) { puffin_json_get_limited(r, v, default<i64>()); }
fn puffin_json_put(out: u8[>..]&, v: i64[..64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[..64]&) { puffin_json_get_limited(r, v, default<i64>()); }
fn puffin_json_put(out: u8[>..]&, v: i64[..128]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[..128]&) { puffin_json_get_limited(r, v, default<i64>()); }
fn puffin_json_put(out: u8[>..]&, v: i64[..256]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[..256]&) { puffin_json_get_limited(r, v, default<i64>()); }
fn puffin_json_put(out: u8[>..]&, v: i64[..1024]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[..1024]&) { puffin_json_get_limited(r, v, default<i64>()); }
fn puffin_json_put(out: u8[>..]&, v: i64[2]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[2]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i64[3]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[3]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i64[4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[4]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i64[8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[8]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i64[16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[16]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i64[32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[32]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i64[64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i64[64]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i32[..4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[..4]&) { puffin_json_get_limited(r, v, default<i32>()); }
fn puffin_json_put(out: u8[>..]&, v: i32[..8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[..8]&) { puffin_json_get_limited(r, v, default<i32>()); }
fn puffin_json_put(out: u8[>..]&, v: i32[..16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[..16]&) { puffin_json_get_limited(r, v, default<i32>()); }
fn puffin_json_put(out: u8[>..]&, v: i32[..32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[..32]&) { puffin_json_get_limited(r, v, default<i32>()); }
fn puffin_json_put(out: u8[>..]&, v: i32[..64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[..64]&) { puffin_json_get_limited(r, v, default<i32>()); }
fn puffin_json_put(out: u8[>..]&, v: i32[..128]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[..128]&) { puffin_json_get_limited(r, v, default<i32>()); }
fn puffin_json_put(out: u8[>..]&, v: i32[..256]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[..256]&) { puffin_json_get_limited(r, v, default<i32>()); }
fn puffin_json_put(out: u8[>..]&, v: i32[..1024]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[..1024]&) { puffin_json_get_limited(r, v, default<i32>()); }
fn puffin_json_put(out: u8[>..]&, v: i32[2]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[2]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i32[3]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[3]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i32[4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[4]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i32[8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[8]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i32[16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[16]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i32[32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[32]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: i32[64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: i32[64]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u32[..4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[..4]&) { puffin_json_get_limited(r, v, default<u32>()); }
fn puffin_json_put(out: u8[>..]&, v: u32[..8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[..8]&) { puffin_json_get_limited(r, v, default<u32>()); }
fn puffin_json_put(out: u8[>..]&, v: u32[..16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[..16]&) { puffin_json_get_limited(r, v, default<u32>()); }
fn puffin_json_put(out: u8[>..]&, v: u32[..32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[..32]&) { puffin_json_get_limited(r, v, default<u32>()); }
fn puffin_json_put(out: u8[>..]&, v: u32[..64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[..64]&) { puffin_json_get_limited(r, v, default<u32>()); }
fn puffin_json_put(out: u8[>..]&, v: u32[..128]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[..128]&) { puffin_json_get_limited(r, v, default<u32>()); }
fn puffin_json_put(out: u8[>..]&, v: u32[..256]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[..256]&) { puffin_json_get_limited(r, v, default<u32>()); }
fn puffin_json_put(out: u8[>..]&, v: u32[..1024]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[..1024]&) { puffin_json_get_limited(r, v, default<u32>()); }
fn puffin_json_put(out: u8[>..]&, v: u32[2]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[2]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u32[3]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[3]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u32[4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[4]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u32[8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[8]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u32[16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[16]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u32[32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[32]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u32[64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u32[64]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u16[..4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[..4]&) { puffin_json_get_limited(r, v, default<u16>()); }
fn puffin_json_put(out: u8[>..]&, v: u16[..8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[..8]&) { puffin_json_get_limited(r, v, default<u16>()); }
fn puffin_json_put(out: u8[>..]&, v: u16[..16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[..16]&) { puffin_json_get_limited(r, v, default<u16>()); }
fn puffin_json_put(out: u8[>..]&, v: u16[..32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[..32]&) { puffin_json_get_limited(r, v, default<u16>()); }
fn puffin_json_put(out: u8[>..]&, v: u16[..64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[..64]&) { puffin_json_get_limited(r, v, default<u16>()); }
fn puffin_json_put(out: u8[>..]&, v: u16[..128]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[..128]&) { puffin_json_get_limited(r, v, default<u16>()); }
fn puffin_json_put(out: u8[>..]&, v: u16[..256]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[..256]&) { puffin_json_get_limited(r, v, default<u16>()); }
fn puffin_json_put(out: u8[>..]&, v: u16[..1024]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[..1024]&) { puffin_json_get_limited(r, v, default<u16>()); }
fn puffin_json_put(out: u8[>..]&, v: u16[2]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[2]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u16[3]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[3]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u16[4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[4]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u16[8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[8]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u16[16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[16]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u16[32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[32]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: u16[64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: u16[64]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: f64[..4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[..4]&) { puffin_json_get_limited(r, v, default<f64>()); }
fn puffin_json_put(out: u8[>..]&, v: f64[..8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[..8]&) { puffin_json_get_limited(r, v, default<f64>()); }
fn puffin_json_put(out: u8[>..]&, v: f64[..16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[..16]&) { puffin_json_get_limited(r, v, default<f64>()); }
fn puffin_json_put(out: u8[>..]&, v: f64[..32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[..32]&) { puffin_json_get_limited(r, v, default<f64>()); }
fn puffin_json_put(out: u8[>..]&, v: f64[..64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[..64]&) { puffin_json_get_limited(r, v, default<f64>()); }
fn puffin_json_put(out: u8[>..]&, v: f64[..128]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[..128]&) { puffin_json_get_limited(r, v, default<f64>()); }
fn puffin_json_put(out: u8[>..]&, v: f64[..256]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[..256]&) { puffin_json_get_limited(r, v, default<f64>()); }
fn puffin_json_put(out: u8[>..]&, v: f64[..1024]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[..1024]&) { puffin_json_get_limited(r, v, default<f64>()); }
fn puffin_json_put(out: u8[>..]&, v: f64[2]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[2]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: f64[3]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[3]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: f64[4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[4]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: f64[8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[8]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: f64[16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[16]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: f64[32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[32]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: f64[64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: f64[64]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: bool[..4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[..4]&) { puffin_json_get_limited(r, v, default<bool>()); }
fn puffin_json_put(out: u8[>..]&, v: bool[..8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[..8]&) { puffin_json_get_limited(r, v, default<bool>()); }
fn puffin_json_put(out: u8[>..]&, v: bool[..16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[..16]&) { puffin_json_get_limited(r, v, default<bool>()); }
fn puffin_json_put(out: u8[>..]&, v: bool[..32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[..32]&) { puffin_json_get_limited(r, v, default<bool>()); }
fn puffin_json_put(out: u8[>..]&, v: bool[..64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[..64]&) { puffin_json_get_limited(r, v, default<bool>()); }
fn puffin_json_put(out: u8[>..]&, v: bool[..128]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[..128]&) { puffin_json_get_limited(r, v, default<bool>()); }
fn puffin_json_put(out: u8[>..]&, v: bool[..256]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[..256]&) { puffin_json_get_limited(r, v, default<bool>()); }
fn puffin_json_put(out: u8[>..]&, v: bool[..1024]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[..1024]&) { puffin_json_get_limited(r, v, default<bool>()); }
fn puffin_json_put(out: u8[>..]&, v: bool[2]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[2]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: bool[3]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[3]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: bool[4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[4]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: bool[8]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[8]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: bool[16]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[16]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: bool[32]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[32]&) { puffin_json_get_fixed(r, v); }
fn puffin_json_put(out: u8[>..]&, v: bool[64]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: bool[64]&) { puffin_json_get_fixed(r, v); }
