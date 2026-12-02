import tempfile
import unittest
from pathlib import Path

from verify_release_payload import verify


class ReleasePayloadTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.app = Path(temporary.name) / "FinderPath.app"
        self.executable = self.write("Contents/MacOS/FinderPath")
        self.write("Contents/Info.plist")

    def write(self, relative, data=b"product"):
        path = self.app / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def test_product_formats_and_stapled_ticket(self):
        verify(self.app, "swiftc")
        with self.assertRaisesRegex(ValueError, "missing product files"):
            verify(self.app, "xcode")
        for relative in ("Contents/PkgInfo", "Contents/Resources/AppIcon.icns", "Contents/Resources/Assets.car"):
            self.write(relative)
        verify(self.app, "xcode")
        with self.assertRaisesRegex(ValueError, "missing product files"):
            verify(self.app, "stapled")
        self.write("Contents/CodeResources")
        verify(self.app, "stapled")
        with self.assertRaisesRegex(ValueError, "unexpected file"):
            verify(self.app, "xcode")

    def test_private_build_paths(self):
        root = Path("/Volumes/FinderPathSample/Checkout")
        for data in (b"/".join((b"", b"Users", b"example", b"work")), b"/private/var/folders/sample/temp",
                     bytes(root) + b"/project.o", bytes(root) + b"\0next", bytes(root)):
            with self.subTest(data=data):
                self.executable.write_bytes(data)
                with self.assertRaisesRegex(ValueError, "build path"):
                    verify(self.app, "swiftc", [root])
        self.executable.write_bytes(b"/Volumes/FinderPathSample/Checkout-Example/file")
        verify(self.app, "swiftc", [root])

    def test_unknown_payload_is_rejected_without_disclosing_its_name(self):
        private_name = "sample-private-name"
        self.write(f"Contents/Resources/{private_name}")
        with self.assertRaises(ValueError) as failure:
            verify(self.app, "swiftc")
        self.assertNotIn(private_name, str(failure.exception))

    def test_symlink_cannot_supply_an_allowed_file(self):
        self.executable.unlink()
        self.executable.symlink_to(self.app / "Contents/Info.plist")
        with self.assertRaisesRegex(ValueError, "symbolic link"):
            verify(self.app, "swiftc")


if __name__ == "__main__":
    unittest.main()
