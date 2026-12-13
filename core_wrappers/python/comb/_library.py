"""Finds libcomb, checks its ABI and declares its functions."""

from __future__ import annotations

import ctypes
import ctypes.util
import os
import sys
from typing import Dict, NamedTuple, Optional, Union

StrPath = Union[str, "os.PathLike[str]"]

#: The COMB_ABI_VERSION of comb.h that this package was written against.
ABI_VERSION = 1

FILE_NAME = {"win32": "comb.dll", "darwin": "libcomb.dylib"}.get(sys.platform, "libcomb.so")
_PACKAGE_DIR = os.path.dirname(os.path.abspath(__file__))


class Library(NamedTuple):
    dll: ctypes.CDLL
    #: The file loaded, or the bare file name if the system loader found it.
    path: str


_loaded: Dict[str, Library] = {}


def locate(library_path: Optional[StrPath] = None) -> str:
    """The library to load: the argument, COMB_LIBRARY_PATH, the bundled copy,
    or else a bare name for the system loader to search for."""
    given = library_path if library_path is not None else os.environ.get("COMB_LIBRARY_PATH")
    if given:
        # Absolute, so that a bare file name is not searched for.
        return os.path.abspath(os.fspath(given))
    bundled = os.path.join(_PACKAGE_DIR, FILE_NAME)
    return bundled if os.path.exists(bundled) else FILE_NAME


def _dlopen(path: str) -> ctypes.CDLL:
    try:
        return ctypes.CDLL(path)
    except OSError:
        # Python on Windows does not search PATH for a DLL unless asked to.
        if sys.platform == "win32" and path == FILE_NAME:
            found = ctypes.util.find_library("comb")
            if found:
                return ctypes.CDLL(found)
        raise


def load(library_path: Optional[StrPath] = None) -> Library:
    path = locate(library_path)
    if path in _loaded:
        return _loaded[path]
    try:
        dll = _dlopen(path)
        dll.comb_abi_version.argtypes = []
        dll.comb_abi_version.restype = ctypes.c_uint32
        found = dll.comb_abi_version()
    except (OSError, AttributeError) as error:
        raise ImportError(
            f"cannot load libcomb from {path}: {error}. Pass library_path= or set "
            "COMB_LIBRARY_PATH to the library file.",
            path=path,
        ) from error
    if found != ABI_VERSION:
        raise ImportError(
            f"libcomb at {path} has ABI version {found}, but this package needs "
            f"ABI version {ABI_VERSION}",
            path=path,
        )
    _declare(dll)
    library = _loaded[path] = Library(dll, path)
    return library


def _declare(dll: ctypes.CDLL) -> None:
    store = ctypes.c_void_p
    # c_void_p and not c_char_p, which would copy the text and lose the pointer
    # that comb_free needs.
    out = ctypes.POINTER(ctypes.c_void_p)
    size, size_out = ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)
    signatures = {
        "comb_open": ([ctypes.c_char_p, size, ctypes.POINTER(store)], ctypes.c_int),
        "comb_close": ([store], None),
        "comb_handle": ([store, ctypes.c_char_p, size, out, size_out], ctypes.c_int),
        "comb_free": ([ctypes.c_void_p, size], None),
        "comb_version": ([], ctypes.c_char_p),
        "comb_strerror": ([ctypes.c_int], ctypes.c_char_p),
        "comb_last_error": ([store, out, size_out], ctypes.c_int),
    }
    for name, (argtypes, restype) in signatures.items():
        function = getattr(dll, name)
        function.argtypes = argtypes
        function.restype = restype
