import aukio from "github.com/nicodes/aukio@v0.5.0";
import puffin from "../..";
import platform.aukio;
enum Sort { Asc, Desc }
fn puffin_json_put(out: u8[>..]&, v: Sort&) { puffin_json_enum_put(out, v); }
fn puffin_json_get(r: puffin::JsonReader&, v: Sort&) { puffin_json_enum_get(r, v); }
struct Item { id: i64, name: u8[..32], tags: i64[4], ok: bool = true, sort: Sort = Sort.Asc, score: f64 = 0.5 }
struct Wrap { item: Item, list: Item[..4], note: u8[..16] = "" }
fn main() {
    var w = Wrap { item: Item { id: 7, name: "ada \"q\"", tags: [1, 2, 3, 4], ok: true, sort: Sort.Desc, score: 1.5 }, list: [], note: "" };
    w.list.push(Item { id: 1, name: "x", tags: [0, 0, 0, 0], ok: false, sort: Sort.Asc, score: 2.0 });
    var out: u8[>..] = [];
    puffin::json_encode(out, w);
    print(out[..]);
    var back = default<Wrap>();
    let ok = puffin::json_decode(out[..], back);
    print(ok, " ", back.item.name[..], " ", back.list.len, " ", back.item.sort);
    var bad = default<Item>();
    print(puffin::json_decode("{\"id\": 1}", bad), puffin::json_decode("{\"id\": 1, \"name\":\"é\\u00e9\", \"tags\":[1,2,3,4], \"extra\":{\"a\":[1,2]}}", bad), puffin::json_decode("{\"id\": 01}", bad), puffin::json_decode("{\"id\": 1} x", bad));
    print(bad.name.len);
}
fn puffin_json_put(out: u8[>..]&, v: Item[..4]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: Item[..4]&) { puffin_json_get_limited(r, v, default<Item>()); }
