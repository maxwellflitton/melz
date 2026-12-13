# Go

The Go module is `github.com/maxwellflitton/melz/core_wrappers/golang`, package
`comb`. It uses only the standard library, and reaches the engine through cgo.

## Requirements

- Go 1.22 or later.
- cgo: a C compiler (gcc or clang; MinGW-w64 on Windows), and `CGO_ENABLED=1`.
  Go turns cgo off when cross-compiling, or when it finds no compiler. The
  package then fails to build. There is no pure Go variant.

## Install

By default the module links a static `libcomb` from its own `lib/` directory.
Those files are not in git, so for now, work from a checkout. With the pinned Zig
version installed:

```sh
git clone https://github.com/maxwellflitton/melz
melz/scripts/wrappers/golang/build.sh
```

Then point your module at it:

```sh
go mod edit -require=github.com/maxwellflitton/melz/core_wrappers/golang@v0.0.0
go mod edit -replace=github.com/maxwellflitton/melz/core_wrappers/golang=../melz/core_wrappers/golang
```

The program needs no `libcomb` at run time.

Go does not notice when a C library changes. After running `build.sh` again,
build with `go build -a`.

## Open a store, list tools and call one

```go
package main

import (
	"fmt"
	"log"

	comb "github.com/maxwellflitton/melz/core_wrappers/golang"
)

func main() {
	store, err := comb.Open(map[string]any{
		"backend":   "disk",
		"root":      "notes", // an existing folder
		"read_only": true,
	})
	if err != nil {
		log.Fatal(err)
	}
	defer store.Close()

	tools, err := store.ListTools() // []json.RawMessage
	if err != nil {
		log.Fatal(err)
	}
	for _, tool := range tools {
		fmt.Println(string(tool))
	}

	result, err := store.CallTool("search", map[string]any{"query": "hello"})
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println(string(result))
}
```

`comb.OpenJSON` takes the config as a JSON string instead. The fields are listed
under [Store config](../reference/c-api.md#store-config). A store is safe to use
from several goroutines; its calls run one at a time. `Close` waits for calls
that are running, and may be called more than once.

## Pass messages through

A server that already receives MCP messages gives each one to `Handle`:

```go
reply, ok, err := store.Handle(request)
if err != nil {
	return err
}
if ok { // false for a notification, which has no response
	send(reply)
}
```

## Wire it into a model's tool calling

1. Call `ListTools` once. Each tool has a `name`, a `description` and an
   `inputSchema`, which is what a model's tool-calling API asks for.
2. When the model calls a tool, decode its arguments into a `map[string]any` and
   pass them to `CallTool` with the name.
3. Return `content[0].text` of the result to the model, also when `isError` is
   true: the text then says what to correct.

```go
var parsed struct {
	Content []struct {
		Text string `json:"text"`
	} `json:"content"`
	IsError bool `json:"isError"`
}
if err := json.Unmarshal(result, &parsed); err != nil {
	return err
}
```

Open the store with `"read_only": true` to hide the tools that write.

## Use a system library instead of the bundled one

Build with the `comb_system` tag to link with `-lcomb`:

```sh
go build -tags comb_system ./...
```

For a library outside the linker's usual directories, set `CGO_LDFLAGS`. The
rpath lets the program find a shared library when it runs:

```sh
lib=/path/to/melz/dist/core/native/lib
CGO_LDFLAGS="-L$lib -Wl,-rpath,$lib" go build -tags comb_system ./...
```

The header comes with the module, so no include path is needed. This mode needs
no files in `lib/`.

## Cross-compiling

Set `CGO_ENABLED=1` and give Go a C compiler for the target. Zig serves as one
for Linux and Windows. First build the libraries for all of them:

```sh
scripts/build_core.sh desktop
scripts/wrappers/golang/build.sh
```

Then, in your module:

```sh
CGO_ENABLED=1 GOOS=linux GOARCH=arm64 CC="zig cc -target aarch64-linux-gnu" go build
CGO_ENABLED=1 GOOS=windows GOARCH=amd64 CC="zig cc -target x86_64-windows-gnu" go build
```

| `GOOS/GOARCH` | Zig target |
|---|---|
| `linux/amd64` | `x86_64-linux-gnu`, or `-musl` |
| `linux/arm64` | `aarch64-linux-gnu`, or `-musl` |
| `windows/amd64` | `x86_64-windows-gnu` |
| `windows/arm64` | `aarch64-windows-gnu` |
| `darwin/amd64`, `darwin/arm64` | build on a Mac, with Apple's clang |

`zig cc` cannot build a macOS program from Go without Apple's SDK. On a Mac,
`CGO_ENABLED=1 GOARCH=amd64 go build` needs nothing extra.

For a fully static Linux program, use a musl target and add
`-ldflags '-linkmode external -extldflags -static'`.

iOS and Android have no bundled library.

`go mod vendor` leaves out `lib/`, which holds no Go files. With vendoring, use
`-tags comb_system`.

## Errors

| Error | When |
|---|---|
| `*comb.Error` | a call into `libcomb` failed. `Code` and `Name` are from [the return codes](../reference/c-api.md#return-codes) |
| `comb.ErrClosed` | the store is closed. It is a `*comb.Error` too |
| `*comb.RPCError` | `ListTools` or `CallTool` got a JSON-RPC error, such as for an unknown tool |

```go
var failure *comb.Error
if errors.As(err, &failure) && failure.Name == "COMB_ERR_ROOT_NOT_FOUND" {
	// ...
}
```

A tool that could not do its work is not a Go error: the result has `isError`
set.

The first `Open` checks that the library's ABI version is the one the package
was written for.
