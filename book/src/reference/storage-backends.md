# Storage Backends

Comb reads and writes notes through one small interface. A backend only has to
store named text: links live inside the notes, so there is no index to keep in
step. Two backends ship in v1, **memory** and **disk**.

## The interface

`comb.storage.Storage` is a pointer plus a vtable, in the style of
`std.mem.Allocator`. Every operation takes a `std.Io`; those that return memory
also take an allocator.

| Operation | Returns |
|---|---|
| `read(io, gpa, key)` | `{ bytes, version, modified }`; the caller owns `bytes` |
| `write(io, key, bytes, expected)` | the new version |
| `delete(io, key, expected)` | nothing |
| `list(io, gpa, prefix)` | an iterator of `{ key, modified, size }` |

```zig
var disk = try comb.storage.Disk.open(io, "/path/to/vault");
defer disk.close(io);
const store = disk.storage();

var note = try store.read(io, gpa, "projects/comb.md");
defer note.deinit(gpa);

// Fails with error.VersionConflict if someone changed the note meanwhile.
_ = try store.write(io, "projects/comb.md", "# Comb\n", .{ .version = note.version });
```

`list` yields keys in ascending byte order. The prefix is a plain string
prefix: `proj` matches `projects/comb.md`. End it with `/` to mean a folder, or
leave it empty for everything. Entries stay valid until the iterator is
deinitialised.

### Versions and expectations

A version is an opaque token. Compare it only for equality, and only with
versions of the same key in the same store. `expected` says what state the key
must be in:

| `expected` | `write` | `delete` |
|---|---|---|
| `.any` | always writes | deletes whatever is there |
| `.must_not_exist` | only if the key is free | conflicts if the key exists |
| `.{ .version = v }` | only if the key exists at `v` | only if the key is at `v` |

A mismatch is `error.VersionConflict`, and nothing changes. Deleting a missing
key is always `error.NotFound`. Writing to a missing key with a version is a
`VersionConflict`.

### Modified times

`modified` is in nanoseconds since the Unix epoch and is supplied by the
backend. It is for showing people when a note changed. It is not a version.

### Errors

| Error | Meaning |
|---|---|
| `InvalidKey` | The key breaks a rule below, or the backend cannot represent it |
| `NotFound` | Nothing is stored under the key |
| `VersionConflict` | The stored version is not the expected one |
| `EscapesRoot` | The key leads outside the store through a link |
| `PathConflict` | Something that is not a note is in the way of a write |
| `AccessDenied` | Permissions, or a read-only note or volume |
| `NoSpaceLeft` | The store is full or over quota |
| `IoFailure` | Any other failure of the underlying store |
| `OutOfMemory`, `Canceled` | As in the Zig standard library |

## Key rules

Keys are relative to the store and separated by `/`, for example
`projects/comb.md`. The interface checks every key before a backend sees it,
and rejects one that:

- is empty
- is absolute: a leading `/`, or a drive letter such as `C:`
- has a `.` or `..` segment
- has an empty segment, as in `a//b.md` or `a/`
- contains a backslash
- contains a NUL byte

The rules are the same on every platform. The extension is not checked:
keeping to `.md` is the caller's job.

## Memory

Holds notes in the process, and is what the tests use. It never reads a clock,
so the same calls always give the same results.

- **Version:** lowercase hex SHA-256 of the content.
- **Modified:** a counter. Each write is stamped with the `next_modified`
  field, which then goes up by one. It starts at 1, or one past the newest
  seeded note. Set the field to choose the next stamp.
- **Seeding:** `Memory.initPopulated` takes a list of `{ key, body, modified }`.
  A repeated key is `error.DuplicateKey`.

## Disk

One file per key beneath a root directory, which must already exist.

- **Version:** lowercase hex SHA-256 of the content. Touching a file, or
  syncing an identical copy over it, is not a conflict. Editing it in another
  program is.
- **Modified:** the file's modification time.

### Writes

A write goes to a temp file in the same directory, is flushed to disk, and is
then renamed over the note. If any step fails, the old note is untouched and
the temp file is removed. After a crash or power cut a temp file may be left
behind; its name is 16 hex digits with no extension, and it can be deleted.

Missing parent folders are created. The permission bits of an existing note are
kept, and a note with no write permission is refused with `AccessDenied`. Other
metadata attached to the old file, such as extended attributes and Finder tags,
is not carried over. Deleting a note leaves its folder in place, even if empty.

### Symlinks

Nothing outside the root is read, written or created.

- A symlink that leads out of the root is refused with `EscapesRoot`, whether
  it is a folder on the way or the note itself.
- A symlink that stays inside the root works. Writing changes the note it
  points at; deleting removes only the link.
- A dangling link reads as `NotFound` and cannot be written through.
- The root itself may be a symlink.

### Listing

`list` walks the whole tree and returns every regular file, whatever its
extension. It skips folders whose name starts with `.`, such as `.obsidian` and
`.git`, and it does not follow symlinks, so a linked note appears once, under
its real key. Notes in skipped folders can still be read by key. A folder that
cannot be opened fails the listing rather than silently leaving notes out.

### Platform differences

- On a case-insensitive file system, the default on macOS and Windows, `A.md`
  and `a.md` are the same note.
- On Windows, keys containing `:` or with a segment ending in `.` or a space
  are `InvalidKey`, because Windows would open a different file.
- A note and a folder cannot share a name. Memory allows both `a` and `a/b.md`;
  disk reports `PathConflict`.
- WASI is not supported, because it offers no way to check where a link leads.

## Locking

Each open store has one mutex, held for the whole of each operation, so
compare-and-swap is atomic for everyone sharing that instance. There is no
locking between processes, or between two instances opened on the same folder:
a change made by another program in the instant between the version check and
the rename can be overwritten.
