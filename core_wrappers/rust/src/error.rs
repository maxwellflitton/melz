use std::fmt;

/// What can go wrong.
///
/// A mistake inside a message is not an error of [`Store::handle`]: the
/// response describes it. A tool that cannot do its work is not an error
/// either: its result has `isError`.
///
/// [`Store::handle`]: crate::Store::handle
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum Error {
    /// A call into libcomb failed.
    Library {
        /// The `comb_code`, such as 4.
        code: i32,
        /// Its name in comb.h, such as `COMB_ERR_ROOT_NOT_FOUND`.
        name: &'static str,
        /// A sentence for people, if there is one. It may change in any release.
        message: Option<String>,
    },
    /// The linked library has another ABI than this crate was written for.
    AbiMismatch {
        /// The ABI this crate was written for.
        expected: u32,
        /// The ABI of the library.
        found: u32,
        /// Where the library was linked from.
        library: &'static str,
    },
    /// [`Store::list_tools`] or [`Store::call_tool`] got a JSON-RPC error, such
    /// as for an unknown tool. This is the JSON text of its `error` object.
    ///
    /// [`Store::list_tools`]: crate::Store::list_tools
    /// [`Store::call_tool`]: crate::Store::call_tool
    Rpc(String),
}

impl Error {
    /// The `comb_code`, if a call into libcomb failed.
    pub fn code(&self) -> Option<i32> {
        match self {
            Error::Library { code, .. } => Some(*code),
            _ => None,
        }
    }

    /// The name of the code in comb.h, if a call into libcomb failed.
    pub fn name(&self) -> Option<&'static str> {
        match self {
            Error::Library { name, .. } => Some(name),
            _ => None,
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Library {
                code,
                name,
                message,
            } => {
                write!(f, "{name} ({code})")?;
                match message {
                    Some(message) => write!(f, ": {message}"),
                    None => Ok(()),
                }
            }
            Error::AbiMismatch {
                expected,
                found,
                library,
            } => write!(
                f,
                "libcomb has ABI {found}, but this crate needs ABI {expected} (linked: {library})"
            ),
            Error::Rpc(error) => write!(f, "JSON-RPC error: {error}"),
        }
    }
}

impl std::error::Error for Error {}
