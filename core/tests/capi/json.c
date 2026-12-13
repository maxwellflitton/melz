#include "json.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const char *at;
    const char *end;
} reader;

static void *allocate(size_t size) {
    void *memory = calloc(1, size);
    if (!memory) {
        fputs("out of memory\n", stderr);
        exit(2);
    }
    return memory;
}

static void skip_space(reader *r) {
    while (r->at < r->end && (*r->at == ' ' || *r->at == '\t' || *r->at == '\n' || *r->at == '\r')) r->at++;
}

static bool take(reader *r, const char *word) {
    size_t len = strlen(word);
    if ((size_t)(r->end - r->at) < len || memcmp(r->at, word, len) != 0) return false;
    r->at += len;
    return true;
}

static bool hex4(reader *r, unsigned *out) {
    if (r->end - r->at < 4) return false;
    *out = 0;
    for (int i = 0; i < 4; i++) {
        char c = *r->at++;
        unsigned digit;
        if (c >= '0' && c <= '9') digit = (unsigned)(c - '0');
        else if (c >= 'a' && c <= 'f') digit = (unsigned)(c - 'a') + 10;
        else if (c >= 'A' && c <= 'F') digit = (unsigned)(c - 'A') + 10;
        else return false;
        *out = *out * 16 + digit;
    }
    return true;
}

static size_t encode_utf8(unsigned code, char *out) {
    if (code < 0x80) {
        out[0] = (char)code;
        return 1;
    }
    if (code < 0x800) {
        out[0] = (char)(0xC0 | code >> 6);
        out[1] = (char)(0x80 | (code & 0x3F));
        return 2;
    }
    if (code < 0x10000) {
        out[0] = (char)(0xE0 | code >> 12);
        out[1] = (char)(0x80 | (code >> 6 & 0x3F));
        out[2] = (char)(0x80 | (code & 0x3F));
        return 3;
    }
    out[0] = (char)(0xF0 | code >> 18);
    out[1] = (char)(0x80 | (code >> 12 & 0x3F));
    out[2] = (char)(0x80 | (code >> 6 & 0x3F));
    out[3] = (char)(0x80 | (code & 0x3F));
    return 4;
}

/* On failure *out may hold memory; it is freed with the value it belongs to. */
static bool read_string(reader *r, char **out, size_t *out_len) {
    if (!take(r, "\"")) return false;
    const char *close = r->at;
    while (close < r->end && *close != '"') close += *close == '\\' ? 2 : 1;
    if (close >= r->end) return false;

    /* Unescaped text is never longer than its source. */
    char *text = *out = allocate((size_t)(close - r->at) + 1);
    size_t len = 0;
    while (r->at < close) {
        char c = *r->at++;
        if ((unsigned char)c < 0x20) return false;
        if (c != '\\') {
            text[len++] = c;
            continue;
        }
        switch (*r->at++) {
        case '"': text[len++] = '"'; break;
        case '\\': text[len++] = '\\'; break;
        case '/': text[len++] = '/'; break;
        case 'b': text[len++] = '\b'; break;
        case 'f': text[len++] = '\f'; break;
        case 'n': text[len++] = '\n'; break;
        case 'r': text[len++] = '\r'; break;
        case 't': text[len++] = '\t'; break;
        case 'u': {
            unsigned code, low;
            if (!hex4(r, &code)) return false;
            if (code >= 0xD800 && code < 0xDC00) {
                if (!take(r, "\\u") || !hex4(r, &low) || low < 0xDC00 || low > 0xDFFF) return false;
                code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
            }
            len += encode_utf8(code, text + len);
            break;
        }
        default: return false;
        }
    }
    r->at++;
    *out_len = len;
    return true;
}

static bool read_number(reader *r) {
    const char *start = r->at;
    while (r->at < r->end && *r->at && strchr("+-.eE0123456789", *r->at)) r->at++;
    return r->at > start;
}

static bool read_value(reader *r, json *value);

static bool read_members(reader *r, json *value, const char *close) {
    json **link = &value->first;
    r->at++;
    skip_space(r);
    if (take(r, close)) return true;
    for (;;) {
        json *member = *link = allocate(sizeof *member);
        link = &member->next;
        value->count++;
        skip_space(r);
        if (value->type == JSON_OBJECT) {
            if (!read_string(r, &member->name, &member->name_len)) return false;
            skip_space(r);
            if (!take(r, ":")) return false;
        }
        if (!read_value(r, member)) return false;
        if (take(r, close)) return true;
        if (!take(r, ",")) return false;
    }
}

static bool read_value(reader *r, json *value) {
    bool ok;
    skip_space(r);
    if (r->at == r->end) return false;
    value->source = r->at;
    switch (*r->at) {
    case '{':
        value->type = JSON_OBJECT;
        ok = read_members(r, value, "}");
        break;
    case '[':
        value->type = JSON_ARRAY;
        ok = read_members(r, value, "]");
        break;
    case '"':
        value->type = JSON_STRING;
        ok = read_string(r, &value->string, &value->string_len);
        break;
    case 'n':
        value->type = JSON_NULL;
        ok = take(r, "null");
        break;
    case 't':
    case 'f':
        value->type = JSON_BOOL;
        value->boolean = *r->at == 't';
        ok = take(r, value->boolean ? "true" : "false");
        break;
    default:
        value->type = JSON_NUMBER;
        ok = read_number(r);
    }
    value->source_len = (size_t)(r->at - value->source);
    skip_space(r);
    return ok;
}

json *json_parse(const char *text, size_t len) {
    reader r = {text, text + len};
    json *value = allocate(sizeof *value);
    if (read_value(&r, value) && r.at == r.end) return value;
    json_free(value);
    return NULL;
}

void json_free(json *value) {
    while (value) {
        json *next = value->next;
        json_free(value->first);
        free(value->string);
        free(value->name);
        free(value);
        value = next;
    }
}

static json *find(const json *value, const char *name, size_t len) {
    for (json *member = value->first; member; member = member->next)
        if (member->name_len == len && memcmp(member->name, name, len) == 0) return member;
    return NULL;
}

json *json_get(const json *value, const char *name) {
    return value && value->type == JSON_OBJECT ? find(value, name, strlen(name)) : NULL;
}

bool json_is(const json *value, const char *string) {
    return value && value->type == JSON_STRING && value->string_len == strlen(string) &&
           memcmp(value->string, string, value->string_len) == 0;
}

static bool is_integer(const json *number) {
    for (size_t i = 0; i < number->source_len; i++)
        if (strchr(".eE", number->source[i])) return false;
    return true;
}

bool json_equal(const json *a, const json *b) {
    if (a->type != b->type) return false;
    switch (a->type) {
    case JSON_NULL: return true;
    case JSON_BOOL: return a->boolean == b->boolean;
    case JSON_NUMBER:
        /* Integers by their digits, because a double cannot hold them all. */
        if (is_integer(a) || is_integer(b))
            return a->source_len == b->source_len && memcmp(a->source, b->source, a->source_len) == 0;
        return strtod(a->source, NULL) == strtod(b->source, NULL);
    case JSON_STRING:
        return a->string_len == b->string_len && memcmp(a->string, b->string, a->string_len) == 0;
    case JSON_ARRAY:
        if (a->count != b->count) return false;
        for (const json *x = a->first, *y = b->first; x; x = x->next, y = y->next)
            if (!json_equal(x, y)) return false;
        return true;
    case JSON_OBJECT:
        if (a->count != b->count) return false;
        for (const json *x = a->first; x; x = x->next) {
            const json *y = find(b, x->name, x->name_len);
            if (!y || !json_equal(x, y)) return false;
        }
        return true;
    }
    return false;
}
