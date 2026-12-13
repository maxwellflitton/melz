"""The lookup order and the ABI check."""

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import comb
from comb import _library


class Lookup(unittest.TestCase):
    def setUp(self) -> None:
        # Not removed with an error on Windows, where a loaded DLL is locked.
        temporary = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, temporary, ignore_errors=True)
        self.directory = Path(temporary).resolve()
        real = _library.load().path
        self.assertTrue(os.path.isabs(real), "these tests need a library file to copy")
        self.explicit, self.from_env, self.bundled = (
            self.directory / name / _library.FILE_NAME for name in ("explicit", "env", "package")
        )
        for path in (self.explicit, self.from_env, self.bundled):
            path.parent.mkdir()
            shutil.copy(real, path)
        for patch in (
            mock.patch.object(_library, "_PACKAGE_DIR", str(self.bundled.parent)),
            mock.patch.dict(_library._loaded, clear=True),
            mock.patch.dict(os.environ, {"COMB_LIBRARY_PATH": str(self.from_env)}),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def test_1_an_explicit_path_comes_first(self) -> None:
        self.assertEqual(_library.load(self.explicit).path, str(self.explicit))
        with comb.open({"backend": "memory", "notes": []}, library_path=str(self.explicit)):
            pass
        self.assertEqual(list(_library._loaded), [str(self.explicit)])

    def test_2_then_the_environment_variable(self) -> None:
        self.assertEqual(_library.load().path, str(self.from_env))

    def test_3_then_the_bundled_copy(self) -> None:
        del os.environ["COMB_LIBRARY_PATH"]
        self.assertEqual(_library.load().path, str(self.bundled))

    def test_4_then_the_system_loader(self) -> None:
        del os.environ["COMB_LIBRARY_PATH"]
        self.bundled.unlink()
        self.assertEqual(_library.locate(), _library.FILE_NAME)
        # For real, in a new process, as the loader's path is read at start-up.
        variable = {"win32": "PATH", "darwin": "DYLD_LIBRARY_PATH"}.get(sys.platform, "LD_LIBRARY_PATH")
        code = (
            "import sys, comb\nfrom comb import _library\n"
            "_library._PACKAGE_DIR = sys.argv[1]\n"
            "print(_library.load().path, comb.abi_version())"
        )
        output = subprocess.check_output(
            [sys.executable, "-c", code, str(self.bundled.parent)],
            env={**os.environ, variable: str(self.explicit.parent)},
            text=True,
        )
        self.assertEqual(output.split(), [_library.FILE_NAME, "1"])

    def test_a_given_path_that_is_wrong_does_not_fall_back(self) -> None:
        missing = self.directory / "missing" / _library.FILE_NAME
        with self.assertRaisesRegex(ImportError, "cannot load libcomb"):
            _library.load(missing)
        os.environ["COMB_LIBRARY_PATH"] = str(missing)
        with self.assertRaisesRegex(ImportError, "missing"):
            comb.version()

    def test_abi_mismatch(self) -> None:
        with mock.patch.object(_library, "ABI_VERSION", 99):
            with self.assertRaises(ImportError) as raised:
                comb.open({"backend": "memory", "notes": []})
        message = str(raised.exception)
        for part in ("ABI version 1", "ABI version 99", str(self.from_env)):
            self.assertIn(part, message)


class Packaging(unittest.TestCase):
    @unittest.skipUnless("COMB_EXPECT_BUNDLED" in os.environ, "only for an installed package")
    def test_installed_layout(self) -> None:
        package = Path(comb.__file__).parent
        self.assertIn("site-packages", package.parts)
        self.assertTrue((package / "py.typed").is_file())
        expected = os.environ["COMB_EXPECT_BUNDLED"] == "1"
        self.assertEqual((package / _library.FILE_NAME).is_file(), expected)
        if expected:
            self.assertEqual(_library.load().path, str(package / _library.FILE_NAME))


if __name__ == "__main__":
    unittest.main()
