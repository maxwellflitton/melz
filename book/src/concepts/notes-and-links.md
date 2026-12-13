# Notes and Links

Comb works on a **vault**: a set of markdown notes that link to each other,
as Obsidian writes them. The notes are the nodes of a graph and the links are
its edges.

## A vault, a note, a path

A note is a markdown file. Its **path** is where it sits in the vault, with
`/` between folders:

```text
maths/eigenvalues.md
maths/determinants.md
projects/renderer.md
```

Tools take a path with or without `.md`, so `maths/eigenvalues` names the
first note. Files that do not end in `.md`, and anything in a folder whose
name starts with a dot (such as `.obsidian`), are not notes and are never
returned.

A note can begin with frontmatter, which holds its metadata:

```markdown
---
aliases: [eigenvector]
tags: [maths]
---
# Eigenvalues

A vector that a matrix only scales. Builds on [[determinants]].
```

Comb reads three things out of a note besides its text: the frontmatter, the
tags (from frontmatter and from `#tag` in the body), and the links.
[Note Format](../reference/note-format.md) has the exact rules.

## Links

A link is a name in double square brackets. It names a note, not a file
location, so moving a note to another folder does not break links to it.

| Written as | Links to |
|---|---|
| `[[determinants]]` | the note called `determinants` |
| `[[determinants\|the determinant]]` | the same note, shown as other text |
| `[[determinants#Properties]]` | a heading in that note |
| `[[maths/determinants]]` | the note at exactly that path |
| `![[determinants]]` | the same note, embedded |

Links inside code blocks and inline code are ignored.

## How a link finds its note

For a bare name such as `[[determinants]]`:

1. Comb looks for a note with that file name, ignoring case.
2. If several notes have it, one in the same folder as the linking note wins,
   then the one nearest the top of the vault.
3. If no file has that name, Comb looks for a note that lists it under
   `aliases`.

A name containing `/` is treated as a path and must match one.

Take this note:

```markdown
# Renderer

Uses [[eigenvector]] decomposition and [[quaternions]].
```

`get_note` reports where each link leads:

```json
"links": [
  {"raw": "eigenvector", "resolved": "maths/eigenvalues.md"},
  {"raw": "quaternions", "resolved": null}
]
```

`eigenvector` matched an alias. Nothing is called `quaternions`, so that link
is **unresolved**: it is reported with `null`, never dropped. An unresolved
link is often a note waiting to be written.

## Backlinks

A backlink is a link seen from the other end. `backlinks` on
`maths/eigenvalues` returns `projects/renderer.md`, because the renderer note
links to it.

Backlinks are what make the vault a graph a model can walk: from any note it
can go forwards along its links and backwards along its backlinks, reading
only titles until it finds the note worth opening.

## Keeping the graph healthy

`link_report` audits a folder or the whole vault and lists three things:

- **unresolved** links, which match no note
- **ambiguous** links, where a bare name matches several notes
- **orphans**, notes with no link in or out

Comb works links out from the notes each time it is asked. There is no
separate index, so nothing can fall out of step with the files.

See [Tools](../reference/tools.md) for the full result of each call.
