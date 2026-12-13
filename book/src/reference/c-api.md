# C API

`libcomb` is eight functions around one opaque handle. Messages go in as JSON
and come out as JSON. The header, `core/include/comb.h`, is the full contract;
this page says the same with more explanation. For a program to copy, see
[C](../wrappers/c.md).

```c
int  comb_open(const char *config_json, size_t len, comb_store **out);
void comb_close(comb_store *s);
int  comb_handle(comb_store *s, const char *req, size_t req_len,
                 char **out, size_t *out_len);
void comb_free(char *buf, size_t len);
const char *comb_version(void);
uint32_t    comb_abi_version(void);
const char *comb_strerror(int code);
int  comb_last_error(comb_store *s, char **out, size_t *out_len);
```

## Functions

### comb_open

Opens a store from a [config](#store-config). On success `*out` is the store.

On failure `*out` is either `NULL` or a handle that only holds the error. Pass
it to `comb_last_error` for the explanation, then to `comb_close`. Both accept
`NULL`, so the caller need not tell the two apart. Every other call on such a
handle returns the code `comb_open` returned.

**Always close `*out`, whatever `comb_open` returned.**

### comb_close

Closes a store and frees it. `NULL` is ignored. The handle must not be used
again.

### comb_handle

Handles one JSON-RPC message.

| Result | Meaning |
|---|---|
| `COMB_OK`, `*out_len > 0` | `*out` is the response; release it with `comb_free` |
| `COMB_OK`, `*out_len == 0` | no response: the message was a notification |
| any other code | the call failed, and `*out` is `NULL` |

A mistake inside the message is not a failure of the call. Text that is empty,
not JSON or not UTF-8 gets a JSON-RPC parse error as its response, and a tool
that fails gives a result with `isError`. In both cases the code is `COMB_OK`.

No `initialize` message is needed before calling tools.

### comb_free

Releases a buffer returned by `comb_handle` or `comb_last_error`. `len` must be
the length returned with it. `NULL` is ignored.

### comb_version, comb_abi_version

The library's version as a string such as `"0.1.0"`, and the version of its ABI.
Compare `comb_abi_version()` with the `COMB_ABI_VERSION` you were written
against when you load the library, and refuse to run if they differ. The string
is never freed.

### comb_strerror

The name of a code as the header spells it, such as `"COMB_ERR_INVALID_CONFIG"`.
A number that is not a code gives `"COMB_ERR_UNKNOWN"`. Never `NULL`, never
freed.

### comb_last_error

Explains the last failure on a store in a sentence for people, such as
`root does not exist: /notes`. Release it with `comb_free`. `*out_len` is 0 if
nothing has failed.

- Successful calls do not clear it, so ask only after a failure.
- If several threads share the store, the failure may be another thread's.
- With a `NULL` store it returns `COMB_ERR_INVALID_ARGUMENT`. Use
  `comb_strerror` for the code you already have.

Do not parse the text. It may change in any release.

## Return codes

The numbers never change. Later versions may add codes, so treat one you do not
know as a failure.

| Number | Name | Meaning |
|---|---|---|
| 0 | `COMB_OK` | success |
| 1 | `COMB_ERR_INVALID_ARGUMENT` | a required pointer was `NULL` |
| 2 | `COMB_ERR_OUT_OF_MEMORY` | memory ran out; if a tool was writing a note, it may have been written |
| 3 | `COMB_ERR_INVALID_CONFIG` | the config is not JSON, or a field is missing, unknown or wrong |
| 4 | `COMB_ERR_ROOT_NOT_FOUND` | the disk root does not exist or is not a directory |
| 5 | `COMB_ERR_ACCESS_DENIED` | permission to open the disk root was denied |
| 6 | `COMB_ERR_OPEN_FAILED` | the store could not be opened for another reason |
| 7 | `COMB_ERR_INTERNAL` | a bug in libcomb |

`comb_open` can return any of them. `comb_handle` on an open store returns only
0, 1, 2 and 7.

## Text and buffers

- Text passed in is UTF-8 with an explicit length. It needs no NUL terminator,
  is never modified, and is not referenced after the call returns.
- A `NULL` pointer is accepted only with length 0, and means empty text.
- Returned buffers belong to the library. Release them with `comb_free`, never
  with `free`.
- One NUL byte follows returned text. It is not counted in the length.
- A buffer stays valid after its store is closed.
- When `comb_handle` or `comb_last_error` returns no text, including on failure,
  it sets `*out` to `NULL` and `*out_len` to 0.

## Store config

One JSON object. Any field not listed here is an error, so that a misspelt
`read_only` cannot leave a store writable.

```json
{"backend": "disk", "root": "/path/to/vault", "read_only": false}
```

```json
{"backend": "memory", "read_only": false, "notes": [
  {"key": "a.md", "body": "# A\n", "modified": 1700000000000000000}]}
```

| Field | | |
|---|---|---|
| `backend` | required | `"disk"` or `"memory"` |
| `root` | required for disk | an existing directory; a relative path starts at the working directory |
| `notes` | required for memory | the notes to start with, possibly none; `modified` is an integer, in nanoseconds since the Unix epoch |
| `read_only` | optional, `false` | refuse writes, and hide the tools that write |

See [Storage Backends](storage-backends.md) for what each backend does.

## Threads

Every function may be called from any thread. Calls on one store run one at a
time, in no promised order. Different stores are independent.

`comb_close` is the exception: no other call on that store may be running, or
start afterwards.

Calls block until they finish. The library starts no threads and installs no
signal handlers.

## Library files

`scripts/build_core.sh` installs these under `dist/core/<target>/`:

| | Static | Shared |
|---|---|---|
| Linux, Android | `lib/libcomb.a` | `lib/libcomb.so` |
| macOS | `lib/libcomb.a` | `lib/libcomb.dylib` |
| Windows | `lib/comb_static.lib` | `bin/comb.dll`, with import library `lib/comb.lib` |
| iOS | `lib/libcomb.a` | none |

Every target also gets `include/comb.h` and `lib/pkgconfig/comb.pc`.

- The shared library exports only the eight functions.
- Its soname is `libcomb.so` and its install name `@rpath/libcomb.dylib`, so a
  bundled copy is found through the rpath of whatever loads it.
- Linking the static library on Windows also takes `ntdll` and `kernel32`.
  Elsewhere it needs nothing but the platform's C library.
- The Linux libraries do not depend on a particular libc. The same file works
  with glibc and musl.
- Android needs API level 29 or later.
