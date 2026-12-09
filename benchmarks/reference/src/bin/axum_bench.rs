// An axum server with the routes of benchmarks/server (Puffin), on Tokio's current-thread runtime like one Aukio task table:
// plaintext, a small JSON route with a query, a 16-item JSON page, a two-parameter path, a three-field query, a body
// upload that reports its length, and 64 literal routes with a parameter.
use axum::{body::Bytes, extract::{Path, Query}, routing::{get, post}, Json, Router};
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
struct Greeting { who: Option<String> }
#[derive(Serialize)]
struct Greeted { greeting: String }
#[derive(Serialize)]
struct Item { id: i64, name: String, ok: bool }
#[derive(Serialize)]
struct Page { items: Vec<Item> }
#[derive(Deserialize)]
struct Ids { id: i64, post: i64 }
#[derive(Serialize)]
struct UserOut { id: i64, post: i64 }
#[derive(Deserialize)]
struct Search { q: Option<String>, page: Option<i64>, limit: Option<i64> }
#[derive(Serialize)]
struct SearchOut { q: String, page: i64, limit: i64 }
#[derive(Serialize)]
struct Len { len: i64 }
#[derive(Serialize)]
struct One { id: i64 }

async fn health() -> &'static str { "ok" }
async fn hello(Query(q): Query<Greeting>) -> Json<Greeted> {
    Json(Greeted { greeting: format!("hello, {}", q.who.unwrap_or_else(|| "world".to_string())) })
}
async fn page() -> Json<Page> {
    Json(Page { items: (0..16).map(|i| Item { id: i, name: format!("item number {i}"), ok: i % 2 == 0 }).collect() })
}
async fn user(Path(p): Path<Ids>) -> Json<UserOut> { Json(UserOut { id: p.id, post: p.post }) }
async fn search(Query(q): Query<Search>) -> Json<SearchOut> {
    Json(SearchOut { q: q.q.unwrap_or_default(), page: q.page.unwrap_or(1), limit: q.limit.unwrap_or(20) })
}
async fn upload(body: Bytes) -> Json<Len> { Json(Len { len: body.len() as i64 }) }
async fn item(Path(id): Path<i64>) -> Json<One> { Json(One { id }) }
// A response body of `kb` KiB (the write path with a large body).
async fn blob(Path(kb): Path<usize>) -> Bytes { Bytes::from(vec![b'x'; kb * 1024]) }

fn main() {
    let port: u16 = std::env::args().nth(1).and_then(|p| p.parse().ok()).unwrap_or(8080);
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
    runtime.block_on(async {
        let mut app = Router::new()
            .route("/healthz", get(health))
            .route("/hello", get(hello))
            .route("/page", get(page))
            .route("/users/{id}/posts/{post}", get(user))
            .route("/search", get(search))
            .route("/upload", post(upload))
            .route("/blob/{kb}", get(blob));
        for n in 0..500 {
            app = app.route(&format!("/many/s{n}/{{id}}"), get(item));
        }
        for n in 0..64 {
            app = app.route(&format!("/api/v1/resource{n}/{{id}}"), get(item));
        }
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", port)).await.unwrap();
        axum::serve(listener, app).await.unwrap();
    });
}
