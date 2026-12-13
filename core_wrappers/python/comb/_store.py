"""The public API: a store, and the errors it raises."""

from __future__ import annotations

import ctypes
import json
import threading
from types import TracebackType
from typing import Any, Dict, List, Mapping, Optional, Type, Union

from ._library import StrPath, load

_INVALID_ARGUMENT = 1


class CombError(Exception):
    """A call into libcomb failed.

    ``code`` and ``name`` are a return code of comb.h, such as 3 and
    ``"COMB_ERR_INVALID_CONFIG"``. ``list_tools`` and ``call_tool`` also raise
    this for a JSON-RPC error response, with its code and ``"JSONRPC_ERROR"``.
    """

    def __init__(self, message: str, code: int, name: str) -> None:
        super().__init__(message, code, name)
        self.message = message
        self.code = code
        self.name = name

    def __str__(self) -> str:
        return f"{self.name}: {self.message}"


def _take(dll: ctypes.CDLL, out: ctypes.c_void_p, length: ctypes.c_size_t) -> bytes:
    """Copies a buffer the library returned, then frees it."""
    try:
        return ctypes.string_at(out, length.value) if out.value else b""
    finally:
        dll.comb_free(out, length)


def _failure(dll: ctypes.CDLL, store: ctypes.c_void_p, code: int) -> CombError:
    name = dll.comb_strerror(code).decode("ascii")
    out, length = ctypes.c_void_p(), ctypes.c_size_t()
    detail = b""
    if store.value:
        dll.comb_last_error(store, ctypes.byref(out), ctypes.byref(length))
        detail = _take(dll, out, length)
    return CombError(detail.decode("utf-8", "replace") or "libcomb call failed", code, name)


class Store:
    """An open store. Make one with :func:`comb.open`.

    It may be shared between threads; calls on one store run one at a time.
    """

    def __init__(self, dll: ctypes.CDLL, handle: ctypes.c_void_p) -> None:
        self._dll = dll
        self._handle: Optional[ctypes.c_void_p] = handle
        # Keeps close() from freeing the store while another thread is using it.
        self._lock = threading.Lock()

    def handle(self, request: Union[str, bytes]) -> Optional[str]:
        """Handles one JSON-RPC message. Returns the response, or None if there
        is none because the message was a notification."""
        if isinstance(request, str):
            # A lone surrogate becomes bad UTF-8, which gets a parse error.
            request = request.encode("utf-8", "surrogatepass")
        out, length = ctypes.c_void_p(), ctypes.c_size_t()
        with self._lock:
            if self._handle is None:
                raise CombError("the store is closed", _INVALID_ARGUMENT, "COMB_ERR_INVALID_ARGUMENT")
            try:
                code = self._dll.comb_handle(
                    self._handle, request, len(request), ctypes.byref(out), ctypes.byref(length)
                )
                if code != 0:
                    raise _failure(self._dll, self._handle, code)
            finally:
                response = _take(self._dll, out, length)
        return response.decode("utf-8") if response else None

    def list_tools(self) -> List[Dict[str, Any]]:
        """The tools, each with ``name``, ``description`` and ``inputSchema``."""
        tools: List[Dict[str, Any]] = self._request("tools/list", {})["tools"]
        return tools

    def call_tool(self, name: str, arguments: Optional[Mapping[str, Any]] = None) -> Dict[str, Any]:
        """Calls a tool and returns its result: ``content``, ``isError`` and,
        on success, ``structuredContent``. A tool that fails does not raise."""
        return self._request("tools/call", {"name": name, "arguments": dict(arguments or {})})

    def _request(self, method: str, params: Dict[str, Any]) -> Dict[str, Any]:
        message = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
        reply = json.loads(self.handle(json.dumps(message)) or "null")
        if "error" in reply:
            error = reply["error"]
            detail = f": {error['data']}" if "data" in error else ""
            raise CombError(error["message"] + detail, error["code"], "JSONRPC_ERROR")
        result: Dict[str, Any] = reply["result"]
        return result

    def close(self) -> None:
        """Closes the store. Closing it again does nothing."""
        with self._lock:
            handle, self._handle = self._handle, None
            if handle is not None:
                self._dll.comb_close(handle)

    def __enter__(self) -> Store:
        return self

    def __exit__(
        self,
        exc_type: Optional[Type[BaseException]],
        exc: Optional[BaseException],
        traceback: Optional[TracebackType],
    ) -> None:
        self.close()

    def __del__(self) -> None:
        if getattr(self, "_handle", None) is not None:
            self.close()


def open(
    config: Union[str, Mapping[str, Any]], *, library_path: Optional[StrPath] = None
) -> Store:
    """Opens a store from a config, given as a mapping or a JSON string::

        {"backend": "disk", "root": "/path/to/notes", "read_only": False}
    """
    text = config if isinstance(config, str) else json.dumps(dict(config))
    data = text.encode("utf-8", "surrogatepass")
    dll = load(library_path).dll
    handle = ctypes.c_void_p()
    code = dll.comb_open(data, len(data), ctypes.byref(handle))
    if code != 0:
        # A failed open may still return a handle, which holds the explanation.
        try:
            raise _failure(dll, handle, code)
        finally:
            dll.comb_close(handle)
    return Store(dll, handle)


def version(*, library_path: Optional[StrPath] = None) -> str:
    """The version of the loaded library."""
    text: bytes = load(library_path).dll.comb_version()
    return text.decode("ascii")


def abi_version(*, library_path: Optional[StrPath] = None) -> int:
    """The ABI version of the loaded library."""
    number: int = load(library_path).dll.comb_abi_version()
    return number
