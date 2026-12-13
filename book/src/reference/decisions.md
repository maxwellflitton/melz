# Decisions

Every format or behaviour decision that the brief left open is recorded here,
newest last. One entry per decision: what was chosen, why, and which ticket
made it.

<!-- Append entries below. Keep each to a few lines. -->

## Storage reports a modified time (1.1)

`read` and `list` return `modified`, in nanoseconds since the Unix epoch,
supplied by the backend. This adds to the brief: `recent_changes` and `browse`
report when a note last changed, and only the backend knows. It is an `i64`,
which lasts until 2262 and fits a JSON integer.

## Versions are content hashes in both backends (1.1)

Lowercase hex SHA-256 of the content. An mtime can stay the same across two
quick edits, or change without one. Using the same rule for memory and disk
means a conformance case sees the same versions on either. Version tokens may
be up to 128 bytes, leaving room for the etags of later backends.

## Memory stamps writes from a counter (1.1)

`modified` goes up by one per write, starting one past the newest seeded note,
so written notes always sort as newer than seeded ones without a clock.

## A missing key on delete is NotFound, on write VersionConflict (1.1)

Deleting a missing key is `NotFound` whatever was expected. Writing to one with
an expected version is `VersionConflict`: the caller's view is out of date.

## Drive-letter keys are refused on every platform (1.1)

`C:/a.md` is absolute on Windows. Refusing it everywhere keeps the key rules
the same on all platforms, and matches the Python server.

## Symlinks inside the root are followed, others refused (1.1)

A vault may link between its own folders, and the Python server allows it.
`list` does not follow links, so a linked note is listed once and cycles cannot
occur. This differs from the Python server, which also lists a symlinked file
under the link's name.

## Disk honours read-only notes (1.1)

Renaming over a file ignores that file's own permissions, so the disk backend
checks them and returns `AccessDenied`.

## JSON-RPC parsing (ticket 1.3)

- Messages over 16 MiB or nested deeper than 128 levels get `-32600`. This bounds memory use; both limits are parse options.
- Integer ids are kept as their original digits, so any size is echoed exactly. Ids with a fraction or exponent are invalid.
- An invalid request with a usable id gets that id in its error, so clients can match it up. Otherwise the id is null.
- `params: null` is invalid, because the specification requires an array or object.
- A repeated member name takes its last value. Unknown members are ignored.
- Batch, size and depth errors explain themselves in `data`; `message` keeps the specification's wording.

## Protocol version 2025-11-25 (1.4)

The newest specification, 2026-07-28, replaces `initialize` with stateless
requests and `server/discover`. The brief asks for `initialize` and `ping`, so
the contract follows 2025-11-25 and also accepts 2025-06-18. Any other requested
version gets 2025-11-25. `server/discover` is an unknown method.

## Tool results carry text and structured content (1.4, to be confirmed)

The Python server sends both, and the specification asks for the text copy. The
text need only parse to the same JSON as `structuredContent`; its formatting is
free. `tools/list` omits `outputSchema`.

## Left out of the Python server's tools (1.4)

`sync_vault` and the `vault://` resources serve the reference's git deployment.
`initialize` returns no `instructions`.

## Changed tool descriptions (1.4)

The engine has no git history, so four sentences changed and nothing else:

- `browse`, `get_note`, `get_notes`: "`modified` is the note's last change: its
  git commit date when known, else the file's mtime." became "`modified` is the
  note's last change: the modified time the storage backend reports."
- `recent_changes`: "Dates are git commit dates when available, else file
  mtimes, so a redeploy without edits does not bump anything." became "Dates are
  the modified times the storage backend reports."

`modified_source` and `source` stay in the results and are always `mtime`.

## Aliases do not resolve links (1.4, to be confirmed)

The brief and ticket 2 say links also match `aliases`. The Python server does
not do this, and it wins for tool behaviour, so the cases expect alias links to
be unresolved.

## Write tools (1.4)

Without `expected_version`, `write_note` creates or overwrites. There is no
create-only mode. Both write tools require a path ending in `.md`. Read results
are unchanged from the Python server, so they carry no version.

## Argument and protocol errors (1.4)

Unknown tools are a `-32602` protocol error, as the specification says; the
Python server returns a tool error instead. Bad arguments are tool errors, with
short messages in place of Python's validation text. Errors keep the
specification's `message` and put the detail in `data`, as in 1.3. The engine
keeps no session, so tools work without `initialize`.

## Lenient argument types (1.4)

Integers may arrive as `2.0` or `"2"`, and booleans as `"true"` or `"false"`, as
the Python server allows. Its other coercions (`"yes"`, `1` for true) are not
part of the contract.

## Directories come from keys (1.4)

A directory exists if a key with no dot segment lies under it. A store has no
empty directories, so unlike the Python server an empty folder on disk is not
found.

## Times sort by nanoseconds, print in microseconds (1.4)

`modified` is printed as the Python server prints it, to the microsecond. Sorting
and `since` use the stored value, so two writes a nanosecond apart keep their
order.

## Invalid frontmatter drops all of it (1.2)

Ticket 1.2 asks for anything outside the YAML subset to be kept as a raw string.
That is done for valid YAML, such as nested maps. Invalid YAML follows the Python
server: no fields, and the whole text as body. `Note.frontmatter_malformed`
reports it, in place of the server's log message.

## Scalars follow YAML 1.1, as PyYAML does (1.2)

This includes the odd cases, such as `12:30` being 750, because tools return
these values. Multi-line strings are supported, since they are scalars too.
Integers beyond 64 bits become strings.

## Differences from the Python server in frontmatter (1.2)

- Nested maps are raw text, where the server returns an object. The ticket asks
  for this.
- Fields named `content` or `handler`, and names that are not strings (`2024:`),
  are kept. In the server they make the whole frontmatter unreadable, by accident
  of a library.
- Maps and lists inside `tags` give no tags. The server makes tags out of their
  Python representation, such as `['a']`.
- A `title` with a `!!str` type or an anchor is raw text, so the file name is used.
- JSON frontmatter (a note starting with a line holding only `{`) is body text.

## Title ignores the first heading (1.2)

The ticket lists the first H1 as a possible source. The Python server does not
use it, so neither does Comb.

## Links keep every occurrence (1.2)

`Note.links` has all links with their parts, attachments and same-note links
included. `Note.link_targets` is the server's list: distinct notes only.

## Offsets count bytes of the body (1.2)

Link and heading offsets index into `Note.body`, which is what tools return, and
not into the stored file. Section sizes count characters, as in the server.

## Unicode tables are generated from Python (1.2)

Zig's standard library has no case mapping or character classes. Tags and section
names need both to match the server, so `core/src/codec/unicode_tables.zig` is
generated from Python's own functions by the script next to it.

## Aliases resolve links (2)

This replaces the 1.4 decision "Aliases do not resolve links": the project owner
confirmed the brief. A bare target that matches no file name is looked up in
`aliases`, ignoring case. File names come first, so adding an alias never
redirects a link that already worked. Several matches are ambiguous and are
chosen between as for file names. A target with `/` stays a path. The Python
server does not do this, so the case generator adds the rule to its index.

## Unreadable notes are skipped, a failing store is not (2)

A note that has gone since it was listed, or that the store refuses to read, is
left out, as in the Python server. Any other storage failure fails the whole
call, so a broken store is never mistaken for one with fewer notes. Keys that are
not valid UTF-8 are skipped, because no result could name them.

## What `since` accepts (2)

Beyond the documented forms, seconds may be left out and digits past the
microseconds are dropped, as in Python. Its rarer forms (`20260920`, week dates,
`+0200`, `24:00`) are refused. So is a span reaching before year 1, which makes
the Python server fail.

## Non-finite frontmatter numbers are null in results (2)

JSON has no `.inf` or `.nan`.

## Failures with no Python wording (2)

The messages for a read-only store, a full store, refused access and similar are
in `core/src/operations/errors.zig`. Read-only is checked before the path.

## The store config is strict (3)

`read_only` defaults to false. Every other field of the chosen backend is
required, `notes` included, and an unknown or repeated field is an error.
Otherwise a misspelt `read_only` would leave a store writable without a word.

## A request without an id does nothing (3)

It is a notification, so it gets no response. `tools/call` sent that way is not
carried out, because the client could never learn whether it worked.

## Integer arguments saturate (3)

An integer too large for 64 bits becomes the nearest that fits. Every integer
argument is clamped to a small range anyway, so this gives the Python server's
result. Arguments a tool does not have are ignored, as there.

## What `handle` can fail with (3)

Only running out of memory and being canceled. If either happens during a write,
the note may have been written. A result that cannot be expressed as JSON becomes
a `-32603` response.

## comb-stdio exit codes (4.2)

Any vault that cannot be opened exits 2, including one that exists but may not be
read. A failure while serving exits 1.

## comb-stdio refuses arguments it does not know (4.2)

A misspelt `--read-only` would otherwise leave the vault writable. A second
`--vault` is refused too, because one process serves one vault.

## Lines on stdio (4.2)

The interface passes every line to the core as it is, so a blank line gets a
parse error. A last line that ends without a newline is still answered. Line
length is not limited here; the core refuses messages over its own limit (1.3),
after the whole line has been read into memory.

## A failed open returns a handle (4.1)

`comb_open` reports detail as SQLite does: on failure `*out` is a handle that
holds only the message, for `comb_last_error` and then `comb_close`. A
thread-local message would be lost in languages that may move between threads
from one call to the next, such as Go. `*out` is `NULL` only if memory ran out or
a pointer was `NULL`.

## The C API's Io (4.1)

Each store owns a `std.Io.Threaded`, started from `init_single_threaded`. It
makes plain blocking calls on the caller's thread, and works on every target in
`scripts/targets.sh`. `Threaded.init` was rejected because it replaces the host's
SIGIO and SIGPIPE handlers. `Kqueue`, `Uring` and `Dispatch` each cover only some
platforms. Despite the name, its mutexes work between threads; it only starts
none of its own. It does not compile for WASM.

## The C API's allocator (4.1)

`std.heap.smp_allocator`: thread-safe, and needs no libc, so one Linux library
serves glibc and musl.

## Bad messages are not failed calls (4.1)

Empty, malformed or non-UTF-8 requests return `COMB_OK` and a JSON-RPC parse
error, so every transport behaves the same. Codes other than `COMB_OK` mean there
is no response to send. `NULL` with length 0 is empty text, because several
languages pass empty strings that way.

## Returned text has a NUL after it (4.1)

It is not counted in the length. It lets C print a response directly.

## Windows library names (4.1)

The static library is `comb_static.lib`. `comb.lib` is the DLL's import library,
the name linkers expect.

## No version in the soname (4.1)

It is `libcomb.so`. Android and bundled copies need the plain name, and
`comb_abi_version` is the compatibility check.

## No shared library for iOS (4.1)

Linking one takes Apple's SDK, which the Linux CI machine does not have. Apps use
the static library through the XCFramework.

## Android's shared library declares libc.so (4.1)

Zig's standard library uses `getauxval` and `__tls_get_addr` from libc without
declaring it, and Android does not look in undeclared libraries. The build links
a stand-in `libc.so`, so the NDK is not needed. The stand-in is not shipped.

## Python distribution name (5.1)

`libcomb`, imported as `comb`. `comb` is taken on PyPI and `libcomb` was free
when checked. It is one constant, `DIST_NAME` in
`core_wrappers/python/build_backend.py`.

## Python builds without setuptools (5.1)

`build_backend.py` is an in-tree PEP 517 backend on the standard library, so
building from the sdist downloads nothing. `publish.py` uploads with `urllib`
for the same reason, instead of twine.

## Python without the bundled library (5.1)

`pip install --no-binary libcomb libcomb`. The sdist builds a wheel with no
library, so this needs no second package name or environment variable.

## A wrong library path does not fall back (5.1)

A path from `library_path=` or `COMB_LIBRARY_PATH` that cannot be loaded is an
error. Falling through to the bundled copy would hide the mistake.

## Python errors (5.1)

Failures to load the library, ABI mismatch included, raise `ImportError`: they
have no `comb.h` code. A JSON-RPC error seen by `list_tools` or `call_tool`
raises `CombError` with that code and the name `JSONRPC_ERROR`. A tool result
with `isError` is returned, not raised.

## Rust crate and library names (5.3)

`comb` is taken on crates.io, so the proposed package is `libcomb`. The library
is still `comb`, so code reads `comb::Store`.

## Rust helpers return parts of the response (5.3)

`list_tools` returns the `tools` array and `call_tool` the tool result, both as
JSON text, so callers need not unwrap JSON-RPC. A JSON-RPC error is
`Error::Rpc`. The crate finds these members with a small scanner, because it has
no JSON parser.

## Rust refuses arguments that are not one object (5.3)

`call_tool` puts the argument text into a request. Text such as
`{},"name":"delete_note"` would change which tool runs, so anything but one
object is `COMB_ERR_INVALID_ARGUMENT`.

## Rust links a copy of the static library (5.3)

Apple's linker prefers a shared library to a static one in the same directory,
as in `dist/core/<target>/lib`. `build.rs` copies the static library to
`OUT_DIR` and links it from there.

## Rust bundles desktop targets only (5.3)

As `scripts/targets.sh` says. iOS and Android triples are mapped, and `build.sh`
bundles them on request. MSVC Windows targets are not mapped: Zig builds the
`windows-gnu` libraries, and linking them with MSVC is untested.

## The Go module carries a copy of comb.h (5.4)

A fetched Go module cannot see `core/include/`. `build.sh` refreshes the copy and
`test.sh` fails if the two differ.

## Go errors (5.4)

`*comb.Error` is a failed C call. A closed store gives `ErrClosed`, with the code
`COMB_ERR_INVALID_ARGUMENT`. A JSON-RPC error from `ListTools` or `CallTool` is
a separate `*comb.RPCError`, so its codes cannot be mistaken for `comb_code`.
`CallTool` returns the whole result object, and a result with `isError` is not a
Go error.

## Go's Close waits for running calls (5.4)

`comb_close` may not overlap another call, so a read-write lock guards the handle.
Calls share it and `Close` takes it alone.

## Go bundles the host's named target (5.4)

Not the `native` build, which depends on the build machine's CPU and OS version.
The `gnu` Linux libraries are used for musl too.

## Swift needs iOS 18 and macOS 15 (5.6)

These are the oldest versions Zig 0.17.1 builds for by default, and so what the
libraries are marked with. The package declares the same, or the linker would
warn about every object.

## An Intel simulator slice (5.6)

The XCFramework has `x86_64-ios-simulator` as well as the targets in
`IOS_TARGETS`. Xcode builds for both architectures when the destination is any
simulator, and fails to link without it.

## The Swift module map is in a subdirectory (5.6)

The headers are in `Headers/CComb/`. Xcode copies the headers of every static
XCFramework into one directory, so two that each have a top-level
`module.modulemap` break the build.

## No system library for Swift (5.6)

iOS has none, and the XCFramework covers macOS. A macOS command-line program that
must share an installed `libcomb` can use the C API.

## Closing a Swift store (5.6)

`deinit` closes it, and there is also `close()`, which the wrapper contract asks
for. C forbids closing a store during a call, so `Store` holds a lock around each
call. That costs nothing, because calls on one store run one at a time anyway.

## Swift errors (5.6)

Everything throws `CombError`. An ABI mismatch is `COMB_ERR_OPEN_FAILED`, since it
is found when a store is opened. A JSON-RPC error seen by `listTools` or `callTool`
has that code and the name `JSONRPC_ERROR`, as in Python.

## npm package names (5.2, to be confirmed)

`@melz/comb`, with platform packages such as `@melz/comb-linux-x64-musl`. The
brief imports from `comb`, but that name is taken on npm. The code takes the name
from `core_wrappers/node/package.json` alone; the docs repeat it.

## The Node addon compiles in the C API's source (5.2)

It imports `core/src/capi/root.zig` through the path dependency, so it behaves as
`libcomb` does. The Node-API functions it calls are declared by hand, from Node's
`js_native_api.h`; no header is copied.

## Node-API on Windows is looked up at run time (5.2)

Windows resolves imports against a named file, which would take a `node.lib` and
would tie the addon to a program called `node.exe`. The addon asks the running
program for each function with `GetProcAddress` instead. On Linux and macOS the
functions are left undefined and the loader finds them.

## COMB_ADDON_PATH (5.2)

In Node, a path to a self-built `.node` file. `COMB_LIBRARY_PATH` names a
`libcomb`, which Node cannot load as an addon, so it is ignored there.

## A library path that fails is an error (5.2)

If an explicit path or the environment variable is set and does not load, Bun,
Deno and Node stop. Going on would run a library the user did not choose.

## JSON-RPC errors from the Node helpers (5.2)

`listTools` and `callTool` return the `result`. A JSON-RPC error becomes a
`CombError` with the JSON-RPC code, which is negative and so never a `comb_code`,
and the name `JSONRPC_ERROR`. A tool result with `isError` is returned, because
the model should see it.

## Either Linux package will do (5.2)

There is one for glibc and one for musl, so that npm's `libc` field works as
usual. The files in them run on both, so the wrapper uses whichever is installed
and does not detect the libc.

## The npm package is libcomb (5.2)

This replaces "npm package names": the project owner chose `libcomb`, the name
the Python and Rust packages use. It was free when checked. Platform packages are
named after it, such as `libcomb-linux-x64-musl`.

## Release archives have no top directory (5.8)

`lib/`, `include/` and `bin/` are at the root, as the brief draws them. On
Windows the archive keeps the layout of the build, so `comb.dll` is in `bin/`.

## Reproducible means the same files give the same archive (5.8)

Entries are sorted and their times, owners and modes are fixed. The archives
are written by a Python script using only the standard library, because GNU tar
and BSD tar differ in how to do this.

## The installer sets the macOS install name (5.8)

The library is built as `@rpath/libcomb.dylib`, which suits a bundled copy. A
program linking an installed one would not start without an rpath, so
`install.sh` rewrites the name to the installed path and signs it again.

## What the installer will not replace (5.8)

Another version, or any file its manifest does not list, without `--force`.

## The draft release checksums everything (5.8)

`package_core.sh` writes `SHA256SUMS` for its own archives. The release workflow
writes it again over every attached file.

## Publishing has three locks (5.8)

A repository variable, a manual run of the workflow on a tag, and approval in
the `registry-publish` environment. An environment on its own approves itself
until someone adds reviewers, so it is not enough.

## comb-http has no sessions or event streams (5.9)

The specification makes both optional, and the core keeps nothing between
messages. `GET` and `DELETE` are 405.

## What comb-http does about missing headers (5.9)

- No `MCP-Protocol-Version`: served. The specification says to assume 2025-03-26,
  so that older clients work, and `initialize` is sent without the header. Naming
  that version explicitly is a 400, because the core does not offer it.
- No `Accept`: served, as HTTP says that anything will do. Clients must list both
  JSON and event streams, but only JSON is ever sent, so only an `Accept` that
  rules out JSON is refused, with 406.

## A JSON-RPC response sent to comb-http is a 400 (5.9)

The specification requires an HTTP error for one that cannot be accepted, and the
core never sends a request to respond to. Other messages the core finds invalid
get its JSON-RPC error with status 200.

## comb-http closes after each response (5.9)

Idle connections would use up the limit on open ones, and a mistake about where a
request ends could affect the next. Reconnecting costs little next to a model call.

## comb-http's concurrency and limits (5.9)

A task per connection, with a deadline for the whole request and another for the
whole response, so sending a byte at a time gains nothing. At most 32 connections;
more wait to be accepted. Messages may be as large as the core accepts (1.3). Time
limits cancel the task, because in Zig 0.17.1 timed socket reads do not work on
Windows.

## comb-http reads request bodies itself (5.9)

In Zig 0.17.1 `std.http` overflows on a chunk size near 2^64, which stops a safe
build. One request could end the server. Heads are still parsed by `std.http`.

## comb-http checks that a port is free (5.9)

It asks for a reusable port, or a restart would fail for up to a minute. That also
lets two servers share one, so it first checks that nobody is listening.

## --host takes an IP address (5.9)

A name can have several addresses, and it would be unclear which are listened on.

## comb-http sends no CORS headers (5.9)

`--allow-origin` is for a page on the same origin as a proxy in front. Letting
pages of other origins in was not asked for.

## The simple servers read lines themselves (6.1)

Node's `readline` splits at U+2028 and U+2029, which JSON allows inside strings, and
Go's `bufio.Scanner` refuses long lines. Either would break on some notes, so the
examples split at newlines only. The test sends a U+2028.

## The WASM example is always read-only (6.1)

It serves copies of the notes, so a write would be lost on exit after the model was
told that it worked. It accepts `--read-only`, to have the same arguments as the
others, but the flag changes nothing.

## The WASM example was written before its wrapper (6.1)

It follows the API in the guide's WASM page. The test script reports it as skipped
until `scripts/wrappers/wasm/build.sh` exists, and then tests it. Where the package
will be built was not settled, so the path in its `package.json` is a guess.

## The Node example lists every platform package (6.1)

Unpublished, the main package cannot bring the one for the platform with it. npm
must also copy the packages (`--install-links`), because a linked `libcomb` does not
find its platform package.

## The core compiles for WASM (5.5)

This replaces the last sentence of "The C API's Io". `std.Io.Threaded` needs an
operating system, so on a freestanding target the C API uses an `Io` whose file
operations fail and whose clock the host sets, and Zig's WASM allocator. There
`disk` is an unknown backend. The project owner approved the change to `core/`.
Other targets compile as before, and so does the C API.

## Freestanding and not WASI (5.5)

The module then imports nothing, so plain `WebAssembly.instantiate` loads it in any
runtime. WASI would give it a clock and files, but browsers and edge runtimes do not
have it.

## The WASM host sets the clock (5.5)

Only a relative `since`, such as `24h`, needs the time. The loader passes
`Date.now()` to `comb_set_time` before each message. An imported clock function would
have been the module's only import.

## comb.wasm is built for size (5.5)

`ReleaseSmall`, where the other wrappers use `ReleaseSafe`, because it is downloaded.
That leaves out the checks that turn a bug in the engine into a crash. A bug still
cannot reach outside the module's own memory. `OPTIMIZE=ReleaseSafe` puts them back.

## No library search for WASM (5.5)

The other wrappers look in several places. Here the library ships in the package, and
passing one to `load` is the override.

## The WASM example runs (6.1)

This replaces "The WASM example was written before its wrapper". Its package is
`dist/wrappers/wasm/comb-wasm`, and the test script runs it like the others.

## The HTTP examples may have dependencies (HTTP examples)

The project owner allowed web frameworks in `examples/simple_mcp_http_servers/`,
since people will add Comb to applications that use one. The core, the interfaces and
the wrappers still have none. Go uses its standard library, which is enough.

## The HTTP examples refuse every Origin (HTTP examples)

`comb-http` accepts pages on the same machine. Telling those apart takes URL parsing
in five languages, and without CORS headers a browser would keep the answer from most
of them anyway. MCP clients that are not web pages send no `Origin`.

## pip installs libcomb apart from the rest (HTTP examples)

With an index and a local directory, pip takes the highest version of a name from
either. Ours is 0.0.0, so anything on PyPI called `libcomb` would win. The README
installs it on its own with `--no-index`.

## The phone apps get versions from a conflict (6.3)

Ticket 6.3 saves with the version the editor loaded, but the tools that read return
none (1.4). The apps call `write_note` with an empty `expected_version`, which never
matches, and take the version from the message. This relies on the wording in the tool
contract. A `version` field in `get_note` would replace it.

## The phone apps rebuild frontmatter (6.3)

`get_note` returns frontmatter as values, and `write_note` replaces the whole file.
Saving only the body would delete the frontmatter, so the apps write it again as YAML,
`title` first and then by name. Comments, layout, order and nested maps are lost. The
editor shows the rebuilt text, so nothing changes unseen. Returning the note's source
text from the engine would avoid this.

## The phone apps do not edit shortened notes (6.3)

A body over the limit of `get_note` ends in `[truncated: N more chars]`, and saving it
would delete the rest. A note that really ends in those words cannot be edited either.

## Dependencies of the Android app (6.3)

Compose and `activity-compose` from AndroidX, which the ticket allows. JUnit and
`org.json` are for tests only, as in the wrapper. Compose stays at 2026.06.01, the last
release that builds with SDK 36, which the wrapper uses.

## The Android app was written before its wrapper was finished (6.3)

The test script reports it as skipped until `scripts/wrappers/kotlin_android/build.sh`
exists, and then tests it. It expects the AAR where the guide's Android page says.

## RS256 for the OAuth examples (6.2)

RFC 9068 requires everyone who handles JWT access tokens to support it, so it is what
identity providers have. Go, Node and WebCrypto can all check it without a dependency.

## The Python and Rust OAuth examples have dependencies (6.2)

Neither standard library can check RS256 or ES256 signatures, and Rust's has no HTTP
or JSON either. The project owner allowed PyJWT for Python, and for Rust axum, tokio,
serde_json, jsonwebtoken and ureq. Go, Node and WASM have none.

## Scopes pick a store, and writing includes reading (6.2)

The message is never inspected, so calling `write_note` with `notes:read` gets the
engine's "Unknown tool" and not a 403. A token with neither scope gets a 403.

## The OAuth examples ask for every scope at once (6.2)

The challenge and the metadata list both scopes, or only `notes:read` on a read-only
server. The specification would rather start small and ask for more later, but that
takes a 403 when a tool is called, and these servers do not look inside messages. A
client that asked only for `notes:read` would never learn that writing is possible.
The issuer still decides what to grant.

## The `typ` of a token is not checked (6.2)

RFC 9068 wants `at+jwt`, but many providers send `JWT` or nothing. The check is there
to keep out ID tokens, whose audience is a client and never this server.

## When the OAuth examples get keys (6.2)

At the first request, then after ten minutes, or when a token names an unknown key but
at most once in ten seconds. Without that limit anyone could make the server flood the
issuer. If the issuer cannot be reached, the keys already there stay in use. In the
WASM worker, requests that arrive during a fetch each make their own, because
Cloudflare does not let one request wait for another's.

## OAUTH_AUDIENCE must end in /mcp (6.2)

That is the endpoint's path, and the metadata's URL is made from it. A wrong audience
would otherwise only show as every token being refused.

## The test issuer needs Node (6.2)

It can make keys, publish and sign with them without a dependency, and two of the
examples need it anyway.

## Example scripts start Node itself (6.2)

Version managers such as Volta put a program in front of it. Killing that one left the
servers running, so `scripts/examples/common.sh` asks Node where it really is.
