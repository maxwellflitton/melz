# C

C needs no wrapper: include `comb.h` and link `libcomb`. Every function is
described in the [C API](../reference/c-api.md) reference.

## Install

Build the library with the pinned Zig version:

```sh
scripts/build_core.sh
```

This puts the header, the static and shared libraries and a pkg-config file in
`dist/core/native/`.

## A complete program

This opens a folder of notes, lists the tools, and calls one. Save it as
`notes.c`:

```c
#include <comb.h>

#include <stdio.h>
#include <string.h>

/* Sends one message and prints the response, if there is one. */
static int send_message(comb_store *store, const char *message) {
    char *response;
    size_t len;
    int code = comb_handle(store, message, strlen(message), &response, &len);
    if (code != COMB_OK) {
        fprintf(stderr, "comb_handle: %s\n", comb_strerror(code));
        return code;
    }
    if (len > 0) printf("%s\n", response);
    comb_free(response, len);
    return COMB_OK;
}

int main(void) {
    if (comb_abi_version() != COMB_ABI_VERSION) {
        fprintf(stderr, "libcomb has ABI %u, expected %u\n",
                (unsigned)comb_abi_version(), (unsigned)COMB_ABI_VERSION);
        return 1;
    }

    const char config[] = "{\"backend\":\"disk\",\"root\":\"notes\",\"read_only\":true}";
    comb_store *store;
    int code = comb_open(config, strlen(config), &store);
    if (code != COMB_OK) {
        char *detail;
        size_t len;
        comb_last_error(store, &detail, &len);
        fprintf(stderr, "comb_open: %s: %s\n", comb_strerror(code), detail ? detail : "");
        comb_free(detail, len);
    } else {
        code = send_message(store,
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}");
        if (code == COMB_OK)
            code = send_message(store,
                "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\","
                "\"params\":{\"name\":\"search\",\"arguments\":{\"query\":\"hello\"}}}");
    }
    comb_close(store); /* also after a failed open */
    return code == COMB_OK ? 0 : 1;
}
```

Link the static library, then give the program a note to find:

```sh
cc notes.c -Idist/core/native/include dist/core/native/lib/libcomb.a -o notes-demo
mkdir -p notes && echo "hello from a note" > notes/first.md
./notes-demo
```

On Windows the static library is `comb_static.lib`, and needs `ntdll` as well.

## Use it with a model

`tools/list` returns each tool's `name`, `description` and `inputSchema`, which
is what a model's tool-calling API asks for.

1. Send `tools/list` once, and pass the tools to the model.
2. When the model calls a tool, put its name and arguments into a `tools/call`
   message and give that to `comb_handle`.
3. Return the text in `result.content[0].text` to the model. Do the same when
   `result.isError` is true: the text then says what to correct.

Open the store with `"read_only": true` to hide the tools that write.

## Use the shared or a system library

The installed `comb.pc` gives the flags for whichever copy pkg-config finds:

```sh
export PKG_CONFIG_PATH="$PWD/dist/core/native/lib/pkgconfig"
cc notes.c $(pkg-config --cflags --libs comb) \
  -Wl,-rpath,"$(pkg-config --variable=libdir comb)" -o notes-demo
```

With a system-wide install, leave out `PKG_CONFIG_PATH`, and the `-rpath` too if
the library is in a directory the system loader searches.

To ship the shared library with your program, put it next to the executable and
link with `-Wl,-rpath,@loader_path` on macOS or `-Wl,-rpath,'$ORIGIN'` on Linux.

## Errors

There are two kinds:

- **The call failed.** The return code is not `COMB_OK`. `comb_strerror` names
  it and `comb_last_error` explains it.
- **The message was wrong, or a tool could not do its work.** The return code is
  `COMB_OK` and the response says so, in `error` or in a result with `isError`.
