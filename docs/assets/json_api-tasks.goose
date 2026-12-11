// A JSON API over an in-memory list of notes: create, read, list with a filter, delete. Errors from malformed input (a bad
// id, bad JSON, a missing field) are answered by Puffin with the right status before a handler runs.
struct Note { id: i64, title: u8[..64], done: bool = false }
struct NewNote { title: u8[..64], done: bool = false }
struct NoteList { items: Note[..50] = [], total: i64 = 0 }
struct NoteId { id: i64 }
struct Filter { done: bool = false, only_done: bool = false, limit: i64 = 20 }

fn puffin_json_put(out: u8[>..]&, v: Note[..50]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: Note[..50]&) { puffin_json_get_limited(r, v, default<Note>()); }

var notes:   Note[>..] = [];
var next_id: i64       = 1;

struct CreateIn { body: puffin::Json<NewNote> }
struct OneIn { path: puffin::Path<NoteId> }
struct ListIn { query: puffin::Query<Filter> }

coro fn create(input: CreateIn) -> puffin::WithStatus<puffin::Json<Note>> yield aukio::Waits resume aukio::Event {
    let n = Note { id: next_id, title: input.body.value.title, done: input.body.value.done };
    next_id += 1;
    notes.push(n);
    return puffin::with_status(201, puffin::Json<Note> { n });
}

coro fn get(input: OneIn) -> puffin::Either<puffin::Json<Note>, puffin::Status> yield aukio::Waits resume aukio::Event {
    for i in notes.len {
        if notes[i].id == input.path.value.id { return puffin::first<puffin::Json<Note>, puffin::Status>(puffin::Json<Note> { notes[i] }); }
    }
    return puffin::second<puffin::Json<Note>, puffin::Status>(puffin::status(404));
}

coro fn list(input: ListIn) -> puffin::Json<NoteList> yield aukio::Waits resume aukio::Event {
    var l = NoteList {};
    let f = input.query.value;
    for i in notes.len {
        if f.only_done && notes[i].done != f.done { continue; }
        l.total += 1;
        if l.items.len < f.limit && l.items.len < 50 { l.items.push(notes[i]); }
    }
    return puffin::Json<NoteList> { l };
}

coro fn remove(input: OneIn) -> puffin::Status yield aukio::Waits resume aukio::Event {
    for i in notes.len {
        if notes[i].id == input.path.value.id {
            // a removed note keeps its slot but gets an id nobody can ask for
            notes[i].id = -1;
            return puffin::status(204);
        }
    }
    return puffin::status(404);
}

root struct Tasks {
    conns:  aukio::Cell<puffin::conn<Tasks, Layers>>[>..]   = [],
    accept: aukio::Cell<puffin::accept<Tasks, Layers>>[>..] = [],
    create: aukio::Cell<create>[>..]                        = [],
    get:    aukio::Cell<get>[>..]                           = [],
    list:   aukio::Cell<list>[>..]                          = [],
    remove: aukio::Cell<remove>[>..]                        = [],
}
struct Layers { id: puffin::RequestId, log: puffin::AccessLog }
var tasks: Tasks = Tasks { .. };
var layers = Layers { id: puffin::RequestId {}, log: puffin::AccessLog {} };
