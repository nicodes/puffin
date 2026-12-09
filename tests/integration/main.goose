// The integration test drives examples/leaderboard over real sockets from tools/run_tests.py; this program only checks that
// the server's package imports cleanly in a separate consumer.
import aukio from "github.com/nicodes/aukio@v0.4.0";
import puffin from "../..";
import platform.aukio;
fn main() { print("consumer ok ", puffin::Method.Get); }
