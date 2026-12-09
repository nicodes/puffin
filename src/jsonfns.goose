import src.types;
import src.jsonapi;
import src.json;
namespace puffin;

// Decodes `text` into `value`: false for anything that is not valid JSON of that shape, or has text after the value.
fn json_decode<T>(text: const u8[:], value: T&) -> bool {
    var r = JsonReader { text };
    puffin_json_get(r, value);
    puffin_json_ws(r);
    return !r.err && r.pos == r.text.len;
}

// Encodes `value` into `out`.
fn json_encode<T>(out: u8[>..]&, value: T&) { puffin_json_put(out, value); }
