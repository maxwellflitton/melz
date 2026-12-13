# Storage

A **store** is where a vault's notes are kept. You say which one when you
open Comb, and everything after that is the same whichever you chose.

## Opening a store

A store is opened from a small config. There are two backends.

**Disk** is a folder of markdown files, such as an existing Obsidian vault:

```json
{"backend": "disk", "root": "/path/to/notes"}
```

**Memory** holds notes in the process and starts with the notes you give it.
Nothing is saved when it closes. It is for tests, and for places with no
disk, such as a browser:

```json
{"backend": "memory", "notes": [
  {"key": "a.md", "body": "# A\n", "modified": 1700000000000000000}]}
```

[Store config](../reference/c-api.md#store-config) lists every field.

## Named text, not a filesystem

To Comb a store is a set of named pieces of text. The name is the note's
path, and it is called a **key**: `maths/eigenvalues.md`. A store can read a
key, write one, delete one and list them.

Folders are not stored. A folder exists because some key begins with its
name. That keeps the storage interface small enough that a database or an
object store could sit behind it later, where there are no real directories.

On disk, Comb stays inside the root folder. A key that is absolute, contains
`..`, or leads out of the root through a symlink is refused.

## Writes do not corrupt notes

On disk, a write goes to a temporary file first and is then moved over the
note in one step. If anything fails part-way, the old note is untouched. A
reader never sees half a note.

`write_note` stores exactly the text it is given. Comb does not reformat
notes.

## Versions

Every note has a **version**: a short opaque string that changes whenever the
content changes. It lets a writer say "replace this note only if it is still
the one I read".

`write_note` and `delete_note` take an optional `expected_version`:

| `expected_version` | What happens |
|---|---|
| left out | The write always goes through |
| a version | The write goes through only if the note is still at that version |

If the note has changed, nothing is written and the call fails with a message
that carries the current version:

```text
version conflict: maths/determinants.md is at version d1642ae5…, not abc;
read the note again and retry
```

The model, or your program, then reads the note again and decides what to do.
This is how two writers avoid silently overwriting each other.

Two things to know:

- A version comes back from `write_note` and from a conflict message. The
  read tools do not return one.
- The check is safe between callers sharing one open store. Comb does not
  lock between processes, so another program writing the same file at the
  same instant can still win. See
  [Locking](../reference/storage-backends.md#locking).

## Read-only stores

Add `"read_only": true` to the config and the store refuses every write. The
two write tools are also removed from the tool list, so a model is never
offered them.

Use it whenever a model only needs to read. It is the simplest way to be
sure your notes come back unchanged.

[Storage Backends](../reference/storage-backends.md) has the full rules for
each backend.
