# Tools

The engine exposes nine read tools and two write tools. Their exact `tools/list`
definitions are in `core/tests/conformance/tools.json`, and
`tools.read_only.json` is the list for a read-only store. Names, descriptions
and input schemas are those of the Python Hive Mind server, apart from the
changes listed in [Decisions](decisions.md).

Protocol version: **2025-11-25**. The engine also accepts `2025-06-18`.

## Rules for every tool

### Results

A successful call returns the same value twice, as `structuredContent` and as
JSON text:

```json
{"content": [{"type": "text", "text": "{\"path\":\"a.md\", ...}"}],
 "structuredContent": {"path": "a.md", "...": "..."},
 "isError": false}
```

Every field in the shapes below is always present. An absent value is `null`,
never omitted.

A call that fails returns `isError: true`, no `structuredContent`, and one text
block: `Error executing tool <name>: <message>`.

### Errors

| Situation | Response |
|---|---|
| Tool fails: missing note, bad value, version conflict | result with `isError: true` |
| Missing or wrongly typed argument | result with `isError: true`, message `invalid arguments: ...` |
| Unknown tool, or a write tool on a read-only store | error `-32602`, data `Unknown tool: <name>` |
| `params` or `arguments` not an object, `name` not a string | error `-32602` |
| Unknown method | error `-32601` |

The argument messages are `` `x` is required ``, `` `x` must be a string ``,
`` `x` must be a string or null ``, `` `x` must be an integer `` and
`` `x` must be a boolean ``. Only the first bad argument is reported, in schema
order.

### Arguments

- Unknown arguments are ignored.
- An integer may also be sent as a number with no fraction (`2.0`) or a decimal
  string (`"2"`). A boolean may be `"true"` or `"false"`. Models often send these.
- `null` is accepted only where the schema allows it, and means the same as
  leaving the argument out.
- Out-of-range numbers are clamped, not refused.

### Paths

Paths are relative to the vault and use `/`. On input, `\` is read as `/`, and
empty and `.` segments are dropped, so `./a//b/` means `a/b`. These are refused:
a leading `/` or drive letter, a NUL byte, and any segment starting with `.`
(including `..`).

A **note** is a key ending in `.md` (lower case) with no segment starting with
`.`. Other keys are invisible. A note path may leave out `.md`: the exact key is
tried first, then the key with `.md` added. Matching is case-sensitive.

A **directory** exists if some key with no dot segment lies under it. The root
`""` always exists.

| Input problem | `get_note`, `get_outline`, `backlinks` | `browse`, `get_notes` | `search`, `search_meta`, `recent_changes`, `link_report` |
|---|---|---|---|
| Nothing there | `note not found: X` | `directory not found: X` | `path not found: X` |
| Refused path | `note not found: X` | `directory not found: X` | `invalid path: 'X' (reason)` |

`X` is the path as the caller sent it. Where it is quoted, it is quoted as
Python's `repr` would: single quotes, or double quotes if it contains a single
quote. The reasons are `absolute paths are not allowed: 'X'`,
`path component not allowed: '..'` (naming the segment) and
`path contains a NUL byte`.

A *scope* (the `path` of `search`, `search_meta`, `recent_changes` and
`link_report`) is a directory subtree, a single note, or `""` for everything.

### Sizes, order and times

- "Characters" are Unicode code points, not bytes.
- Paths sort by code point. "By name" means by the last segment, lower-cased.
- `modified` is the storage backend's modified time in UTC, printed as
  `2026-09-20T09:00:00+00:00`, with six more digits (`.123456`) when the
  microseconds are not zero. Nanoseconds are cut off in print, but notes are
  sorted by the full value.
- `modified_source` and `source` are always `"mtime"`.

### Notes, titles and links

The body is the text after the frontmatter, with surrounding whitespace removed.
The title is the frontmatter `title` if it is a non-blank string, else the file
name without `.md`. A link's `raw` is its target without the heading, block or
display text. It `resolved` to a note path, or `null`:

- A target with `/` is a vault path (`.md` optional), matched exactly and then
  ignoring case.
- A bare name matches file names, ignoring case. Of several matches, one in the
  linking note's directory wins; then the fewest `/`, the shortest path, and the
  first in order.
- A bare name that matches no file name is looked up in the notes' frontmatter
  `aliases`, ignoring case, with the same choice between several matches. File
  names always come first, and a target with `/` is never an alias.

## browse

Lists the subdirectories and notes in a directory.

| Input | Type | Default | |
|---|---|---|---|
| `path` | string | `""` | directory |
| `depth` | integer | `1` | clamped to 1..3 |

```text
{path, dirs: [{path, note_count, children}], notes: [{path, title, modified}], truncated, hint}
```

`note_count` counts notes at any depth; directories with none are left out.
`children` is `null`, or this same shape when `depth` allows. Both lists are
sorted by name.

**Limit:** 200 entries per listing, directories first. When cut, `truncated` is
true and `hint` is `listing capped at 200 entries; browse a subdirectory to see the rest`.

## get_note

Returns one note, or one section of it.

| Input | Type | Default | |
|---|---|---|---|
| `path` | string | required | note |
| `section` | string or null | `null` | heading name |

```text
{path, title, frontmatter, tags, links: [{raw, resolved}], backlink_count,
 body, modified, modified_source, section, section_of}
```

`tags` are lower-case, sorted and unique, from frontmatter and body. Dates in
`frontmatter` become ISO 8601 strings.

With `section`, surrounding spaces and leading `#` are ignored. It matches a
heading's anchor ignoring case, then a slug. `body` is that section with
trailing whitespace removed, `section` is the heading's anchor and `section_of`
is the length of the whole body. Other fields still describe the whole note.
Without it, both are `null`.

**Limit:** a body over 60,000 characters is cut at the last newline before the
limit (or at the limit if there is none), then `\n\n[truncated: N more chars]`
is added. This applies to sections too.

**Errors:** `note not found: X`; `note has no headings`;
`section "S" not found in P; headings: A, B, C`, which lists up to 30 distinct
anchors, then `…`.

## get_outline

Returns a note's headings without its body.

| Input | Type | Default |
|---|---|---|
| `path` | string | required |

```text
{path, title, headings: [{level, text, anchor, slug, chars}], truncated, hint}
```

`chars` is the size of the heading's section, subsections included.

**Limit:** 300 headings, with hint
`outline capped at 300 headings; call get_note for the rest`. A note with no
headings has hint `note has no headings; call get_note for the body (N chars)`.

## get_notes

Returns every note directly in a directory.

| Input | Type | Default | |
|---|---|---|---|
| `path` | string | required | directory |
| `max_notes` | integer | `20` | clamped to 1..40 |
| `include_body` | boolean | `true` | `false` gives `body: ""` |

```text
{path, count, notes: [...], warning}
```

Each entry has the `get_note` shape. Notes are sorted by name.

**Limits:**

- More than `max_notes` notes: every note is listed, but only as
  `{path, title, modified, modified_source}`, and `warning` is
  `directory has C notes (> max_notes=M); returning titles only. Call get_note on the ones you need or raise max_notes (cap 40).`
- Bodies totalling over 200,000 characters: the largest are emptied, one at a
  time, until the total fits, and `warning` is
  `total body size exceeded 200000 chars; bodies omitted for P1, P2. Call get_note on those individually.`

## backlinks

Lists the notes that link to a note. A note's links to itself do not count.

| Input | Type | Default |
|---|---|---|
| `path` | string | required |

```text
{path, count, results: [{path, title}], truncated}
```

Sorted by path. **Limit:** 200 results; `count` is always the full total.

## search

Full-text search. Every term must appear in the title, a tag or the body,
ignoring case.

| Input | Type | Default | |
|---|---|---|---|
| `query` | string | required | split on whitespace; repeats dropped |
| `path` | string | `""` | scope |
| `limit` | integer | `20` | clamped to 1..50 |

```text
{query, path, total_matches, results: [{path, title, score, snippets}]}
```

`query` and `path` are echoed as sent. Each term scores 100 if in the title, 30
if inside any tag, plus its count in the body, up to 20. Results sort by score,
highest first, then path.

**Snippets:** at most 3, from the body with every run of whitespace turned into
one space. They are taken from each term's first hit, then each term's second,
and so on, skipping any that would overlap. Each is a window of about 200
characters around the hit, trimmed to whole words, with `…` on a cut end.

**Errors:** `query must contain at least one non-whitespace term`.

## search_meta

Finds notes by tag or frontmatter field.

| Input | Type | Default | |
|---|---|---|---|
| `tag` | string or null | `null` | leading `#` and case ignored; matches nested tags |
| `field` | string or null | `null` | frontmatter key, any case |
| `value` | string or null | `null` | needs `field`; equals the value or a list item, any case |
| `path` | string | `""` | scope |
| `limit` | integer | `50` | clamped to 1..100 |

```text
{total_matches, results: [{path, title, tags}]}
```

Sorted by lower-cased title, then path. Non-string values are compared as
Python prints them (`2`, `4.5`, `True`, `None`).

**Errors:** exactly one of `tag` and `field` must be given, else
`invalid arguments: give exactly one of ...`; a tag that is only `#` or spaces
gives `empty tag: give exactly one of ...`. The full wording is in
`cases/search_meta_basic.json`.

## recent_changes

Lists notes, newest first.

| Input | Type | Default | |
|---|---|---|---|
| `since` | string or null | `null` | lower bound, inclusive |
| `path` | string | `""` | scope |
| `limit` | integer | `50` | clamped to 1..200 |

```text
{since, path, total, results: [{path, title, modified, source}], truncated, hint}
```

`since` takes, with surrounding spaces ignored:

- a date, `2026-09-20`, meaning midnight UTC;
- a date and time, `2026-09-20T09:00:00`, with `T` or a space, up to six decimal
  places, and `Z`, `+02:00` or nothing (UTC);
- a span before now, `24h`, `7d` or `2w`, in either case.

The result's `since` is the resolved UTC time, or `null`. Equal times sort by
path.

**Limit:** when more notes match than `limit`, `truncated` is true and `hint` is
`raise limit or narrow path/since`. `total` is the full count.

**Errors:** `invalid since: 'X'; use ...` (full wording in
`cases/recent_changes_basic.json`).

## link_report

Reports unresolved links, orphans and ambiguous links.

| Input | Type | Default | |
|---|---|---|---|
| `path` | string | `""` | scope |
| `limit` | integer | `100` | clamped to 1..500 |

```text
{path, notes_checked,
 unresolved: [{in_note, title, link}],
 orphans:    [{path, title}],
 ambiguous:  [{in_note, link, candidates}],
 counts: {unresolved, orphans, ambiguous}, truncated, hint}
```

An orphan has no resolved link to another note and no link from one, judged
across the whole vault. An ambiguous link is a bare name or alias matching several notes;
it still resolves. Rows are ordered by note path, then link text; `candidates`
are sorted.

**Limit:** `limit` applies to each list separately; `counts` are full totals.
When any list is cut, `hint` is `narrow path or raise limit`.

## write_note

Creates or replaces a note. Hidden on a read-only store.

| Input | Type | Default | |
|---|---|---|---|
| `path` | string | required | must end in `.md` |
| `content` | string | required | stored exactly as given |
| `expected_version` | string or null | `null` | write only if the note is at this version |

```text
{path, version, created}
```

`path` is the normalised path. A version is an opaque string. Without
`expected_version` the write is unconditional. The read tools do not return
versions, so a caller gets one from an earlier `write_note` or from a conflict
message.

**Errors:**

- `version conflict: P is at version V, not E; read the note again and retry`
- `version conflict: P does not exist; omit expected_version to create it`
- `invalid path: 'X' (a note path must end in .md)`, or a refused path as above

## delete_note

Deletes a note. Links to it become unresolved. Hidden on a read-only store.

| Input | Type | Default | |
|---|---|---|---|
| `path` | string | required | must end in `.md` |
| `expected_version` | string or null | `null` | delete only if the note is at this version |

```text
{path, deleted}
```

**Errors:** `note not found: X` if there is no such note, whatever version was
expected; otherwise the conflict and path errors of `write_note`.

## Not ported

The Python server's `sync_vault` tool and `vault://` resources belong to its git
deployment.
