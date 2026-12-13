//! Comb is an embedded engine for linked markdown notes, exposed through MCP.
//! This crate is its safe Rust API.
//!
//! The crate has no dependencies, so it has no JSON type: the config, requests,
//! responses, arguments and results are all JSON text. Use the JSON crate you
//! already have.
//!
//! ```no_run
//! let store = comb::Store::open(r#"{"backend":"disk","root":"/notes"}"#)?;
//! let reply: Option<String> = store.handle(r#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)?;
//! let tools: String = store.list_tools()?;
//! let result: String = store.call_tool("get_note", r#"{"path":"a"}"#)?;
//! # Ok::<(), comb::Error>(())
//! ```
#![deny(unsafe_code)]
#![warn(missing_docs)]

mod error;
mod ffi;
mod json;

pub use error::Error;

/// The ABI of comb.h that this crate was written for.
const ABI_VERSION: u32 = 1;

/// The version of the linked library, such as `0.1.0`.
pub fn version() -> &'static str {
    ffi::version()
}

/// The ABI version of the linked library.
pub fn abi_version() -> u32 {
    ffi::abi_version()
}

/// An open store. Dropping it closes it.
///
/// It may be shared between threads; calls on one store run one at a time.
pub struct Store {
    handle: ffi::Handle,
}

impl Store {
    /// Opens a store from a JSON config, such as
    /// `{"backend":"disk","root":"/notes","read_only":true}`.
    pub fn open(config: &str) -> Result<Store, Error> {
        check_abi(ffi::abi_version())?;
        // Also holds the explanation if the open failed, and closes then too.
        let (code, handle) = ffi::Handle::open(config.as_bytes());
        match code {
            0 => Ok(Store { handle }),
            code => Err(library_error(code, handle.last_error())),
        }
    }

    /// Handles one JSON-RPC message. Returns the response, or `None` if the
    /// message was a notification.
    pub fn handle(&self, request: &str) -> Result<Option<String>, Error> {
        match self.handle.handle(request.as_bytes()) {
            Ok(None) => Ok(None),
            Ok(Some(response)) => String::from_utf8(response)
                .map(Some)
                .map_err(|_| bad_response()),
            Err(code) => Err(library_error(code, self.handle.last_error())),
        }
    }

    /// Closes the store now. Dropping it does the same.
    pub fn close(self) {}

    /// The tools as a JSON array. Each has `name`, `description` and
    /// `inputSchema`, which is what a model's tool-calling API asks for.
    pub fn list_tools(&self) -> Result<String, Error> {
        let result = self.request(r#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)?;
        json::member(&result, "tools")
            .map(str::to_owned)
            .ok_or_else(bad_response)
    }

    /// Calls a tool with its arguments, a JSON object. Returns the JSON of the
    /// tool result: `content`, `structuredContent` and `isError`.
    ///
    /// Text that is not one object is refused with `COMB_ERR_INVALID_ARGUMENT`,
    /// so arguments from a model cannot change which tool is called.
    pub fn call_tool(&self, name: &str, arguments: &str) -> Result<String, Error> {
        let arguments = json::object(arguments).ok_or_else(|| {
            // COMB_ERR_INVALID_ARGUMENT
            library_error(1, Some("arguments must be one JSON object".to_owned()))
        })?;
        self.request(&format!(
            r#"{{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{{"name":{},"arguments":{arguments}}}}}"#,
            json::quote(name)
        ))
    }

    /// Sends a request and returns the JSON of its `result`.
    fn request(&self, request: &str) -> Result<String, Error> {
        let response = self.handle(request)?.ok_or_else(bad_response)?;
        if let Some(result) = json::member(&response, "result") {
            return Ok(result.to_owned());
        }
        match json::member(&response, "error") {
            Some(error) => Err(Error::Rpc(error.to_owned())),
            None => Err(bad_response()),
        }
    }
}

impl std::fmt::Debug for Store {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Store").finish_non_exhaustive()
    }
}

fn check_abi(found: u32) -> Result<(), Error> {
    if found == ABI_VERSION {
        return Ok(());
    }
    Err(Error::AbiMismatch {
        expected: ABI_VERSION,
        found,
        library: env!("COMB_LIBRARY"),
    })
}

fn library_error(code: i32, message: Option<String>) -> Error {
    Error::Library {
        code,
        name: ffi::code_name(code),
        message,
    }
}

/// The library answered with something it never should: COMB_ERR_INTERNAL.
fn bad_response() -> Error {
    library_error(7, Some("unexpected response from libcomb".to_owned()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn another_abi_is_refused_with_both_versions_and_the_library() {
        assert_eq!(check_abi(ABI_VERSION), Ok(()));
        let message = check_abi(9).unwrap_err().to_string();
        assert!(message.contains("ABI 9"), "{message}");
        assert!(message.contains("ABI 1"), "{message}");
        assert!(message.contains(env!("COMB_LIBRARY")), "{message}");
    }

    #[test]
    fn a_store_can_be_shared_and_sent() {
        fn assert<T: Send + Sync + 'static>() {}
        assert::<Store>();
        assert::<Error>();
    }
}
