# Introduction

Comb (`libcomb`) is an embedded engine for Obsidian-style linked markdown
notes, exposed through MCP. Think of it as SQLite for a notes graph: there is
no server to run, no account and no network. You link it into your process,
point it at a store, and a model can read, write and traverse the notes.

![Architecture: one core, many wrappers](img/diagrams/architecture.png)

The whole engine sits behind one function: a JSON-RPC message goes in and a
JSON-RPC response comes out. Everything in this guide is a way of reaching
that function from somewhere.

## What a model can do with it

Comb gives a model eleven tools over a folder of notes. Nine of them read:

- find its way around (`browse`, `search`, `search_meta`, `recent_changes`)
- read a note, a section of one, or a whole folder (`get_note`, `get_outline`,
  `get_notes`)
- follow the graph (`backlinks`, `link_report`)

Two of them write: `write_note` and `delete_note`. Open the store read-only
and those two disappear.

The read tools are built so a model can find what it needs without loading
every note: an outline before a body, one section in place of a whole note,
titles and paths before text. [Tools](reference/tools.md) lists each one.

## A small example

In Python, with a folder of notes at `/path/to/notes`:

```python
import comb

with comb.open({"backend": "disk", "root": "/path/to/notes"}) as store:
    result = store.call_tool("backlinks", {"path": "maths/eigenvalues"})
    print(result["structuredContent"]["results"])
```

```text
[{'path': 'projects/renderer.md', 'title': 'renderer'}]
```

The other wrappers look the same: open a store, call a tool, close it.

## How this book is laid out

- **Concepts** explains the few ideas everything else leans on.
- **Install** covers the ways to get the library onto a machine.
- **Wrappers** has one page per language: install, open a store, make a call.
- **Interfaces** covers the ready-made transports, stdio and HTTP.
- **Examples** walks through the programs in `examples/`, one per language.
- **Reference** is the detail: the C API, the tools, the note format.

## Where to start

- **Use it with Claude now.** Run the ready-made server against a folder of
  notes and add it to Claude Code or Claude Desktop: [stdio](interfaces/stdio.md).
- **Embed it in a program.** Read [Concepts](concepts/README.md), which is
  four short pages, then pick your language under
  [Wrappers](wrappers/README.md).
- **Put it on a phone.** Go to [Swift (iOS)](wrappers/swift-ios.md) or
  [Kotlin (Android)](wrappers/kotlin-android.md).
