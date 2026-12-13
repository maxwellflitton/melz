/*
 * Runs the conformance cases through the C API, then checks from C what a
 * wrapper relies on: error codes, failed opens, and sharing a store between
 * threads.
 *
 *     capi-test <directory of case files>
 *
 * The case format is documented in the book under Reference, Conformance Suite.
 */
#include <comb.h>

#include <dirent.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "json.h"

static int failures = 0;

#define CHECK(condition)                                                      \
    do {                                                                      \
        if (!(condition)) {                                                   \
            fprintf(stderr, "%s:%d: failed: %s\n", __FILE__, __LINE__, #condition); \
            failures++;                                                       \
        }                                                                     \
    } while (0)

/* Conformance */

static char *read_file(const char *path, size_t *len) {
    FILE *file = fopen(path, "rb");
    if (!file) return NULL;
    size_t capacity = 1 << 16;
    char *bytes = malloc(capacity);
    *len = 0;
    while (bytes) {
        *len += fread(bytes + *len, 1, capacity - *len, file);
        if (*len < capacity) break;
        char *more = realloc(bytes, capacity *= 2);
        if (!more) free(bytes);
        bytes = more;
    }
    if (bytes) bytes[*len] = '\0';
    fclose(file);
    return bytes;
}

/* Like json_equal, but understands the placeholders in an expected response. */
static bool matches(const json *want, const json *got, const json *structured) {
    if (json_is(want, "{{since}}")) return got->type == JSON_STRING;
    if (json_is(want, "{{comb_version}}")) return json_is(got, comb_version());
    if (json_is(want, "{{structured}}")) {
        if (got->type != JSON_STRING || !structured) return false;
        json *text = json_parse(got->string, got->string_len);
        bool equal = text && json_equal(structured, text);
        json_free(text);
        return equal;
    }
    if (want->type != got->type || want->count != got->count) return false;
    if (want->type == JSON_ARRAY) {
        for (const json *x = want->first, *y = got->first; x; x = x->next, y = y->next)
            if (!matches(x, y, structured)) return false;
        return true;
    }
    if (want->type == JSON_OBJECT) {
        for (const json *x = want->first; x; x = x->next) {
            const json *y = json_get(got, x->name);
            if (!y || !matches(x, y, structured)) return false;
        }
        return true;
    }
    return json_equal(want, got);
}

static bool run_step(comb_store *store, const json *request, const json *want) {
    char *out;
    size_t out_len;
    if (!request || !want) return false;
    if (comb_handle(store, request->source, request->source_len, &out, &out_len) != COMB_OK) return false;
    if (out_len == 0) return out == NULL && want->type == JSON_NULL;

    json *got = json_parse(out, out_len);
    bool ok = got && matches(want, got, json_get(json_get(got, "result"), "structuredContent"));
    if (!ok) fprintf(stderr, "got: %.2000s\n", out);
    json_free(got);
    comb_free(out, out_len);
    return ok;
}

static bool run_case(const char *path) {
    size_t len = 0;
    char *text = read_file(path, &len);
    json *root = text ? json_parse(text, len) : NULL;
    const json *config = json_get(root, "config");
    const json *steps = json_get(root, "steps");
    bool ok = config && steps && steps->count > 0;
    if (ok) {
        comb_store *store;
        int code = comb_open(config->source, config->source_len, &store);
        ok = code == COMB_OK;
        if (!ok) fprintf(stderr, "%s: comb_open: %s\n", path, comb_strerror(code));
        int number = 1;
        for (const json *step = ok ? steps->first : NULL; step; step = step->next, number++) {
            if (run_step(store, json_get(step, "request"), json_get(step, "response"))) continue;
            fprintf(stderr, "%s: step %d failed\n", path, number);
            ok = false;
        }
        comb_close(store);
    } else {
        fprintf(stderr, "%s: not a case file\n", path);
    }
    json_free(root);
    free(text);
    return ok;
}

static void test_conformance(const char *directory) {
    DIR *dir = opendir(directory);
    int cases = 0;
    const struct dirent *entry;
    while (dir && (entry = readdir(dir))) {
        size_t len = strlen(entry->d_name);
        char path[4096];
        if (len < 5 || strcmp(entry->d_name + len - 5, ".json") != 0) continue;
        snprintf(path, sizeof path, "%s/%s", directory, entry->d_name);
        cases++;
        if (!run_case(path)) failures++;
    }
    if (dir) closedir(dir);
    CHECK(cases > 0);
}

/* The rest of the API */

static const char memory_config[] = "{\"backend\":\"memory\",\"notes\":[]}";

static comb_store *open_memory(void) {
    comb_store *store;
    CHECK(comb_open(memory_config, strlen(memory_config), &store) == COMB_OK);
    return store;
}

static void test_codes(void) {
    CHECK(comb_abi_version() == COMB_ABI_VERSION);
    CHECK(strlen(comb_version()) > 0);
#define CHECK_NAME(code) CHECK(strcmp(comb_strerror(code), #code) == 0)
    CHECK_NAME(COMB_OK);
    CHECK_NAME(COMB_ERR_INVALID_ARGUMENT);
    CHECK_NAME(COMB_ERR_OUT_OF_MEMORY);
    CHECK_NAME(COMB_ERR_INVALID_CONFIG);
    CHECK_NAME(COMB_ERR_ROOT_NOT_FOUND);
    CHECK_NAME(COMB_ERR_ACCESS_DENIED);
    CHECK_NAME(COMB_ERR_OPEN_FAILED);
    CHECK_NAME(COMB_ERR_INTERNAL);
    CHECK(strcmp(comb_strerror(-1), "COMB_ERR_UNKNOWN") == 0);
}

static void test_errors(void) {
    char *out;
    size_t out_len;
    comb_store *store;
    const char config[] = "{\"backend\":\"disk\",\"root\":\"no/such/dir\"}";

    CHECK(comb_open(config, strlen(config), &store) == COMB_ERR_ROOT_NOT_FOUND);
    CHECK(comb_last_error(store, &out, &out_len) == COMB_OK);
    CHECK(out && out_len == strlen(out) && strcmp(out, "root does not exist: no/such/dir") == 0);
    comb_free(out, out_len);
    CHECK(comb_handle(store, "{}", 2, &out, &out_len) == COMB_ERR_ROOT_NOT_FOUND);
    comb_close(store);

    CHECK(comb_open(NULL, 1, &store) == COMB_ERR_INVALID_ARGUMENT);
    CHECK(store == NULL);
    CHECK(comb_handle(NULL, "{}", 2, &out, &out_len) == COMB_ERR_INVALID_ARGUMENT);
    CHECK(out == NULL && out_len == 0);
    CHECK(comb_last_error(NULL, &out, &out_len) == COMB_ERR_INVALID_ARGUMENT);
    comb_close(NULL);
    comb_free(NULL, 0);
}

enum { THREADS = 8, WRITES = 25 };

typedef struct {
    comb_store *store;
    int number;
    int failed;
} worker;

/* On a thread of the platform's default stack size, which is small on some. */
static void *write_notes(void *argument) {
    worker *w = argument;
    for (int i = 0; i < WRITES; i++) {
        char request[256];
        char *out;
        size_t out_len;
        int len = snprintf(request, sizeof request,
                           "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"write_note\","
                           "\"arguments\":{\"path\":\"%d/%d.md\",\"content\":\"text\"}}}",
                           w->number, i);
        if (comb_handle(w->store, request, (size_t)len, &out, &out_len) != COMB_OK || out_len == 0) {
            w->failed++;
            continue;
        }
        comb_free(out, out_len);
    }
    return NULL;
}

static void test_threads(void) {
    comb_store *store = open_memory();
    pthread_t threads[THREADS];
    worker workers[THREADS];
    for (int i = 0; i < THREADS; i++) {
        workers[i] = (worker){store, i, 0};
        CHECK(pthread_create(&threads[i], NULL, write_notes, &workers[i]) == 0);
    }
    for (int i = 0; i < THREADS; i++) {
        pthread_join(threads[i], NULL);
        CHECK(workers[i].failed == 0);
    }

    const char request[] =
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\","
        "\"params\":{\"name\":\"link_report\",\"arguments\":{}}}";
    char *out;
    size_t out_len;
    CHECK(comb_handle(store, request, strlen(request), &out, &out_len) == COMB_OK);
    json *response = json_parse(out, out_len);
    const json *checked = json_get(json_get(json_get(response, "result"), "structuredContent"), "notes_checked");
    CHECK(checked && strtol(checked->source, NULL, 10) == THREADS * WRITES);
    json_free(response);
    comb_free(out, out_len);
    comb_close(store);
}

/* A library must leave the signal handling of its host alone. */
static void test_signals(void) {
#ifdef SIGPIPE
    struct sigaction before, during;
    sigaction(SIGPIPE, NULL, &before);
    comb_store *store = open_memory();
    sigaction(SIGPIPE, NULL, &during);
    CHECK(before.sa_handler == during.sa_handler);
    comb_close(store);
#endif
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s <directory of case files>\n", argv[0]);
        return 2;
    }
    test_conformance(argv[1]);
    test_codes();
    test_errors();
    test_threads();
    test_signals();
    if (failures > 0) fprintf(stderr, "%d failed\n", failures);
    return failures > 0;
}
