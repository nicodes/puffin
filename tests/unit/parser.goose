// The strict HTTP/1.1 head parser: what is accepted, and every kind of input that must be refused.
import aukio from "github.com/nicodes/aukio@v0.3.0";
import puffin from "../..";
import platform.aukio;

fn parse(label: const u8[:], raw: const u8[:]) {
    var r = puffin::Req {};
    var scan = 0;
    var err = puffin::ParseErr.None;
    let n = puffin::detail_find_head_end(raw, scan, 8192, err);
    if err != puffin::ParseErr.None { print(label, ": head ", err); return; }
    if n == 0 { print(label, ": incomplete"); return; }
    r.buf = raw;
    let e = puffin::detail_parse_head(raw[..n], r, 8, 64);
    if e != puffin::ParseErr.None { print(label, ": ", e, " -> ", puffin::detail_parse_status(e)); return; }
    print(label, ": ok ", r.method, " ", puffin::path(r), " [", puffin::query(r), "] minor ", r.minor, " keep-alive ", r.keep_alive, " length ", r.content_length, " chunked ", r.chunked);
}

fn main() {
    parse("simple", "GET /a/b?x=1 HTTP/1.1\r\nHost: h\r\nX-A:  v \r\n\r\n");
    parse("http 1.0", "GET / HTTP/1.0\r\nHost: h\r\n\r\n");
    parse("http 1.0 keep-alive", "GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n");
    parse("close", "GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
    parse("post length", "POST /x HTTP/1.1\r\nHost: h\r\nContent-Length: 12\r\n\r\n");
    parse("chunked", "POST /x HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked\r\n\r\n");
    parse("incomplete", "GET / HTTP/1.1\r\nHost: h\r\n");
    parse("bare lf", "GET / HTTP/1.1\nHost: h\n\n");
    parse("bare lf in head", "GET / HTTP/1.1\r\nHost: h\nX: y\r\n\r\n");
    parse("space before colon", "GET / HTTP/1.1\r\nHost : h\r\n\r\n");
    parse("obs-fold", "GET / HTTP/1.1\r\nHost: h\r\n folded\r\n\r\n");
    parse("length and chunked", "POST / HTTP/1.1\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n");
    parse("two lengths", "POST / HTTP/1.1\r\nContent-Length: 3\r\nContent-Length: 4\r\n\r\n");
    parse("same lengths twice", "POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 3\r\nContent-Length: 3\r\n\r\n");
    parse("length plus", "POST / HTTP/1.1\r\nContent-Length: +3\r\n\r\n");
    parse("length hex", "POST / HTTP/1.1\r\nContent-Length: 0x3\r\n\r\n");
    parse("length negative", "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n");
    parse("length overflow", "POST / HTTP/1.1\r\nContent-Length: 99999999999999999999\r\n\r\n");
    parse("length empty", "POST / HTTP/1.1\r\nContent-Length: \r\n\r\n");
    parse("te gzip", "POST / HTTP/1.1\r\nTransfer-Encoding: gzip, chunked\r\n\r\n");
    parse("te unknown", "POST / HTTP/1.1\r\nTransfer-Encoding: gzip\r\n\r\n");
    parse("te twice", "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n");
    parse("control char in value", "GET / HTTP/1.1\r\nX: a\x01b\r\n\r\n");
    parse("nul in value", "GET / HTTP/1.1\r\nX: a\x00b\r\n\r\n");
    parse("bad header name", "GET / HTTP/1.1\r\nX(Y): a\r\n\r\n");
    parse("empty header name", "GET / HTTP/1.1\r\n: a\r\n\r\n");
    parse("lowercase method", "get / HTTP/1.1\r\nHost: h\r\n\r\n");
    parse("unknown method", "BREW / HTTP/1.1\r\nHost: h\r\n\r\n");
    parse("absolute uri", "GET http://x/y HTTP/1.1\r\n\r\n");
    parse("no leading slash", "GET x HTTP/1.1\r\n\r\n");
    parse("connect", "CONNECT x:80 HTTP/1.1\r\n\r\n");
    parse("two spaces", "GET  / HTTP/1.1\r\n\r\n");
    parse("space in target", "GET /a b HTTP/1.1\r\n\r\n");
    parse("http 2", "GET / HTTP/2.0\r\n\r\n");
    parse("http 0.9", "GET /\r\n\r\n");
    parse("http 1.2", "GET / HTTP/1.2\r\n\r\n");
    parse("long uri", "GET /aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa HTTP/1.1\r\n\r\n");
    parse("many headers", "GET / HTTP/1.1\r\na: 1\r\nb: 1\r\nc: 1\r\nd: 1\r\ne: 1\r\nf: 1\r\ng: 1\r\nh: 1\r\ni: 1\r\n\r\n");
    parse("utf8 in path", "GET /caf\xc3\xa9 HTTP/1.1\r\nHost: h\r\n\r\n");
    parse("dot segments kept", "GET /a/../b HTTP/1.1\r\nHost: h\r\n\r\n");
    // a head split across reads is not scanned twice and finishes at the right byte
    let two = "GET / HTTP/1.1\r\nHost: h\r\n\r\nGET /next";
    var scan = 0;
    var err = puffin::ParseErr.None;
    print("split: ", puffin::detail_find_head_end(two[..20], scan, 8192, err), " scan ", scan, " then ", puffin::detail_find_head_end(two, scan, 8192, err));
    var big = 0;
    var e2 = puffin::ParseErr.None;
    let long = "GET / HTTP/1.1\r\nX: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\r\n";
    print("over limit: ", puffin::detail_find_head_end(long, big, 40, e2), " ", e2);
}
