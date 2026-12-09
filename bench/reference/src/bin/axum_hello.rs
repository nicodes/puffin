// An axum server with the same two routes as examples/hello, on one thread like a single Aukio task table.
use axum::{extract::Query, routing::get, Json, Router};
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
struct Greeting {
    who: Option<String>,
}

#[derive(Serialize)]
struct Greeted {
    greeting: String,
}

async fn health() -> &'static str {
    "ok"
}

async fn hello(Query(q): Query<Greeting>) -> Json<Greeted> {
    Json(Greeted { greeting: format!("hello, {}", q.who.unwrap_or_else(|| "world".to_string())) })
}

fn main() {
    let port: u16 = std::env::args().nth(1).and_then(|p| p.parse().ok()).unwrap_or(8080);
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
    runtime.block_on(async {
        let app = Router::new().route("/healthz", get(health)).route("/", get(hello));
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", port)).await.unwrap();
        axum::serve(listener, app).await.unwrap();
    });
}
