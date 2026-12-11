// A leaderboard API: players submit a score with a replay, and anyone reads the top of a board. The shape is the common one
// for a game backend: a body that is verified before it counts (here a stand-in that takes a little time, under its own
// route timeout), a path and query on the read side, and the health and readiness endpoints a deployment needs.
struct Submission { player: u8[..32], board: u8[..32] = "default", score: i64, replay: u8[..4096] }
struct Accepted { rank: i64, score: i64 }
struct Entry { player: u8[..32], score: i64 }
struct Board { name: u8[..32], entries: Entry[..50] = [] }
struct BoardName { name: u8[..32] }
struct TopN { limit: i64 = 10 }

fn puffin_json_put(out: u8[>..]&, v: Entry[..50]&) { puffin_json_put_items(out, v[..]); }
fn puffin_json_get(r: puffin::JsonReader&, v: Entry[..50]&) { puffin_json_get_limited(r, v, default<Entry>()); }

struct Row { board: u8[..32], player: u8[..32], score: i64 }
var rows: Row[>..] = [];
// Set by main once the server is listening; `/readyz` answers 503 until then and again while draining.
var ready: bool = false;

struct SubmitIn { body: puffin::Json<Submission> }
struct BoardIn { path: puffin::Path<BoardName>, query: puffin::Query<TopN> }

// Verification stand-in: a real server would replay the recorded input here. It waits, so the route timeout matters.
coro fn submit(input: SubmitIn) -> puffin::Either<puffin::WithStatus<puffin::Json<Accepted>>, puffin::WithStatus<puffin::Text>>
        yield aukio::Waits resume aukio::Event {
    let s = input.body.value;
    let e = aukio::sleep(10);
    if e != aukio::Err.Ok { return puffin::second<puffin::WithStatus<puffin::Json<Accepted>>, puffin::WithStatus<puffin::Text>>(puffin::with_status(503, puffin::text("verification was cancelled\n"))); }
    if s.score < 0 || s.replay.len == 0 {
        return puffin::second<puffin::WithStatus<puffin::Json<Accepted>>, puffin::WithStatus<puffin::Text>>(puffin::with_status(422, puffin::text("the replay does not verify\n")));
    }
    rows.push(Row { board: s.board, player: s.player, score: s.score });
    var rank = 1;
    for i in rows.len { if rows[i].board[..] == s.board[..] && rows[i].score > s.score { rank += 1; } }
    return puffin::first<puffin::WithStatus<puffin::Json<Accepted>>, puffin::WithStatus<puffin::Text>>(puffin::with_status(201, puffin::Json<Accepted> { Accepted { rank, s.score } }));
}

coro fn board(input: BoardIn) -> puffin::Json<Board> yield aukio::Waits resume aukio::Event {
    var b = Board { name: input.path.value.name };
    let limit = if input.query.value.limit < 50 { input.query.value.limit } else { 50 };
    // selection of the best rows, one pass per place
    var taken: bool[>..] = [];
    for i in rows.len { taken.push(false); }
    for place in limit {
        var best = -1;
        for i in rows.len {
            if taken[i] || rows[i].board[..] != b.name[..] { continue; }
            if best < 0 || rows[i].score > rows[best].score { best = i; }
        }
        if best < 0 { break; }
        taken[best] = true;
        b.entries.push(Entry { rows[best].player, rows[best].score });
    }
    return puffin::Json<Board> { b };
}

coro fn health(input: puffin::None) -> puffin::Text yield aukio::Waits resume aukio::Event {
    return puffin::text("ok\n");
}
coro fn readiness(input: puffin::None) -> puffin::WithStatus<puffin::Text> yield aukio::Waits resume aukio::Event {
    return puffin::with_status(if ready { 200 } else { 503 }, puffin::text(if ready { "ready\n" } else { "not ready\n" }));
}

coro fn stopper(drain_ms: i64) yield aukio::Waits resume aukio::Event {
    let s = aukio::select2(aukio::signal { 2 }, aukio::signal { 15 });
    ready = false;
    puffin::shutdown(tasks, layers, drain_ms);
}

struct Layers { id: puffin::RequestId, cors: puffin::Cors }
var layers = Layers { id: puffin::RequestId {}, cors: puffin::Cors { origins: "*", methods: "GET, POST", headers: "content-type", max_age: 600, credentials: false } };

root struct Tasks {
    conns:     aukio::Cell<puffin::conn<Tasks, Layers>>[>..]   = [],
    accept:    aukio::Cell<puffin::accept<Tasks, Layers>>[>..] = [],
    submit:    aukio::Cell<submit>[>..]                        = [],
    board:     aukio::Cell<board>[>..]                         = [],
    health:    aukio::Cell<health>[>..]                        = [],
    readiness: aukio::Cell<readiness>[>..]                     = [],
    stopper:   aukio::Cell<stopper>[>..]                       = [],
}
var tasks: Tasks = Tasks { .. };
