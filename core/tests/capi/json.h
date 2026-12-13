/* A small JSON reader for the C tests. Not part of libcomb. */
#ifndef COMB_TEST_JSON_H
#define COMB_TEST_JSON_H

#include <stdbool.h>
#include <stddef.h>

typedef enum { JSON_NULL, JSON_BOOL, JSON_NUMBER, JSON_STRING, JSON_ARRAY, JSON_OBJECT } json_type;

typedef struct json {
    json_type type;
    /* The value as it was written, inside the parsed text. */
    const char *source;
    size_t source_len;
    bool boolean;
    /* JSON_STRING: unescaped UTF-8, which may contain NUL. */
    char *string;
    size_t string_len;
    /* JSON_ARRAY, JSON_OBJECT: the members in order. */
    struct json *first;
    size_t count;
    /* As a member: the next one, and in an object the name. */
    struct json *next;
    char *name;
    size_t name_len;
} json;

/* NULL if the text is not exactly one JSON value. The text must outlive the
 * result, and have a NUL after it. */
json *json_parse(const char *text, size_t len);
void json_free(json *value);

/* NULL if value is NULL, not an object, or has no such member. */
json *json_get(const json *value, const char *name);
bool json_is(const json *value, const char *string);
/* Object members in any order, array items in order. 1 and 1.0 differ. */
bool json_equal(const json *a, const json *b);

#endif
