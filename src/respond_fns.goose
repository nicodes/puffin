import src.types;
import src.http;
import src.state;
import src.extypes;
import src.respond;
import src.json;
import src.jsonapi;

// The built-in responses: one overload of `puffin_respond` per type (top-level, like the extractors').

fn puffin_respond(v: puffin::Text&, w: puffin::Writer&) {
    puffin::set_content_type(w, v.ctype);
    puffin::write(w, v.data);
}

fn puffin_respond(v: puffin::Status&, w: puffin::Writer&) { puffin::set_status(w, v.code); }

fn puffin_respond(v: puffin::Redirect&, w: puffin::Writer&) {
    puffin::set_status(w, v.code);
    puffin::add_header(w, "location", v.location[..]);
}

fn puffin_respond<R>(v: puffin::WithStatus<R>&, w: puffin::Writer&) {
    puffin_respond(v.body, w);
    if !w.failed { puffin::set_status(w, v.code); }
}

fn puffin_respond<R>(v: puffin::WithHeader<R>&, w: puffin::Writer&) {
    puffin_respond(v.body, w);
    puffin::add_header(w, v.name[..], v.value[..]);
}

fn puffin_respond<A, B>(v: puffin::Either<A, B>&, w: puffin::Writer&) {
    if v.is_first { puffin_respond(v.first, w); } else { puffin_respond(v.second, w); }
}

// Encodes the JSON in the scratch buffer, then copies it into the write buffer; a body that does not fit is a 500, and no
// outer status can change that.
fn puffin_respond<T>(v: puffin::Json<T>&, w: puffin::Writer&) {
    var scratch: u8[>..] = [];
    puffin_json_put(scratch, v.value);
    puffin::set_content_type(w, "application/json");
    puffin::write(w, scratch[..]);
}
