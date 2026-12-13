# HTTP

`comb-http` serves a folder of markdown notes as an MCP server over streamable
HTTP. Use it when several clients should share one server, or when the notes are
on another machine. For one client on the same machine, [stdio](stdio.md) is
simpler.

> **There is no authentication.** Anyone who can reach the port can read the
> notes and, unless you pass `--read-only`, change them. By default only programs
> on the same machine can reach it. Before changing that, see
> [Putting it behind authentication](#putting-it-behind-authentication).

## Run the server

With Zig 0.17.1 installed, build it from a checkout of the repository:

```sh
scripts/build_interfaces.sh
```

The binary is `dist/interfaces/native/bin/comb-http`. It is one file with nothing
to install beside it. Start it with a folder of notes:

```sh
comb-http --vault ~/notes
```

It prints where it is listening, and runs until you stop it:

```
comb-http: listening on http://127.0.0.1:8080/mcp
```

| Argument | |
|---|---|
| `--vault <path>` | The folder of notes. Required, and must exist. |
| `--read-only` | Refuse changes, and hide the tools that make them. |
| `--host <address>` | The IP address to listen on. The default is `127.0.0.1`, which is this machine only. |
| `--port <port>` | The port to listen on. The default is 8080; 0 picks a free one. |
| `--allow-origin <origin>` | Also accept requests from web pages of this origin. May be repeated. See [Web pages](#web-pages). |
| `--version` | Print the version and exit. |
| `--help` | Print the usage and exit. |

## Add it to Claude Code

While the server is running:

```sh
claude mcp add --transport http notes http://127.0.0.1:8080/mcp
```

`notes` is a name of your choosing. `claude mcp get notes` should then report that
it is connected. This adds the server to the current project only; for every
project, put `--scope user` before the name.

## Endpoints and sessions

There is one endpoint, `/mcp`. Each JSON-RPC message is a `POST`:

```sh
curl http://127.0.0.1:8080/mcp \
  -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

The server follows the transport of MCP revision
[2025-11-25](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#streamable-http).
Of what that leaves optional, it has none:

- **No sessions.** It never sends `MCP-Session-Id`. Every request stands alone, so
  the server can be restarted without clients noticing.
- **No event streams.** A request is answered with one JSON object. `GET` is a
  `405`.

| Status | When |
|---|---|
| 200 | The answer to a request. This includes JSON-RPC errors, such as the one for text that is not JSON. |
| 202 | The message was a notification, so there is no answer. |
| 400 | Malformed HTTP, an `MCP-Protocol-Version` other than `2025-11-25` or `2025-06-18`, or a JSON-RPC response, which this server never asks for. |
| 403 | The `Origin` is not allowed. |
| 404 | Any path but `/mcp`. |
| 405 | Any method but `POST`. |
| 406 | There is an `Accept` header and it rules out `application/json`. |
| 408 | The request took more than 30 seconds to arrive. |
| 413 | The message is larger than 16 MiB. |
| 415 | The `Content-Type` is not `application/json`, or the message is compressed. |
| 417 | An `Expect` header other than `100-continue`. |
| 431 | The headers are larger than 16 KiB. |
| 500 | The server ran out of memory. |
| 501 | An unknown HTTP method. |

A request without `MCP-Protocol-Version` or `Accept` is served.

Each connection carries one request and is then closed. Up to 32 are open at once,
and further clients wait. One slow client does not hold up the others, but the
notes are used by one request at a time.

## Web pages

A web page you visit could try to use a server on your machine through your
browser. Browsers say which site a request comes from in the `Origin` header, so
the server refuses any origin that is not on this machine, such as
`http://localhost:3000`. Programs other than browsers send no `Origin` and are not
affected.

`--allow-origin https://notes.example` accepts one more. It is meant for a page
served from the same address as the server, through a proxy. The server does not
send CORS headers, so browsers do not let a page from elsewhere use it, even if
its origin is allowed.

## Putting it behind authentication

Leave `comb-http` on `127.0.0.1` and put a web server in front that checks who is
asking and speaks HTTPS. With [Caddy](https://caddyserver.com), this `Caddyfile`
asks for a secret token:

```
notes.example {
	@allowed header Authorization "Bearer {$NOTES_TOKEN}"
	handle @allowed {
		reverse_proxy 127.0.0.1:8080
	}
	handle {
		respond 401
	}
}
```

Set `NOTES_TOKEN` to a long random string when starting Caddy, and give the same
one to the client:

```sh
claude mcp add --transport http notes https://notes.example/mcp \
  --header "Authorization: Bearer $NOTES_TOKEN"
```

One token is enough for yourself. For several people, or for clients that sign in
with OAuth, write a host program around the library instead: see
[OAuth MCP Servers](../examples/oauth-mcp-servers.md).

`--host 0.0.0.0` lets other machines connect directly, for example inside a
container, and prints a warning. Do this only where something else controls who can
reach the port.

## When it does not start

Errors are one line on stderr.

| Exit code | Meaning |
|---|---|
| 1 | The address cannot be listened on, for example because the port is in use; or serving failed later. |
| 2 | The arguments are wrong, or the vault cannot be opened. |
