import src.coro;

// Layout anchors (Aukio plan 3.10, draft 2): one global per non-generic coroutine, written
// `var puffin_anchor_<name>: puffin_<name>[..1] = [];`. A global that holds a frame makes the compiler lay out that frame,
// and everything it calls, before the step that fails when a coroutine calls one declared after it, so neither file
// order here nor import order in an application matters. `test:lint` checks that none is missing.
var puffin_anchor_read_head:     puffin_read_head[..1]     = [];
var puffin_anchor_read_body:     puffin_read_body[..1]     = [];
var puffin_anchor_send_continue: puffin_send_continue[..1] = [];
var puffin_anchor_send:          puffin_send[..1]          = [];
var puffin_anchor_linger:        puffin_linger[..1]        = [];
