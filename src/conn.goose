import aukio;
import src.types;
import src.http;
import src.route;
import src.state;
import src.respond;
import src.serve_fns;
import src.coro;
import src.server;

// The connection coroutine, one per accepted stream, generic over the application's task table and its layers. It runs
// the request loop (head, routing, body, extraction, handler, response) and delegates every wait to the small
// non-generic coroutines in coro.goose and every decision to the plain functions in serve_fns.goose, so its frame is the
// same size for any number of handlers.
coro fn puffin::conn<TT, LL>(tasks: TT&, layers: LL&, si: i64) yield aukio::Waits resume aukio::Event {
    let s .= puffin::detail_slots[si];
    loop {
        let rc = puffin::detail_read_head(si);
        if rc != HEAD_OK {
            if rc == HEAD_SLOW {
                puffin::detail_text_response(layers, si, 408, "", true);
                puffin::detail_send(si);
            } else if rc == HEAD_BAD {
                puffin::detail_text_response(layers, si, s.status, "", true);
                puffin::detail_send(si);
            }
            break;
        }
        var step = puffin::detail_route_step(layers, si);
        if step == puffin::STEP_BODY {
            let has_body = s.req.chunked || s.req.content_length > 0;
            if has_body {
                var go_on = true;
                if !s.req.chunked && s.req.content_length > puffin::detail_cfg.body_capacity {
                    // refused before the client sends the body, and before any 100 Continue
                    s.unread_body = true;
                    puffin::detail_text_response(layers, si, 413, "", true);
                    step = puffin::STEP_SEND;
                    go_on = false;
                }
                if go_on && s.req.expect_continue {
                    let ok = puffin::detail_send_continue(si);
                    if !ok { break; }
                }
                if go_on {
                    let b = puffin::detail_read_body(si);
                    if b == BODY_CLOSED { break; }
                    if b == BODY_SLOW {
                        puffin::detail_text_response(layers, si, 408, "", true);
                        puffin::detail_send(si);
                        break;
                    }
                    if b == BODY_BAD {
                        s.unread_body = true;
                        puffin::detail_text_response(layers, si, s.status, "", true);
                        step = puffin::STEP_SEND;
                    } else {
                        step = puffin::STEP_BODY;
                    }
                }
            }
        }
        if step == puffin::STEP_BODY {
            step = puffin::detail_spawn_step(tasks, layers, si);
            if step == puffin::STEP_BODY {
                // Most handlers finish in their first resume. Yield once, behind the handler in the run queue, and look: a
                // finished handler needs no join and no timeout timer.
                let y = aukio::yield_now();
                if y == aukio::Err.Ok && aukio::token_done(s.h_token) {
                    puffin::detail_finish_step(tasks, layers, si);
                } else if y != aukio::Err.Ok {
                    puffin::detail_stop_route(tasks, si, 0);
                    puffin::detail_text_response(layers, si, 500, "the handler was stopped", true);
                } else {
                    let ms = puffin::detail_request_timeout(si);
                    let t = aukio::timeout(ms, aukio::join_token { s.h_token });
                    if !t.finished {
                        puffin::detail_timeout_step(tasks, layers, si);
                    } else if result(t.child) != aukio::Err.Ok {
                        // the handler was killed, or this task was stopped meanwhile
                        puffin::detail_stop_route(tasks, si, 0);
                        puffin::detail_text_response(layers, si, 500, "the handler was stopped", true);
                    } else {
                        puffin::detail_finish_step(tasks, layers, si);
                    }
                }
            }
        }
        let sent = puffin::detail_send(si);
        if !sent { break; }
        let close = s.close;
        let unread = s.unread_body;
        puffin::detail_request_done(si);
        if close {
            if unread { puffin::detail_linger(si); }
            break;
        }
    }
    s.has_task = false;
    puffin::detail_slot_release(si);
}

// The accept loop: takes connections while there is room, hands each to a `puffin::conn`, and, once `shutdown` stops it,
// waits for the open connections to drain (stopping what remains at the deadline).
coro fn puffin::accept<TT, LL>(tasks: TT&, layers: LL&) yield aukio::Waits resume aukio::Event {
    loop {
        if puffin::detail_draining { break; }
        if puffin::detail_open >= puffin::detail_cfg.max_conns {
            let e = aukio::notified(puffin::detail_freed);
            if e != aukio::Err.Ok { break; }
            continue;
        }
        let a = aukio::accept(puffin::detail_listener);
        if a.err == aukio::Err.Again { continue; }
        if a.err == aukio::Err.TooManyFiles { aukio::sleep(50); continue; }
        if a.err != aukio::Err.Ok { break; }
        puffin::detail_attach(tasks, layers, a.stream);
    }
    if puffin::detail_has_listener {
        var l = puffin::detail_listener;
        aukio::close_listener(l);
        puffin::detail_has_listener = false;
    }
    puffin::detail_acc_live = false;
    while puffin::detail_open > 0 {
        if aukio::now() >= puffin::detail_drain_deadline && puffin::detail_drain_deadline > 0 {
            puffin::detail_force_close(tasks, layers);
            break;
        }
        aukio::sleep(10);
    }
}
