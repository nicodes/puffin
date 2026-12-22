"""Generate Puffin's public page sources from templates, the repository's examples and its Goose source.

Run by docs-src/build.py.

Templates in `src/*.in.html` become `pages/*.html`, and the repository's examples are copied into `downloads/`, so the pages
and the repository cannot differ. Directives:
  {{file:NAME}}     a downloadable program from downloads/ as a copyable listing
  {{output:NAME}}   the recorded output tests/expected/NAME.out of the checkout, as a terminal figure
  {{style}}         the site-local styles from src/local.css
  {{api-index}}     a linked index of every public symbol
  {{api}}           the API reference, generated from the checkout's Goose sources
  {{bench-meta}}    the measurement conditions of the newest benchmarks/results/*.json of the checkout
  {{bench-table}}   the HTTP workload rows of that file (median) for every server

The API reference lists every public declaration of the package: the `namespace puffin` items and the `puffin_testing` helpers,
plus the `puffin::conn` and `puffin::accept` coroutines. A declaration whose name starts with `detail_` is private, and so is every `puffin_*` function (the overloads that implement extractors, responses, hooks and JSON). The description is the `//` comment directly
above the declaration; the build fails when a public declaration has none, and when a page names a `puffin::` or
`puffin_testing::` symbol that does not exist.
"""

import json
import re
import shutil
import statistics
import sys
from html import escape
from pathlib import Path

HERE = Path(__file__).resolve().parent
SOURCE_URL = "https://github.com/nicodes/puffin/blob/main/"

# (slug, title, files, lead). Each group becomes one section of the reference.
GROUPS = [
    ("server", "Running a server", ["src/server.goose", "src/types.goose"],
     "Set up the routes and limits, serve, shut down gracefully and read counters. The server types live in the <code>puffin</code> namespace."),
    ("routes", "Routes", ["src/route.goose", "src/check.goose"],
     "Build the route table: a method, a pattern with <code>{name}</code> and <code>{*rest}</code> segments, and the task-table field that handles it."),
    ("requests", "Requests", ["src/http.goose", "src/extypes.goose"],
     "What a handler or a layer can read from a request, and the extractor types a handler's <code>input</code> struct is made of."),
    ("responses", "Responses", ["src/respond.goose"],
     "What a handler returns, and the functions a layer uses to shape a response."),
    ("json", "JSON", ["src/jsonapi.goose", "src/jsonfns.goose", "src/json.goose"],
     "Encode and decode JSON for any struct, enum, limited array or number, with no per-type code."),
    ("layers", "Layers", ["src/hooks.goose"],
     "Hooks that run around every request: request ids, an access log and cross-origin resource sharing."),
    ("tasks", "Connection and accept tasks", ["src/conn.goose"],
     "The two coroutines every application puts in its task table, with the layers type the server was given."),
    ("testing", "Testing on the simulation backend", ["src/testing.goose"],
     "Drive whole connections through the real server on Aukio's simulation backend, with a virtual clock and seeded faults. These live in the <code>puffin_testing</code> namespace because Goose has no nested namespaces."),
]

ITEM = re.compile(r"^(coro fn|fn|root struct|struct|enum|let|var) ([A-Za-z_][A-Za-z0-9_]*(?:::[A-Za-z_][A-Za-z0-9_]*)?)")
SKIP_PRIVATE = re.compile(r"^(detail_|Slot$|puffin_|puffin::detail_)")
EXAMPLES = ("hello", "json_api", "auth", "timeouts", "shutdown", "leaderboard")


def code_spans(text):
    return re.sub(r"`([^`]+)`", lambda m: f"<code>{escape(m.group(1))}</code>", escape(text, quote=False))


def namespace_of(text):
    match = re.search(r"^namespace ([A-Za-z_][A-Za-z0-9_]*);", text, re.MULTILINE)
    return match.group(1) if match else None


def top_level_items(text):
    """Yield (comment lines, line number, kind, name, block lines) for every top-level declaration."""
    lines = text.split("\n")
    comments = []
    index = 0
    while index < len(lines):
        line = lines[index]
        if line.startswith("//"):
            comments.append(line[2:].strip())
            index += 1
            continue
        match = ITEM.match(line)
        if not match:
            comments = []
            index += 1
            continue
        start, end, depth, seen = index, index, 0, False
        while end < len(lines):
            depth += lines[end].count("{") - lines[end].count("}")
            seen = seen or "{" in lines[end]
            if (seen and depth == 0) or (not seen and lines[end].rstrip().endswith(";")):
                break
            end += 1
        yield comments, start + 1, match.group(1), match.group(2), lines[start:end + 1]
        comments = []
        index = end + 1


def signature(kind, block):
    text = "\n".join(block)
    if kind in ("fn", "coro fn"):
        depth, seen = 0, False
        for position, char in enumerate(text):
            if char == "(":
                depth, seen = depth + 1, True
            elif char == ")":
                depth -= 1
            elif char == "{" and seen and depth == 0:
                return re.sub(r"\s+", " ", text[:position]).strip()
        raise ValueError("no function body in " + block[0])
    if kind in ("let", "var"):
        return re.sub(r"\s+", " ", text).strip()
    return text


def build_api(checkout):
    html, rows, names, used = [], [], set(), set()
    for slug, title, files, lead in GROUPS:
        section = [f'<section><h2 id="api-{slug}">{escape(title)}</h2>', f"<p>{lead}</p>"]
        for relative in files:
            text = (checkout / relative).read_text(encoding="utf-8")
            space = namespace_of(text)
            for comments, line, kind, name, block in top_level_items(text):
                if SKIP_PRIVATE.match(name):
                    continue
                if not comments:
                    raise ValueError(f"Describe {name} with a // comment above it ({relative}:{line})")
                qualified = f"{space}::{name}" if space else name
                names.add(qualified)
                identifier = "api-" + qualified.replace("::", "-").lower()
                if identifier in used:
                    identifier += "-" + kind.replace(" ", "-")
                label = qualified
                used.add(identifier)
                rows.append((slug, identifier, label, kind))
                section.append(
                    f'<div class="api-entry" id="{identifier}">'
                    f'<div class="api-head"><span class="api-kind">{escape(kind)}</span> <a href="#{identifier}">{escape(label)}</a>'
                    f'<a class="api-source" href="{SOURCE_URL}{relative}#L{line}">{relative}:{line}</a></div>'
                    f'<pre tabindex="0"><code>{escape(signature(kind, block))}</code></pre>'
                    f"<p>{code_spans(' '.join(comments))}</p></div>"
                )
        section.append("</section>")
        html.append("\n".join(section))
    return "\n".join(html), rows, names


def listing(name, body):
    return (
        f'<div class="listing"><div class="listing-bar"><strong><span class="file-icon" aria-hidden="true"></span>{escape(name)}</strong>'
        f'<button type="button" class="copy" data-copy aria-label="Copy {escape(name)}" hidden></button></div>'
        f'<pre tabindex="0"><code>{escape(body.rstrip())}</code></pre></div>'
    )


def figure(command, output):
    return (
        f'<figure class="output"><figcaption class="command-bar"><span class="terminal-prompt" aria-hidden="true">$</span>'
        f'<code>{escape(command)}</code><button type="button" class="copy" data-copy aria-label="Copy command" hidden></button></figcaption>'
        f"<pre>{escape(output.rstrip())}</pre></figure>"
    )


def check_names(template, names):
    """Fail when a page names a Puffin symbol that the source no longer has."""
    prose = re.sub(r"<pre.*?</pre>|\{\{[^}]*\}\}", "", template, flags=re.DOTALL)
    known = {n.split("::")[-1] for n in names}
    for match in re.finditer(r"\bpuffin(?:_testing)?::([A-Za-z_][A-Za-z0-9_]*)", prose):
        if match.group(1) not in known:
            raise ValueError(f"A page names {match.group(0)}, which is not in the source")


def newest_results(checkout):
    files = sorted((checkout / "benchmarks" / "results").glob("*.json"))
    if not files:
        raise ValueError("benchmarks/results has no results file")
    return files[-1], json.loads(files[-1].read_text(encoding="utf-8"))


def median(values):
    return statistics.median(values)


def bench_meta(checkout):
    path, data = newest_results(checkout)
    release = path.stem.split("-v", 1)[1]
    rows = [("Date", data["date"]), ("Measured release", f"Puffin v{release} (commit {data['commit'][:10]})"),
            ("Machine", data["machine"]), ("Operating system", f"{data['os']} (kernel {data['kernel']})"),
            ("Pinning", f"<code>{escape(data['pinning'])}</code>"),
            ("Compilers", escape("; ".join(v for v in data["compilers"].values() if v))),
            ("Build flags", escape("; ".join(data["build_flags"].values()))),
            ("Reference", escape("; ".join(f"{k} {v}" for k, v in data["reference"].items())))]
    body = "".join(f"<tr><th scope=\"row\">{escape(k)}</th><td>{v if k == 'Pinning' else escape(v) if k not in ('Compilers', 'Reference', 'Build flags') else v}</td></tr>" for k, v in rows)
    return f'<div class="table-scroll"><table><tbody>{body}</tbody></table></div><p>Source file: <code>benchmarks/results/{escape(path.name)}</code>.</p>'


def bench_table(checkout):
    _path, data = newest_results(checkout)
    report = data["benchmarks"]["http"]["baseline"]
    names = [n for n in ("puffin-base", "puffin", "axum") if any(n in rows for rows in report.values())]
    titles = {"puffin-base": "Puffin v0.2.0", "puffin": "Puffin (this release)", "axum": "axum"}
    head = "".join(f"<th>{titles[n]} req/s</th><th>p99 us</th><th>CPU us/req</th>" for n in names)
    lines = []
    for work, rows in report.items():
        cells = []
        for n in names:
            r = rows.get(n)
            cells.append("<td>" + (f"{median(r['rps']):,.0f}</td><td>{median(r['p99']):,.0f}</td><td>{median(r['cpu']):.1f}" if r and r["rps"] and median(r["rps"]) else "n/a</td><td></td><td>") + "</td>")
        pf, ax = rows.get("puffin"), rows.get("axum")
        lines.append(f"<tr><td>{escape(work)}</td>{''.join(cells)}</tr>")
    return (f'<div class="table-scroll"><table><thead><tr><th>Workload</th>{head}</tr></thead><tbody>{"".join(lines)}</tbody></table></div>')


def copy_downloads(checkout):
    target = HERE / "downloads"
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir()
    for example in EXAMPLES:
        for name in ("main", "tasks"):
            shutil.copyfile(checkout / "examples" / example / f"{name}.goose", target / f"{example}-{name}.goose")
    shutil.copyfile(checkout / "tools" / "gen_platform.goose", target / "gen_platform.goose")


def expand(template, checkout, api):
    api_html, rows, names = api
    check_names(template, names)
    template = re.sub(r"\{\{file:([A-Za-z_.-]+)\}\}",
                      lambda m: listing(m.group(1), (HERE / "downloads" / m.group(1)).read_text(encoding="utf-8")), template)
    template = re.sub(r"\{\{output:([a-z]+):([^}]+)\}\}",
                      lambda m: figure(m.group(2), (checkout / "tests" / "expected" / f"{m.group(1)}.out").read_text(encoding="utf-8")),
                      template)
    index = []
    for slug, title, *_ in GROUPS:
        links = ", ".join(f'<a href="#{i}"><code>{escape(label)}</code></a>' for group, i, label, _kind in rows if group == slug)
        index.append(f'<div><dt><a href="#api-{slug}">{escape(title)}</a></dt><dd>{links}</dd></div>')
    template = template.replace("{{api-index}}", '<dl class="api-map">' + "".join(index) + "</dl>")
    css = (HERE / "src" / "local.css").read_text(encoding="utf-8").strip()
    template = template.replace("{{style}}", f"<style>\n{css}\n</style>")
    if "{{bench-meta}}" in template:
        template = template.replace("{{bench-meta}}", bench_meta(checkout)).replace("{{bench-table}}", bench_table(checkout))
    return template.replace("{{api}}", api_html)


def main():
    checkout = Path(sys.argv[1]).resolve(strict=True)
    copy_downloads(checkout)
    api = build_api(checkout)
    for source in sorted((HERE / "src").glob("*.in.html")):
        target = HERE / "pages" / source.name.replace(".in.html", ".html")
        target.write_text(expand(source.read_text(encoding="utf-8"), checkout, api), encoding="utf-8")
        print(f"Wrote {target.name}")


if __name__ == "__main__":
    main()
