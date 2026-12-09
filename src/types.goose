import aukio;
namespace puffin;

// The types the whole framework shares: requests, rejections, routes, configuration and the connection slot.

// The request methods Puffin routes on. `Other` is any other token; a route cannot name it, so it only ever meets a
// 405 or a fallback.
enum Method { Get, Head, Post, Put, Delete, Patch, Options, Other }

// Why a request was refused before or during extraction. The first failure stops extraction and becomes the response:
// `BadRequest` 400, `Unauthorized` 401, `NotFound` 404, `PayloadTooLarge` 413, `Unsupported` 415, `Unprocessable` 422.
// `Deferred` is not a failure: a body extractor answers it in the first phase of extraction and runs in the second.
enum Rejection { None, BadRequest, Unauthorized, NotFound, PayloadTooLarge, Unsupported, Unprocessable, Deferred, Forbidden }

// What a before hook decides: carry on to the next hook and the handler, or answer the request itself.
enum Flow { Continue, Respond }

// A range of the connection's read buffer, in bytes.
struct Span { off: u16 = 0, len: u16 = 0 }

// One header of a parsed request: the name and the value, as ranges of the read buffer.
struct Header { name: Span = Span {}, value: Span = Span {} }

// One path parameter of the matched route: its name is a range of the route text, its value a range of the read buffer.
struct Param { name_off: u32 = 0, name_len: u16 = 0, off: u16 = 0, len: u16 = 0 }

// The most headers a request may carry and the most parameters a route may have.
let MAX_HEADERS: i64 = 64;
// The most `{name}` and `{*rest}` parameters one route pattern may have.
let MAX_PARAMS: i64 = 8;

// A parsed request head. Everything is a range of the connection's read buffer, so nothing is copied; the spans stay valid
// until the response is sent.
struct Req {
    // The connection slot this request belongs to.
    slot:            i64        = 0,
    method:          Method     = Method.Other,
    minor:           u8         = 1,
    keep_alive:      bool       = true,
    expect_continue: bool       = false,
    chunked:         bool       = false,
    has_length:      bool       = false,
    content_length:  i64        = 0,
    head_len:        i64        = 0,
    path:            Span       = Span {},
    query:           Span       = Span {},
    nheaders:        i64        = 0,
    headers:         Header[64] = [Header {}; 64],
    nparams:         i64        = 0,
    params:          Param[8]   = [Param {}; 8],
    // The request head, then (for a body held in the read buffer) the body that follows it.
    buf: const u8[:] = "",
    // The request body, once it has been read: a range of the read buffer or of a body block.
    body: const u8[:] = "",
    // True while a request is being asked what it wants: extractors record the parameters and body fields they need.
    dry: bool = false,
    // 0 while the fields that read the head are extracted, 1 while the body field is.
    phase:  u8  = 0,
    bodies: i64 = 0,
    // When the request's head was complete, in runtime-clock nanoseconds.
    start_ns: i64 = 0,
    // The matched route's index, or -1.
    route: i64 = -1,
    // The request's identifier, set by the request-id layer.
    id: u64 = 0,
}

// Why a head could not be parsed. `Incomplete` is not an error: more bytes are needed.
enum ParseErr {
    None, Incomplete, BadRequest, UriTooLong, HeadTooLarge, TooManyHeaders, BadVersion, BadLength, BadEncoding, NotImplemented,
    Folding, NoHost, ExpectationFailed,
}

// A route: a method, a path pattern with `{name}` and `{*rest}` segments, and the field of the application's task table
// that holds the handler. `timeout_ms` overrides the configured request timeout for this route (0 keeps it).
struct Route {
    method:     Method    = Method.Get,
    pattern:    u8[..128] = "",
    handler:    u8[..48]  = "",
    timeout_ms: i64       = 0,
    fallback:   bool      = false,
}

// The server's limits and timeouts. Every field has a safe default; see the guide for what each one bounds.
struct Config {
    // The port to listen on, and whether to listen on the loopback interface only.
    port:     u16  = 8080,
    loopback: bool = false,
    backlog:  i64  = 1024,
    // The most connections open at once. When the pool is full the listener stops accepting until one closes.
    max_conns: i64 = 10000,
    // Bytes of read buffer per connection. The request head (request line and headers) must fit in it.
    read_buffer: i64 = 8192,
    // The most headers one request may carry (at most 64) and the longest request target in bytes.
    max_headers: i64 = 64,
    max_uri:     i64 = 4096,
    // Bytes of write buffer for one response (head and body), and how many responses may be buffered at once.
    write_buffer: i64 = 32768,
    // The largest request body in bytes, and how many bodies that do not fit the read buffer may be held at once.
    body_capacity: i64 = 262144,
    max_bodies:    i64 = 32,
    // Timeouts in milliseconds: the whole head of a request, an idle keep-alive connection, the whole body, the handler,
    // and one response write. `grace_ms` is how long a handler that timed out has to clean up before it is stopped.
    header_timeout_ms:  i64 = 10000,
    idle_timeout_ms:    i64 = 60000,
    body_timeout_ms:    i64 = 30000,
    request_timeout_ms: i64 = 30000,
    write_timeout_ms:   i64 = 30000,
    grace_ms:           i64 = 100,
    // A connection older than this many milliseconds is closed after its current response, with up to a tenth more of
    // random jitter so a fleet does not reconnect together. 0 keeps connections as long as they stay active.
    max_age_ms: i64 = 0,
    // The most requests served on one connection (0 for no limit).
    max_requests: i64 = 0,
    // True to refuse keep-alive: every response closes the connection.
    close_after_response: bool = false,
}

// What the connection coroutine remembers about its connection. Slots live in a global pool and are named by index.
struct Slot {
    stream: aukio::TcpStream = aukio::TcpStream {},
    used:   bool             = false,
    // Where this slot's read buffer starts in the buffer arena, and how many of its bytes hold unread data.
    rbase: i64 = 0,
    rlen:  i64 = 0,
    // Bytes of the read buffer already scanned for the end of the head.
    scan: i64 = 0,
    // Write buffer and body block currently held (-1 for none).
    wblock: i64 = -1,
    bblock: i64 = -1,
    // The chunked-body decoder, when the body is chunked.
    chunk_state:       u8  = 0,
    chunk_left:        i64 = 0,
    chunk_size_digits: i64 = 0,
    chunk_line:        i64 = 0,
    chunk_trailer:     i64 = 0,
    // Raw bytes received into the body block and decoded bytes produced so far (chunked bodies).
    body_raw:  i64 = 0,
    body_dpos: i64 = 0,
    body_len:  i64 = 0,
    // Bytes of the read buffer the request used, and bytes of a pipelined request that arrived behind a chunked body
    // (they sit in the body block until the response is sent).
    consumed: i64  = 0,
    left_off: i64  = 0,
    left_len: i64  = 0,
    in_block: bool = false,
    // True while the connection waits for the first byte of a request: shutdown may cancel it then.
    idle: bool = false,
    // The request body's framing was not read: the connection must close after the response.
    unread_body: bool = false,
    // Timing, in runtime-clock nanoseconds.
    opened_ns:       i64 = 0,
    head_started_ns: i64 = 0,
    age_deadline:    i64 = 0,
    requests:        i64 = 0,
    // The handler task of the request in flight.
    h_index:      u32  = 0,
    h_generation: u32  = 0,
    h_token:      u64  = 0,
    h_kind:       i64  = -1,
    has_handler:  bool = false,
    // This connection's own task, so shutdown can stop it.
    c_index:      u32  = 0,
    c_generation: u32  = 0,
    has_task:     bool = false,
    // The request being served and the response being built.
    req:    Req  = Req {},
    status: i64  = 0,
    close:  bool = false,
    // Where the response starts in the write buffer and how many bytes of it there are.
    wstart: i64  = 0,
    wlen:   i64  = 0,
    served: bool = false,
}

// What a handler's response is written into: the status, the content type, extra headers and the body. A `puffin_respond`
// overload fills it; the connection then adds the status line, `Content-Length` and the connection header. The whole
// response must fit the write buffer (`Config.write_buffer`), or the answer becomes a 500.
struct Writer {
    status: i64       = 200,
    ctype:  u8[..64]  = "",
    extra:  u8[..768] = [],
    // The write buffer's bytes: the head is built just before `room`, the body goes after it.
    buf:  u8[:],
    room: i64 = 0,
    len:  i64 = 0,
    // The response failed to fit: the answer becomes a 500.
    failed: bool = false,
    // True when the response is for a HEAD request, so the body is dropped after its length is known.
    head_only: bool = false,
    // True when the connection must close after this response.
    close: bool = false,
}
