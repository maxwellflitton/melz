# Note Format

A note is a markdown file as Obsidian writes it. This page says what Comb reads
out of one. Any file loads: text that breaks a rule is treated as ordinary text,
never as an error.

## Text

- Notes are UTF-8. Invalid bytes are read as `U+FFFD`.
- `\r\n` and `\r` are read as `\n`.
- The **body** is the note without its frontmatter and without whitespace at
  either end.

This applies to reading. Writing a note stores the text exactly as given.

## Frontmatter

Frontmatter is YAML between two lines of three or more dashes. The first must be
the first line of the note that is not blank.

```yaml
---
title: Bézier curves
aliases: [Bezier, Bézier]
tags:
  - math/geometry
created: 2026-01-31
---
```

Three fields have a meaning: `title`, `aliases` and `tags` (or `tag`). All
fields are returned with the note, in order. Field names are case-sensitive
here, and a repeated field keeps its last value.

### Values

| Written as | Read as |
|---|---|
| nothing, `~`, `null` | null |
| `true`, `yes`, `on`, `false`, `no`, `off` | boolean |
| `42`, `1_000`, `0x2A`, `0b101010`, `052` (octal) | integer |
| `1.5`, `1.0e+3`, `.inf`, `.nan` | float |
| `2026-01-31`, `2026-01-31 09:30:00` | date, or date and time, in ISO 8601 |
| `[a, b]`, or lines starting with `- ` | list, which may hold lists |
| `'text'`, `"text"`, `\|`, `>`, anything else | string |
| maps inside values, `&anchors`, `*aliases`, `!!types` | the source text, unchanged |

These are YAML 1.1 rules, as in the Python server, and some are surprising.
Quote a value to keep it as text:

- `12:30` is the integer 750, because YAML 1.1 reads it in base 60. `08:30` is a
  string.
- `yes` and `on` are booleans, so `tags: [on]` gives the tag `true`.
- `1e3` is a string: an exponent needs both a point and a sign.
- An integer that does not fit in 64 bits is a string.

### Frontmatter that cannot be read

| Problem | Result |
|---|---|
| No closing `---` | No frontmatter. All of the text is body |
| Invalid YAML | No frontmatter. All of the text is body, fences included |
| Valid YAML that is not a map, such as a list | No fields. The body starts after the fence |

Common causes of invalid YAML are an unquoted colon (`title: Part 1: Start`), an
unfilled template field (`date: {{date}}`), a value starting with `*`, `@` or a
backtick, and indenting with tabs. Nesting deeper than 64 levels also counts as
invalid, and so do `? ` keys.

## Title

1. The `title` field, if it is a string and not blank. `title: 2026` is a number,
   so it does not count; `title: "2026"` does.
2. Otherwise the file name without its extension.

The first heading is never used as the title.

## Aliases

`aliases` is a list, or a single value for one alias. A single value is not split
at commas. A link can name a note by an alias when no file has that name.

## Tags

Tags come from the `tags` and `tag` fields and from `#tag` in the body.

- In frontmatter, a string is split at commas and whitespace. List items are not
  split. A leading `#` is dropped.
- In the body, a tag starts with an ASCII letter, digit or `_`, and goes on with
  letters and digits of any script, `_`, `-` and `/`. The `#` may not directly
  follow a letter, digit, `_` or `/`, so URL fragments are not tags.
- Tags are made lowercase. Those made only of digits are dropped.
- Nested tags such as `math/geometry` stay whole.
- The result is sorted, without duplicates.

## Links

| Form | Meaning |
|---|---|
| `[[Target]]` | Link to a note |
| `[[Target\|shown]]` | Link shown as other text |
| `[[Target#Heading]]` | Link to a heading. `#A#B` is heading B under heading A |
| `[[Target#^id]]` | Link to a block |
| `[[#Heading]]` | Link within the same note |
| `![[Target]]` | Embed |

- A link is on one line and cannot contain `]`. An unclosed `[[` is ordinary text.
- Whitespace around each part is dropped. In a table, `[[Target\|shown]]` works
  with the backslash.
- An embed whose target has an extension other than `.md`, such as
  `![[diagram.svg]]`, is an attachment and not a link to a note. Anything after
  the last dot counts, so `![[v1.2 notes]]` is taken for an attachment too.
- Links in frontmatter are not read.
- Markdown links, `[text](note.md)`, are not links between notes.

Reading a note does not say where its links lead. That needs the other notes;
see [MCP Tools](tools.md).

## Headings and sections

A heading is one to six `#`, a space or tab, and text, from the start of a line.
Underlined headings are not recognised. Closing `#`s are dropped.

| Part | Rule |
|---|---|
| Text | Without `**`, `__`, `~~`, `==` and backticks. Links become their shown text |
| Anchor | Same as the text. This is what goes after `#` in a link |
| Slug | Lowercase `a-z` and `0-9`, with `-` for spaces; all else is dropped, accented letters included. Repeats get `-1`, `-2` |
| Size | Characters from the heading to the end of its section |

A section runs to the next heading of the same or a higher level, so it includes
its subsections. Asking for a section by name finds the first heading whose
anchor matches, ignoring case, or else the first whose slug does.

## Where things are ignored

| | Links | Tags | Headings |
|---|---|---|---|
| Fenced code (```` ``` ```` or `~~~`) | ignored | ignored | ignored |
| `` `inline code` `` | ignored | ignored | read |
| `$$` blocks | read | ignored | ignored |
| `$inline math$` | read | ignored | read |
| Callouts and quotes (`> `) | read | read | ignored |

For links and tags, a fence starts at the beginning of a line and ends at the
next line that begins with the same fence. For headings, it may be indented by up
to three spaces, and the closing line must hold nothing but the fence. A fence
that is never closed runs to the end of the note.
