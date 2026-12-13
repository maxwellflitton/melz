"""The shared conformance suite, core/tests/conformance/cases."""

import json
import os
import unittest
from pathlib import Path
from typing import Any

import comb

# test.sh sets the variable; the fallback is for running from the source tree.
CASES = Path(
    os.environ.get("COMB_CONFORMANCE_DIR")
    or Path(__file__).resolve().parents[3] / "core" / "tests" / "conformance" / "cases"
)


def matches(want: Any, got: Any) -> bool:
    if want == "{{since}}":
        return isinstance(got, str)
    if isinstance(want, dict):
        return (
            isinstance(got, dict)
            and want.keys() == got.keys()
            and all(matches(want[key], got[key]) for key in want)
        )
    if isinstance(want, list):
        return isinstance(got, list) and len(want) == len(got) and all(map(matches, want, got))
    return type(want) is type(got) and want == got


class Conformance(unittest.TestCase):
    def test_cases(self) -> None:
        paths = sorted(CASES.glob("*.json"))
        self.assertTrue(paths, f"no cases in {CASES}")
        for path in paths:
            with self.subTest(case=path.name):
                self.run_case(path)

    def run_case(self, path: Path) -> None:
        text = path.read_text(encoding="utf-8").replace("{{comb_version}}", comb.version())
        case = json.loads(text)
        with comb.open(json.dumps(case["config"])) as store:
            for number, step in enumerate(case["steps"], 1):
                out = store.handle(json.dumps(step["request"]))
                got = json.loads(out) if out is not None else None
                result = (got or {}).get("result", {})
                if "structuredContent" in result:
                    block = result["content"][0]
                    if json.loads(block["text"]) == result["structuredContent"]:
                        block["text"] = "{{structured}}"
                self.assertTrue(
                    matches(step["response"], got), f"step {number}: {(out or '')[:2000]}"
                )


if __name__ == "__main__":
    unittest.main()
