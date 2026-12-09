import aukio;
import src.types;
import src.http;
import src.state;
import src.extypes;
import src.json;
import src.jsonapi;
namespace puffin;

// The response types, and the Writer operations they use. A handler returns one value; the overload of `puffin_respond`
// for its type writes it. Puffin supplies `Text`, `Json<T>`, `Status`, `Redirect`, `WithStatus<R>`, `WithHeader<R>` and
// `Either<A, B>`; an application adds its own with one more overload:
//
//     fn puffin_respond(v: Created&, w: puffin::Writer&) { puffin::set_status(w, 201); ... }

// A text response: the bytes of a string literal or of any slice, copied into the response when it is written.
struct Text { data: const u8[:] = "", ctype: const u8[:] = "text/plain; charset=utf-8" }

// A response with a status and no body.
struct Status { code: u16 = 200 }

// A redirect: the status (303 by default) and the `Location`, up to 256 bytes.
struct Redirect { code: u16 = 303, location: u8[..256] = "" }

// `body` with its status replaced by `code`.
struct WithStatus<R> { code: u16, body: R }

// `body` with one more header, `name: value`.
struct WithHeader<R> { name: u8[..48], value: u8[..160], body: R }

// One of two responses: `first` when `is_first`, `second` otherwise.
struct Either<A, B> { is_first: bool, first: A, second: B }

// A `Text` response, for `puffin::text("ok")`.
fn text(s: const u8[:]) -> Text { return Text { s, "text/plain; charset=utf-8" }; }

// A `Text` response of another content type, such as `"text/html; charset=utf-8"`.
fn text_as(ctype: const u8[:], s: const u8[:]) -> Text { return Text { s, ctype }; }

// A response with only a status.
fn status(code: i64) -> Status { return Status { code as! u16 }; }

// A redirect to `location`.
fn redirect(location: const u8[:]) -> Redirect {
    var r = Redirect {};
    if location.len > 256 { abort("puffin::redirect: a location is at most 256 bytes"); }
    r.location.append(location);
    return r;
}

// Wraps a response with a status, such as `puffin::with_status(201, puffin::Json<T> { value })`.
fn with_status<R>(code: i64, body: R) -> WithStatus<R> { return WithStatus<R> { code as! u16, body }; }

// Wraps a response with one more header; the name is at most 48 bytes and the value at most 160.
fn with_header<R>(name: const u8[:], value: const u8[:], body: R) -> WithHeader<R> {
    var h = WithHeader<R> { "", "", body };
    if name.len > 48 || value.len > 160 { abort("puffin::with_header: a name is at most 48 bytes and a value 160"); }
    h.name.append(name);
    h.value.append(value);
    return h;
}

// The first alternative of an `Either<A, B>`; write the types, as in `puffin::first<Json<T>, Status>(v)`.
fn first<A, B>(a: A) -> Either<A, B> { return Either<A, B> { true, a, default<B>() }; }
// The second alternative of an `Either<A, B>`.
fn second<A, B>(b: B) -> Either<A, B> { return Either<A, B> { false, default<A>(), b }; }

// ---- the Writer ----

// Sets the response status.
fn set_status(w: Writer&, code: i64) { w.status = code; }

// Sets the body's content type.
fn set_content_type(w: Writer&, ctype: const u8[:]) {
    w.ctype.clear();
    if ctype.len <= 64 { w.ctype.append(ctype); } else { w.failed = true; }
}

// Adds a header to the response. A response that cannot hold it becomes a 500.
fn add_header(w: Writer&, name: const u8[:], value: const u8[:]) {
    if w.extra.len + name.len + value.len + 4 > 768 { w.failed = true; return; }
    w.extra.append(name);
    w.extra.append(": ");
    w.extra.append(value);
    w.extra.append("\r\n");
}

// Appends `bytes` to the body; false (and a 500 answer) when the write buffer cannot hold it.
fn write(w: Writer&, bytes: const u8[:]) -> bool {
    if w.room + w.len + bytes.len > w.buf.len { w.failed = true; return false; }
    let at = w.room + w.len;
    aukio::copy_bytes(w.buf[at..at + bytes.len], bytes);
    w.len += bytes.len;
    return true;
}

// Drops the body written so far, so an `after` hook can replace it.
fn clear_body(w: Writer&) { w.len = 0; }
