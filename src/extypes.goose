import src.types;
import src.http;
import src.state;
namespace puffin;

// The extractor types. A handler's input struct holds one field of these (or of the application's own types) for each part
// of the request it reads. `Json<T>` is also a response type.

// The path parameters of the route: each field of `T` is the `{name}` of the same name.
struct Path<T> { value: T }

// The query string: each field of `T` is the pair of the same name. A field with a default is optional.
struct Query<T> { value: T }

// An `application/x-www-form-urlencoded` body, decoded like a query string. It is the handler's body field.
struct Form<T> { value: T }

// Headers: each field of `T` is the header named like it, with underscores for hyphens. A field with a default is optional.
struct Headers<T> { value: T }

// A JSON body, or a JSON response. As a request it is the handler's body field.
struct Json<T> { value: T }

// The raw request body, a slice of the connection's buffer that stays valid while the handler runs. It is the handler's
// body field.
struct Body { slot: i64 = 0 }

// The request body of a `Body` input: bytes that stay valid until the handler returns. Read it where it is used and do
// not keep the slice across a wait or in a result.
fn bytes(b: Body&) -> const u8[:] { return detail_slots[b.slot].req.body; }

// The token of an `Authorization: Bearer` header, up to 256 bytes. A request without one is answered 401.
struct Bearer { token: u8[..256] = "" }

// A handler that reads nothing from the request takes this as its input: `coro fn health(input: puffin::None)`.
struct None {}

fn detail_hex(c: u8) -> i64 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return (c - 'a') as i64 + 10; }
    if c >= 'A' && c <= 'F' { return (c - 'A') as i64 + 10; }
    return -1;
}

// Records why a request is being rejected, for the response body (up to three parts, joined).
fn detail_fail(a: const u8[:], b: const u8[:] = "", c: const u8[:] = "") {
    detail_why.clear();
    var tmp: u8[>..] = [];
    format(tmp, a, b, c);
    var n = tmp.len;
    if n > 160 { n = 160; }
    detail_why.append(tmp[..n]);
}

// True when the media type `value` (a `Content-Type` header, parameters ignored) is `want`, or `application/*+json`.
fn detail_media(value: const u8[:], want: const u8[:]) -> bool {
    var e = 0;
    while e < value.len && value[e] != ';' { e += 1; }
    var a = 0;
    var z = e;
    while a < z && (value[a] == ' ' || value[a] == '\t') { a += 1; }
    while z > a && (value[z - 1] == ' ' || value[z - 1] == '\t') { z -= 1; }
    let t = value[a..z];
    if detail_ieq(t, want) { return true; }
    if want == "application/json" && t.len > 17 {
        // application/vnd.api+json
        if detail_ieq(t[0..12], "application/") && detail_ieq(t[t.len - 5..], "+json") { return true; }
    }
    return false;
}
