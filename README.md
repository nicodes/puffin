<!-- Generated from private documentation source. Do not edit directly. Source SHA256: 044e0e274a3e336acdc7b56966e35d3ce5aa4cb8bdd7cf5464b5d370ec866457 -->

# Puffin

Puffin is an HTTP/1.1 server framework for Goose, built on [Aukio](https://github.com/nicodes/aukio). A handler is a coroutine whose `input` struct says what it reads from the request, and whose return type is the response.

Puffin is early and the API will change. It serves HTTP/1.1 on Linux and macOS (Aukio's TCP does not run on Windows yet), with no TLS and no HTTP/2: run it behind a proxy that terminates TLS.

[Documentation](https://nicodes.github.io/puffin/)

## What it does

- Routes with `{name}` and `{*rest}` segments, `405` with `Allow`, a fallback handler, and a check of the whole table at startup.
- Extractors for path, query, form, headers, bearer token, raw body and JSON; a bad request is answered before the handler runs.
- Text, JSON, status, redirect and `Either` responses; JSON for any struct, enum or limited array with no per-type code.
- A strict parser that closes request-smuggling vectors, keep-alive, pipelining, chunked bodies and `Expect: 100-continue`.
- Per-request and per-route timeouts with a grace period, slow-client timeouts, graceful shutdown with a drain deadline, and bounded memory.
- Request ids, an access log and CORS as layers, and your own layers.
- Tests on Aukio's simulation backend, with a virtual clock and seeded faults.

## Requirements

Coroutines exist only on Goose `main`, so Puffin builds the Goose commit named in `goose.pin` from source.

- [Mise](https://mise.jdx.dev/), Git and Python 3.
- A system C compiler for native builds: clang or gcc on Linux and macOS.
- On Linux, the SDL development packages (X11 or Wayland headers) that the Goose build needs.

## Try it

```sh
git clone https://github.com/nicodes/puffin.git
cd puffin
mise run setup
mise exec -- goose run examples/hello/main.goose
```

```sh
curl -si 'localhost:8080/?who=ada'
```

```text
HTTP/1.1 200 OK
content-type: application/json
content-length: 25

{"greeting":"hello, ada"}
```

`mise run setup` installs CMake, Ninja and Python from the lockfile, builds the pinned Goose compiler into `.artifacts/goose-build`, and writes the git-ignored `platform/aukio.goose` next to each example and test.

## Use it

Import Puffin and Aukio by tag, and generate Aukio's platform file for your program.

```goose
import aukio from "github.com/nicodes/aukio@v0.2.2";
import puffin from "github.com/nicodes/puffin@v0.1.0";
import platform.aukio;
import tasks;
```

A handler and its route:

```goose
struct Greeting { who: u8[..32] = "world" }
struct Greeted { greeting: u8[..64] }
struct HelloIn { query: puffin::Query<Greeting> }

coro fn hello(input: HelloIn) -> puffin::Json<Greeted> yield aukio::Waits resume aukio::Event {
    var g = Greeted { greeting: "hello, " };
    g.greeting.append(input.query.value.who[..]);
    return puffin::Json<Greeted> { g };
}

// in main, after declaring the task table with a field for hello:
let routes = [puffin::get("/", "hello")];
puffin::serve(tasks, layers, routes[..], puffin::Config { port: 8080 });
aukio::run(tasks);
```

The documentation has the guides for routing, extractors, JSON, layers, timeouts, shutdown, testing and a leaderboard-shaped API, the API reference, and every command.

## Check

```sh
mise run test
```

Runs the formatting and type checks, the parser, router and JSON units, whole connections on the simulation backend, the security tests, and the examples over real loopback sockets. `mise run build` builds the examples natively and needs a C compiler.
