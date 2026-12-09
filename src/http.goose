import aukio;
import src.types;
namespace puffin;

// The HTTP/1.1 request-head parser (RFC 9112), strict by design: it refuses what request smuggling relies on. It works in
// place on the connection's read buffer and records ranges, so nothing is copied.
//
// Rules enforced: CRLF line endings only; the method and header names are tokens; no whitespace before the colon; field
// values hold no control characters; no obsolete line folding; the target is origin-form with no fragment; `Content-Length`
// is digits only and every copy must agree; `Transfer-Encoding` is `chunked` or refused, and never together with
// `Content-Length`; an HTTP/1.1 request carries exactly one `Host`; limits on the head, the target and the header count.

// Character classes: 1 for a token character (RFC 9110), for a field-value byte (tab, space, visible ASCII and the
// bytes above 127) and for a request-target byte (visible ASCII except `#`).
let detail_TOKEN: u8[256] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 1, 0, 1, 1, 1, 1, 1, 0, 0, 1, 1, 0, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0,
    0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 0, 1, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
];
let detail_VALUE: u8[256] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
];
let detail_TARGET: u8[256] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
];

fn detail_lower(c: u8) -> u8 { return if c >= 'A' && c <= 'Z' { c + 32 } else { c }; }

// True when `s` equals the lower-case `lit`, ignoring the case of `s`.
fn detail_ieq(s: const u8[:], lit: const u8[:]) -> bool {
    if s.len != lit.len { return false; }
    for i in s.len { if detail_lower(s[i]) != lit[i] { return false; } }
    return true;
}

// The bytes `off..off + len` of `b`.
fn detail_slice(b: const u8[:], off: i64, len: i64) -> const u8[:] { return b[off..off + len]; }

// The bytes a span names in `b`.
fn detail_span(b: const u8[:], s: Span) -> const u8[:] {
    let a = s.off as i64;
    return b[a..a + s.len];
}

// Looks for the end of the head in `b[from..]`: the empty line, found as four bytes `\r\n\r\n`. `scan` is where the
// next call starts (a head split across reads is not scanned twice). Returns the head's length when it is complete, 0
// when more bytes are needed, and sets `err` for a bare line feed or a head over `max_head` bytes.
fn detail_find_head_end(b: const u8[:], scan: i64&, max_head: i64, err: ParseErr&) -> i64 {
    var i = scan;
    // Jump from line feed to line feed with memchr: the head's only structure is its lines.
    loop {
        let nl = aukio::find_byte(b, i, '\n');
        if nl < 0 { break; }
        if nl == 0 || b[nl - 1] != '\r' { err = ParseErr.BadRequest; return 0; }
        if nl >= 3 && b[nl - 2] == '\n' && b[nl - 3] == '\r' {
            if nl + 1 > max_head { err = ParseErr.HeadTooLarge; return 0; }
            scan = nl + 1;
            return nl + 1;
        }
        if nl + 1 >= max_head { err = ParseErr.HeadTooLarge; return 0; }
        i = nl + 1;
    }
    scan = b.len;
    if b.len >= max_head { err = ParseErr.HeadTooLarge; }
    return 0;
}

fn detail_method_of(m: const u8[:]) -> Method {
    return if m == "GET" { Method.Get } else if m == "POST" { Method.Post } else if m == "HEAD" { Method.Head }
        else if m == "PUT" { Method.Put } else if m == "DELETE" { Method.Delete } else if m == "PATCH" { Method.Patch }
        else if m == "OPTIONS" { Method.Options } else { Method.Other };
}

fn detail_trim_left(b: const u8[:], i: i64, end: i64) -> i64 {
    var k = i;
    while k < end && (b[k] == ' ' || b[k] == '\t') { k += 1; }
    return k;
}

// Handles the comma-separated tokens of a `Connection` value.
fn detail_connection(value: const u8[:], r: Req&) {
    var i = 0;
    while i < value.len {
        var e = i;
        while e < value.len && value[e] != ',' { e += 1; }
        var a = i;
        var z = e;
        while a < z && (value[a] == ' ' || value[a] == '\t') { a += 1; }
        while z > a && (value[z - 1] == ' ' || value[z - 1] == '\t') { z -= 1; }
        let t = value[a..z];
        if detail_ieq(t, "close") { r.keep_alive = false; } else if detail_ieq(t, "keep-alive") && r.minor == 0 { r.keep_alive = true; }
        i = e + 1;
    }
}

// Parses the complete head `b` (which ends with the empty line) into `r`. `max_headers` and `max_uri` are the limits.
fn detail_parse_head(b: const u8[:], r: Req&, max_headers: i64, max_uri: i64) -> ParseErr {
    let n = b.len;
    var i = 0;
    r.nheaders = 0;
    r.nparams = 0;
    r.has_length = false;
    r.content_length = 0;
    r.chunked = false;
    r.expect_continue = false;
    r.head_len = n;
    r.route = -1;
    r.dry = false;
    // method
    while i < n && detail_TOKEN[b[i]] == 1 { i += 1; }
    if i == 0 || i >= n || b[i] != ' ' { return ParseErr.BadRequest; }
    r.method = detail_method_of(b[0..i]);
    i += 1;
    // target
    let ts = i;
    var q = -1;
    while i < n && b[i] != ' ' {
        let c = b[i];
        if c == '?' && q < 0 { q = i; } else if detail_TARGET[c] == 0 { return ParseErr.BadRequest; }
        i += 1;
    }
    if i >= n { return ParseErr.BadRequest; }
    if i - ts > max_uri { return ParseErr.UriTooLong; }
    if i == ts || b[ts] != '/' { return ParseErr.BadRequest; }
    if q >= 0 {
        r.path = Span { off: ts as! u16, len: (q - ts) as! u16 };
        r.query = Span { off: (q + 1) as! u16, len: (i - q - 1) as! u16 };
    } else {
        r.path = Span { off: ts as! u16, len: (i - ts) as! u16 };
        r.query = Span { off: 0, len: 0 };
    }
    i += 1;
    // version: HTTP/1.0 or HTTP/1.1, then the end of the line
    if i + 10 > n { return ParseErr.BadRequest; }
    if !(b[i] == 'H' && b[i + 1] == 'T' && b[i + 2] == 'T' && b[i + 3] == 'P' && b[i + 4] == '/') { return ParseErr.BadRequest; }
    let major = b[i + 5];
    let minor = b[i + 7];
    if b[i + 6] != '.' || major < '0' || major > '9' || minor < '0' || minor > '9' { return ParseErr.BadRequest; }
    if b[i + 8] != '\r' || b[i + 9] != '\n' { return ParseErr.BadRequest; }
    if major != '1' || (minor != '0' && minor != '1') { return ParseErr.BadVersion; }
    r.minor = minor - '0';
    r.keep_alive = r.minor == 1;
    i += 10;
    var hosts = 0;
    var te_seen = false;
    // headers
    loop {
        if i >= n { return ParseErr.BadRequest; }
        if b[i] == '\r' {
            if i + 1 < n && b[i + 1] == '\n' && i + 2 == n { break; }
            return ParseErr.BadRequest;
        }
        if b[i] == ' ' || b[i] == '\t' { return ParseErr.Folding; }
        if r.nheaders >= max_headers || r.nheaders >= MAX_HEADERS { return ParseErr.TooManyHeaders; }
        let ns = i;
        while i < n && detail_TOKEN[b[i]] == 1 { i += 1; }
        if i == ns || i >= n || b[i] != ':' { return ParseErr.BadRequest; }
        let ne = i;
        i += 1;
        i = detail_trim_left(b, i, n);
        let vs = i;
        while i < n && detail_VALUE[b[i]] == 1 { i += 1; }
        if i + 1 >= n || b[i] != '\r' || b[i + 1] != '\n' { return ParseErr.BadRequest; }
        var ve = i;
        while ve > vs && (b[ve - 1] == ' ' || b[ve - 1] == '\t') { ve -= 1; }
        i += 2;
        let name = b[ns..ne];
        let value = b[vs..ve];
        if name.len == 14 && detail_ieq(name, "content-length") {
            if value.len == 0 || value.len > 18 { return ParseErr.BadLength; }
            var v = 0;
            for k in value.len {
                if value[k] < '0' || value[k] > '9' { return ParseErr.BadLength; }
                v = v * 10 + (value[k] - '0');
            }
            if r.has_length && r.content_length != v { return ParseErr.BadLength; }
            r.has_length = true;
            r.content_length = v;
        } else if name.len == 17 && detail_ieq(name, "transfer-encoding") {
            if te_seen || r.minor == 0 { return ParseErr.BadEncoding; }
            te_seen = true;
            if !detail_ieq(value, "chunked") { return ParseErr.NotImplemented; }
            r.chunked = true;
        } else if name.len == 10 && detail_ieq(name, "connection") {
            detail_connection(value, r);
        } else if name.len == 6 && detail_ieq(name, "expect") {
            if !detail_ieq(value, "100-continue") { return ParseErr.ExpectationFailed; }
            r.expect_continue = true;
        } else if name.len == 4 && detail_ieq(name, "host") {
            hosts += 1;
        }
        r.headers[r.nheaders] = Header {
            name:  Span { off: ns as! u16, len: (ne - ns) as! u16 },
            value: Span { off: vs as! u16, len: (ve - vs) as! u16 },
        };
        r.nheaders += 1;
    }
    if r.chunked && r.has_length { return ParseErr.BadLength; }
    if hosts > 1 || (r.minor == 1 && hosts == 0) { return ParseErr.NoHost; }
    return ParseErr.None;
}

// The value of the first header called `name` (lower case), or an empty slice.
fn header(r: Req&, name: const u8[:]) -> const u8[:] {
    for k in r.nheaders {
        let h = r.headers[k];
        if h.name.len == name.len && detail_ieq(detail_span(r.buf, h.name), name) { return detail_span(r.buf, h.value); }
    }
    return r.buf[0..0];
}

// True when the request has a header called `name` (lower case).
fn has_header(r: Req&, name: const u8[:]) -> bool {
    for k in r.nheaders {
        let h = r.headers[k];
        if h.name.len == name.len && detail_ieq(detail_span(r.buf, h.name), name) { return true; }
    }
    return false;
}

// The request path as sent, without the query.
fn path(r: Req&) -> const u8[:] { return detail_span(r.buf, r.path); }

// The raw query string, without the `?`.
fn query(r: Req&) -> const u8[:] { return detail_span(r.buf, r.query); }

// The request body (empty before it has been read, and for a request without one).
fn body(r: Req&) -> const u8[:] { return r.body; }

// The request method.
fn method(r: Req&) -> Method { return r.method; }

// The HTTP status a parse error is answered with.
fn detail_parse_status(e: ParseErr) -> i64 {
    return match e {
        UriTooLong => 414,
        HeadTooLarge => 431,
        TooManyHeaders => 431,
        BadVersion => 505,
        NotImplemented => 501,
        ExpectationFailed => 417,
        _ => 400,
    };
}
