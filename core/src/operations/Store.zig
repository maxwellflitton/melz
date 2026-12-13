//! An open store, as the operations see it.
const Storage = @import("../storage/root.zig").Storage;

storage: Storage,
/// Refuse every write.
read_only: bool = false,
