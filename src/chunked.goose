import aukio;
import src.types;
import src.http;
import src.state;
namespace puffin;

// Decoding of a chunked request body (RFC 9112 section 7.1), in place and one byte at a time so it can stop at any read
// boundary. Raw bytes sit in a body block from `body_dpos`; decoded bytes are written from `body_len` (never ahead of the
// raw ones), so the decoded body ends up contiguous at the start of the block.
//
// States: 0 chunk size, 1 chunk extension, 2 line feed after the size line, 3 chunk data, 4 carriage return after the data,
// 5 line feed after the data, 6 start of a trailer line, 7 inside a trailer line, 8 line feed of a trailer line, 9 line
// feed that ends the trailer, 10 done.

let CHUNK_MORE:      i64 = 0;
let CHUNK_DONE:      i64 = 1;
let CHUNK_BAD:       i64 = 2;
let CHUNK_TOO_LARGE: i64 = 3;

// Decodes what is available, `raw_end` being the end of the raw bytes in `blk`. Returns `CHUNK_MORE` when it needs more
// bytes, `CHUNK_DONE` at the end of the body (`body_dpos` is then the first byte after it), or an error.
fn detail_dechunk(si: i64, blk: u8[:], raw_end: i64) -> i64 {
    let s .= detail_slots[si];
    var d = s.body_dpos;
    var w = s.body_len;
    var st = s.chunk_state;
    var result = CHUNK_MORE;
    while d < raw_end && result == CHUNK_MORE {
        let c = blk[d];
        if st == 0 {
            let h = detail_hex(c);
            if h >= 0 {
                if s.chunk_size_digits >= 10 { result = CHUNK_BAD; } else {
                    s.chunk_left = s.chunk_left * 16 + h;
                    s.chunk_size_digits += 1;
                    s.chunk_line += 1;
                    d += 1;
                }
            } else if c == ';' && s.chunk_size_digits > 0 { st = 1; d += 1; }
            else if c == '\r' && s.chunk_size_digits > 0 { st = 2; d += 1; }
            else { result = CHUNK_BAD; }
        } else if st == 1 {
            s.chunk_line += 1;
            if s.chunk_line > 256 { result = CHUNK_BAD; }
            else if c == '\r' { st = 2; d += 1; }
            else if c == '\n' || c < 32 && c != '\t' { result = CHUNK_BAD; }
            else { d += 1; }
        } else if st == 2 {
            if c != '\n' { result = CHUNK_BAD; } else {
                d += 1;
                s.chunk_line = 0;
                s.chunk_size_digits = 0;
                if s.chunk_left == 0 { st = 6; } else { st = 3; }
            }
        } else if st == 3 {
            var n = raw_end - d;
            if n > s.chunk_left { n = s.chunk_left; }
            if w + n > detail_cfg.body_capacity { result = CHUNK_TOO_LARGE; }
            else {
                aukio::copy_bytes(blk[w..w + n], blk[d..d + n]);
                w += n;
                d += n;
                s.chunk_left -= n;
                if s.chunk_left == 0 { st = 4; }
            }
        } else if st == 4 {
            if c != '\r' { result = CHUNK_BAD; } else { st = 5; d += 1; }
        } else if st == 5 {
            if c != '\n' { result = CHUNK_BAD; } else { st = 0; d += 1; s.chunk_line = 0; }
        } else if st == 6 {
            if c == '\r' { st = 9; d += 1; }
            else { st = 7; }
        } else if st == 7 {
            s.chunk_trailer += 1;
            if s.chunk_trailer > 8192 { result = CHUNK_BAD; }
            else if c == '\r' { st = 8; d += 1; }
            else if c == '\n' { result = CHUNK_BAD; }
            else { d += 1; }
        } else if st == 8 {
            if c != '\n' { result = CHUNK_BAD; } else { st = 6; d += 1; }
        } else if st == 9 {
            if c != '\n' { result = CHUNK_BAD; } else { st = 10; d += 1; result = CHUNK_DONE; }
        } else {
            result = CHUNK_DONE;
        }
    }
    s.body_dpos = d;
    s.body_len = w;
    s.chunk_state = st;
    return result;
}
