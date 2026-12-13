/*
 * comb.h: public C API of libcomb, an engine for linked markdown notes.
 *
 * Open a store from a JSON config, pass it MCP messages (JSON-RPC 2.0, one at
 * a time), read the JSON responses, close it:
 *
 *     const char config[] = "{\"backend\":\"disk\",\"root\":\"/path/to/vault\"}";
 *     comb_store *store;
 *     int code = comb_open(config, strlen(config), &store);
 *     if (code == COMB_OK) {
 *         char *response;
 *         size_t len;
 *         code = comb_handle(store, request, request_len, &response, &len);
 *         if (code == COMB_OK && len > 0) {
 *             fwrite(response, 1, len, stdout);
 *             comb_free(response, len);
 *         }
 *     }
 *     comb_close(store);    // also when comb_open failed
 *
 * STRINGS. Text passed in is UTF-8 with an explicit length; it needs no NUL
 * terminator, is never modified, and is not referenced after the call returns.
 * A NULL pointer is accepted only with length 0, and means empty text.
 *
 * BUFFERS. comb_handle and comb_last_error return memory owned by the library.
 * Release it with comb_free, passing the same length, and with nothing else.
 * One NUL byte follows the text and is not counted in the length. A buffer
 * stays valid after its store is closed. Whenever these functions return no
 * text, including on failure, they set *out to NULL and *out_len to 0.
 *
 * THREADS. Every function may be called from any thread. Calls on one store
 * run one at a time, in no promised order; different stores are independent.
 * comb_close is the exception: no other call on that store may be running or
 * start afterwards. The library starts no threads and installs no signal
 * handlers.
 *
 * ERRORS. Functions returning int return a comb_code. A mistake inside a
 * message is not a failure of the call: comb_handle returns COMB_OK and the
 * response describes it, as a JSON-RPC error or a tool result with isError.
 *
 * Hand-written. Every declaration here has a matching export in
 * core/src/capi/. Change both together and bump COMB_ABI_VERSION (and
 * abi_version in core/build.zig) on any incompatible change.
 */
#ifndef COMB_H
#define COMB_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The ABI this header describes. Compare with comb_abi_version() at load
 * time; refuse to run on a mismatch. */
#define COMB_ABI_VERSION 1u

/* Return codes. The numbers never change. Later versions may add codes, so
 * treat one you do not know as a failure. */
typedef enum comb_code {
    /* Success. */
    COMB_OK = 0,
    /* A required pointer was NULL. */
    COMB_ERR_INVALID_ARGUMENT = 1,
    /* Memory ran out. If it did while a tool was writing a note, the note may
     * have been written. */
    COMB_ERR_OUT_OF_MEMORY = 2,
    /* The config is not valid JSON, or a field is missing, unknown or wrong. */
    COMB_ERR_INVALID_CONFIG = 3,
    /* The disk root does not exist or is not a directory. */
    COMB_ERR_ROOT_NOT_FOUND = 4,
    /* Permission to open the disk root was denied. */
    COMB_ERR_ACCESS_DENIED = 5,
    /* The store could not be opened for any other reason. */
    COMB_ERR_OPEN_FAILED = 6,
    /* A bug in libcomb. */
    COMB_ERR_INTERNAL = 7
} comb_code;

/* An open store. Opaque. */
typedef struct comb_store comb_store;

/*
 * Opens a store. The config is one JSON object:
 *
 *     {"backend": "disk", "root": "/path/to/vault", "read_only": false}
 *
 *     {"backend": "memory", "read_only": false, "notes": [
 *       {"key": "a.md", "body": "# A\n", "modified": 1700000000000000000}]}
 *
 *   backend    required: "disk" or "memory"
 *   root       required for disk: an existing directory; a relative path
 *              starts at the working directory
 *   notes      required for memory: the notes to start with, possibly none;
 *              modified is an integer, in nanoseconds since the Unix epoch
 *   read_only  optional, default false: refuse writes and hide the tools that
 *              write
 *
 * Any other field is an error.
 *
 * On success *out is the store. On failure *out is either NULL or a handle
 * that only holds the error: read it with comb_last_error, then close it.
 * Every other call on such a handle returns the code comb_open returned. So
 * always pass *out to comb_close, whatever comb_open returned.
 */
int comb_open(const char *config_json, size_t len, comb_store **out);

/* Closes a store and frees it. NULL is ignored. The handle must not be used
 * again. */
void comb_close(comb_store *s);

/*
 * Handles one JSON-RPC message. On COMB_OK, *out is the response, to be
 * released with comb_free. If *out_len is 0 there is no response, because the
 * message was a notification; *out is then NULL.
 *
 * Text that is empty, not JSON or not UTF-8 gets a JSON-RPC parse error as its
 * response. No initialize message is needed before calling tools.
 */
int comb_handle(comb_store *s, const char *req, size_t req_len,
                char **out, size_t *out_len);

/* Releases a buffer returned by comb_handle or comb_last_error. len must be
 * the length returned with it. NULL is ignored. */
void comb_free(char *buf, size_t len);

/* Library version as a NUL-terminated semver string. Never freed. */
const char *comb_version(void);

/* ABI version of the loaded library. */
uint32_t comb_abi_version(void);

/* The name of a code as spelt in this header, such as
 * "COMB_ERR_INVALID_CONFIG", or "COMB_ERR_UNKNOWN" for a number that is not a
 * code. NUL-terminated, never NULL, never freed. */
const char *comb_strerror(int code);

/*
 * Explains the last failure on a store in a sentence for people, to be
 * released with comb_free. *out_len is 0 if nothing has failed. Successful
 * calls do not clear it, so ask only after a failure. If several threads share
 * the store, the failure may be another thread's.
 *
 * Failures of comb_last_error itself are not recorded. With s NULL it returns
 * COMB_ERR_INVALID_ARGUMENT; use comb_strerror for the code you have.
 */
int comb_last_error(comb_store *s, char **out, size_t *out_len);

#ifdef __cplusplus
}
#endif

#endif /* COMB_H */
