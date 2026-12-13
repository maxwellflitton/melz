import json
import tempfile
import threading
import unittest
from pathlib import Path

import comb

MEMORY = {"backend": "memory", "notes": []}
PING = '{"jsonrpc":"2.0","id":1,"method":"ping"}'


class Lifecycle(unittest.TestCase):
    def test_open_takes_a_mapping_or_a_json_string(self) -> None:
        for config in (MEMORY, json.dumps(MEMORY)):
            with comb.open(config) as store:
                self.assertIsNotNone(store.handle(PING))

    def test_handle_takes_str_or_bytes(self) -> None:
        with comb.open(MEMORY) as store:
            self.assertEqual(store.handle(PING), store.handle(PING.encode()))

    def test_notification_gives_none(self) -> None:
        with comb.open(MEMORY) as store:
            self.assertIsNone(store.handle('{"jsonrpc":"2.0","method":"notifications/initialized"}'))

    def test_bad_text_is_a_parse_error_and_not_an_exception(self) -> None:
        with comb.open(MEMORY) as store:
            for request in ("", "not json", "\ud800", b"\xff", "{}\0"):
                with self.subTest(request=request):
                    reply = json.loads(store.handle(request) or "")
                    self.assertEqual(reply["error"]["code"], -32700)

    def test_close_is_idempotent_and_the_context_manager_closes(self) -> None:
        with comb.open(MEMORY) as store:
            pass
        store.close()
        store.close()
        with self.assertRaises(comb.CombError) as raised:
            store.handle(PING)
        self.assertEqual(raised.exception.name, "COMB_ERR_INVALID_ARGUMENT")

    def test_versions(self) -> None:
        self.assertEqual(comb.abi_version(), 1)
        self.assertRegex(comb.version(), r"^\d+\.\d+\.\d+")


class Helpers(unittest.TestCase):
    def test_list_and_call(self) -> None:
        with comb.open(MEMORY) as store:
            self.assertIn("get_note", [tool["name"] for tool in store.list_tools()])
            written = store.call_tool("write_note", {"path": "a.md", "content": "hello\n"})
            self.assertFalse(written["isError"])
            self.assertEqual(written["structuredContent"]["path"], "a.md")

    def test_a_tool_failure_is_a_result(self) -> None:
        with comb.open(MEMORY) as store:
            self.assertTrue(store.call_tool("get_note", {"path": "missing"})["isError"])

    def test_a_protocol_error_raises(self) -> None:
        with comb.open({**MEMORY, "read_only": True}) as store:
            with self.assertRaises(comb.CombError) as raised:
                store.call_tool("write_note", {"path": "a.md", "content": ""})
        self.assertEqual((raised.exception.code, raised.exception.name), (-32602, "JSONRPC_ERROR"))
        self.assertIn("write_note", str(raised.exception))


class Errors(unittest.TestCase):
    def check(self, config: object, code: int, name: str, text: str) -> None:
        with self.assertRaises(comb.CombError) as raised:
            comb.open(config)  # type: ignore[arg-type]
        self.assertEqual((raised.exception.code, raised.exception.name), (code, name))
        self.assertIn(text, str(raised.exception))

    def test_invalid_config(self) -> None:
        self.check("not json", 3, "COMB_ERR_INVALID_CONFIG", "")
        self.check({"backend": "memory", "notes": [], "readonly": True}, 3, "COMB_ERR_INVALID_CONFIG", "readonly")

    def test_missing_root(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = str(Path(directory) / "absent")
            self.check({"backend": "disk", "root": root}, 4, "COMB_ERR_ROOT_NOT_FOUND", root)


class Disk(unittest.TestCase):
    def test_write_read_and_delete(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            config = {"backend": "disk", "root": root}
            with comb.open(config) as store:
                store.call_tool("write_note", {"path": "sub/nöte.md", "content": "héllo\n"})
            self.assertEqual((Path(root) / "sub" / "nöte.md").read_bytes(), "héllo\n".encode())
            with comb.open(config) as store:
                note = store.call_tool("get_note", {"path": "sub/nöte"})
                self.assertIn("héllo", note["content"][0]["text"])
                self.assertFalse(store.call_tool("delete_note", {"path": "sub/nöte.md"})["isError"])
            self.assertFalse((Path(root) / "sub" / "nöte.md").exists())


class Threads(unittest.TestCase):
    def test_a_store_shared_between_threads(self) -> None:
        threads, writes = 8, 25
        failures: list = []

        def write(number: int) -> None:
            try:
                for i in range(writes):
                    result = store.call_tool("write_note", {"path": f"{number}/{i}.md", "content": "x"})
                    assert not result["isError"], result
            except BaseException as error:
                failures.append(error)

        with comb.open(MEMORY) as store:
            workers = [threading.Thread(target=write, args=(n,)) for n in range(threads)]
            for worker in workers:
                worker.start()
            for worker in workers:
                worker.join()
            self.assertEqual(failures, [])
            report = store.call_tool("link_report")["structuredContent"]
            self.assertEqual(report["notes_checked"], threads * writes)

    def test_close_while_other_threads_are_calling(self) -> None:
        store = comb.open(MEMORY)
        unexpected: list = []
        started = threading.Barrier(5)

        def call() -> None:
            started.wait()
            try:
                while True:
                    store.handle(PING)
            except comb.CombError:
                pass  # closed
            except BaseException as error:
                unexpected.append(error)

        workers = [threading.Thread(target=call) for _ in range(4)]
        for worker in workers:
            worker.start()
        started.wait()
        store.close()
        for worker in workers:
            worker.join(10)
        self.assertFalse(any(worker.is_alive() for worker in workers))
        self.assertEqual(unexpected, [])


if __name__ == "__main__":
    unittest.main()
