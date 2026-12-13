# stdio

`comb-stdio` serves a folder of markdown notes as an MCP server. The client
starts it as a subprocess and talks to it over stdin and stdout, so there is
nothing to host and no port to open.

## Get the binary

There are no prebuilt downloads yet. With Zig 0.17.1 installed, run this from a
checkout of the repository:

```sh
scripts/build_interfaces.sh
```

The binary is `dist/interfaces/native/bin/comb-stdio`. It is one file with
nothing to install beside it, so you can copy it anywhere.

To build for other machines, name the targets, or use `desktop` for Linux, macOS
and Windows on x86-64 and ARM. Each lands in `dist/interfaces/<target>/bin/`.

```sh
scripts/build_interfaces.sh desktop
```

## Run it

```sh
comb-stdio --vault ~/notes
```

| Argument | |
|---|---|
| `--vault <path>` | The folder of notes. Required, and must exist. |
| `--read-only` | Refuse changes, and hide the tools that make them. |
| `--version` | Print the version and exit. |
| `--help` | Print the usage and exit. |

It then waits for a client, so in a terminal it appears to do nothing. To see it
answer, send it a message:

```sh
echo '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | comb-stdio --vault ~/notes
```

The [tools reference](../reference/tools.md) describes what it offers.

## Add it to Claude Code

```sh
claude mcp add notes -- /path/to/comb-stdio --vault /path/to/notes
```

Use absolute paths. `notes` is a name of your choosing. `claude mcp get notes`
should then report that it is connected.

This adds the server to the current project only. For every project, put
`--scope user` before the name:

```sh
claude mcp add --scope user notes -- /path/to/comb-stdio --vault /path/to/notes
```

## Add it to Claude Desktop

Open **Settings**, then **Developer**, then **Edit Config**. This opens
`claude_desktop_config.json`, which is in:

- macOS: `~/Library/Application Support/Claude/`
- Windows: `%APPDATA%\Claude\`

Add the server, using absolute paths:

```json
{
  "mcpServers": {
    "notes": {
      "command": "/path/to/comb-stdio",
      "args": ["--vault", "/path/to/notes"]
    }
  }
}
```

If the file already has an `mcpServers` object, add `notes` to it. On Windows,
write each backslash twice: `"C:\\Tools\\comb-stdio.exe"`. Then quit Claude
Desktop completely and start it again.

## Read-only mode

By default the client can create, replace and delete notes. With `--read-only`
it cannot: `write_note` and `delete_note` are not offered, and calling them
anyway is an error.

```sh
claude mcp add notes -- /path/to/comb-stdio --vault /path/to/notes --read-only
```

In Claude Desktop, add `"--read-only"` to the end of `args`.

## When it does not start

Errors are one line on stderr, which Claude Desktop saves in
`~/Library/Logs/Claude` on macOS and `%APPDATA%\Claude\logs` on Windows.

| Exit code | Meaning |
|---|---|
| 0 | The client closed stdin, which is how a session normally ends. |
| 1 | Serving failed part-way, for example because the client stopped reading. |
| 2 | The arguments are wrong, or the vault cannot be opened. |
