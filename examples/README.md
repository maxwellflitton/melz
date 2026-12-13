# examples

Runnable programs, grouped by what they show. Inside each group there is one
subdirectory per wrapper language, named after the wrapper directory, and
every language's version does the same thing.

| Directory | Shows | Languages |
|---|---|---|
| `simple_mcp_servers/` | The smallest useful MCP server around a vault | python, node, rust, golang, wasm |
| `simple_mcp_http_servers/` | The same over HTTP, with a web framework and no authentication | python, node, rust, golang, wasm |
| `oauth_mcp_servers/` | An HTTP MCP server that requires an OAuth bearer token | python, node, rust, golang, wasm |
| `phone_examples/` | An on-device notes app with the engine embedded | swift_ios, kotlin_android |

Examples depend on the wrapper as a user would: through the package, not by
reaching into `core/`.
