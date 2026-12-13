"""Comb: an embedded engine for linked markdown notes, exposed through MCP.

    import comb

    with comb.open({"backend": "disk", "root": "/notes"}) as store:
        tools = store.list_tools()
        note = store.call_tool("get_note", {"path": "a"})
"""

from __future__ import annotations

from ._library import StrPath
from ._store import CombError, Store, abi_version, open, version

__all__ = ["CombError", "Store", "StrPath", "abi_version", "open", "version"]
