# MCP in One Function

The Model Context Protocol (MCP) is how a model is told what tools exist and
how it calls them. Comb speaks MCP, and it does so through a single function:

```text
handle(message) -> response, or nothing
```

One JSON-RPC message goes in. One JSON-RPC response comes out. Every wrapper
has this function, and every transport is a loop around it.

## Messages

A request has an `id`, and the response carries the same `id` back:

```json
{"jsonrpc": "2.0", "id": 1, "method": "ping"}
```

```json
{"jsonrpc": "2.0", "id": 1, "result": {}}
```

A **notification** is a message with no `id`. It expects no answer, so
`handle` returns nothing: `None` in Python, `null` in JavaScript, and so on.
A transport sends nothing back for it.

Comb answers five methods:

| Method | What it does |
|---|---|
| `initialize` | Agrees a protocol version and says the server offers tools |
| `notifications/initialized` | Nothing. It is a notification |
| `ping` | Returns an empty result |
| `tools/list` | Returns every tool: name, description, input schema |
| `tools/call` | Runs one tool and returns its result |

Comb remembers nothing between messages except the notes themselves. A
program that only wants to call tools can skip `initialize` and do so.

## Calling a tool

```json
{"jsonrpc": "2.0", "id": 2, "method": "tools/call",
 "params": {"name": "backlinks", "arguments": {"path": "maths/eigenvalues"}}}
```

The result holds the same value twice: as JSON under `structuredContent` for
programs, and as text under `content` for models.

```json
{"jsonrpc": "2.0", "id": 2, "result": {
  "content": [{"type": "text", "text": "{\"path\":\"maths/eigenvalues.md\", ...}"}],
  "structuredContent": {
    "path": "maths/eigenvalues.md", "count": 1,
    "results": [{"path": "projects/renderer.md", "title": "renderer"}],
    "truncated": false},
  "isError": false}}
```

Each wrapper has two helpers so you rarely write these messages by hand:
`list_tools()` and `call_tool(name, arguments)`.

## Two kinds of failure

**A tool that fails** still returns a result, with `isError: true` and a
message written for the model to act on:

```text
Error executing tool get_note: note not found: maths/eigenvalue
```

Pass it back to the model as it is. Models usually correct the call
themselves.

**A message that is wrong**, such as an unknown method or a tool that does
not exist, gets a JSON-RPC error with a code. That points to a mistake in the
calling program, not something the model can fix.

## Connecting it to a model

A model with tool calling needs two things from you: the list of tools, and
something to run a tool when it asks. Comb supplies both.

1. Call `list_tools()` and give the model each tool's name, description and
   input schema.
2. When the model asks for a tool, pass the name and arguments to
   `call_tool()`.
3. Send the result's text, and whether it was an error, back to the model.
4. Repeat until the model answers without asking for a tool.

Your program does not need to know what any tool does. It moves the model's
requests to Comb and Comb's answers back. Each wrapper page has this loop
written out in full, for example [Python](../wrappers/python.md).

## Or let a client do it

If you only want Claude to use your notes, you do not need to write the loop
at all. Run the ready-made [stdio](../interfaces/stdio.md) server and add it
to Claude Code or Claude Desktop, which do the tool calling for you.

[Tools](../reference/tools.md) has every tool's inputs and results.
