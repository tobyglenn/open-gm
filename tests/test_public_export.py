"""Publication checks use throwaway Git checkouts and never inspect local account data."""
from pathlib import Path
import subprocess
import tempfile
import unittest
import zipfile

from tools import export_public_source as public

ROOT = Path(__file__).resolve().parents[1]


class ExportTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="public-check-")
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.checkout = self.folder / "repo"
        self.checkout.mkdir()
        self.git("init", "-q")
        self.write("app.py", "# before\n")
        self.git("add", "app.py")

    def git(self, *args):
        subprocess.run(["git", "-C", str(self.checkout), *args], check=True, capture_output=True)

    def write(self, name, text):
        path = self.checkout / name
        path.parent.mkdir(exist_ok=True, parents=True)
        path.write_text(text, encoding="utf-8")
        return path

    def snapshot(self):
        return public.collect(self.checkout, required={"app.py"})

    def test_excludes_unreviewed_files_and_reads_current_tracked_content(self):
        self.write("app.py", "# after\n")
        self.write("static/manager.css", "body { display: grid; }")
        self.write("tools/desktop_manager.py", "# required\n")
        for name in ("tools/personal.py", "static/media_cache/secret.txt", "accounts/1/config.json",
                     "local.env", "mobile-ios/Local.xcconfig", "windows-app/bin/Test.cs", "secret.key"):
            self.write(name, "never include")
        self.assertEqual({f.name: f.body for f in self.snapshot()}, {
            "app.py": b"# after\n", "static/manager.css": b"body { display: grid; }",
            "tools/desktop_manager.py": b"# required\n",
        })

    def test_forced_tracked_secrets_fail_without_disclosure(self):
        sample = "sk-" + "a"*45
        for name in ("local.env", "accounts/me/config.json", "secrets.p12", "private.sqlite3",
                     "mobile-ios/Local.xcconfig", "windows-app/obj/AssemblyInfo.cs", "tools/private.py"):
            with self.subTest(name=name), self.assertRaises(public.Blocked) as e:
                public.validate_name(name)
            self.assertNotIn(sample, str(e.exception))
        self.write("app.py", "# " + sample)
        with self.assertRaises(public.Blocked) as e:
            self.snapshot()
        self.assertNotIn(sample, str(e.exception))

    def test_populated_examples_and_signing_are_blocked(self):
        for name, example in [
            ("config.example.json", '{"user_id":"test"}'),
            (".env.example", "SPEEDIANCE_TOKEN=" + "not-empty"),
            ("mobile-ios/Signing.xcconfig", "DEVELOPMENT_TEAM = " + "A"*10),
            ("config.py", "profile = '" + "/Users" + "/private/person'"),
        ]:
            with self.subTest(name=name), self.assertRaises(public.Blocked):
                public.validate_content(name, example.encode())

    def test_links_and_deleted_files_cannot_read_other_files(self):
        target = self.checkout / "app.py"
        target.unlink()
        with self.assertRaises(public.Blocked):
            self.snapshot()
        try:
            target.symlink_to(self.write("outside.py", "# outside"))
        except OSError:
            self.skipTest("symlink creation is unavailable")
        with self.assertRaises(public.Blocked):
            self.snapshot()

    def test_zip_is_stable_and_preserves_mode_and_verified_bytes(self):
        self.git("update-index", "--chmod=+x", "app.py")
        files = self.snapshot()
        self.write("app.py", "# changed after verification\n")
        dest = self.folder / "OpenGM"
        archive = self.folder / "OpenGM.zip"
        public.export(files, self.checkout, dest, archive)
        self.assertEqual((dest / "app.py").read_bytes(), b"# before\n")
        other = self.folder / "copy.zip"
        public.export(files, self.checkout, None, other)
        self.assertEqual(archive.read_bytes(), other.read_bytes())
        with zipfile.ZipFile(archive) as saved:
            self.assertEqual(saved.namelist(), ["OpenGM/app.py"])
            self.assertEqual(saved.read("OpenGM/app.py"), b"# before\n")
            self.assertTrue(saved.getinfo("OpenGM/app.py").external_attr >> 16 & 0o111)
        with self.assertRaises(public.Blocked):
            public.export(files, self.checkout, self.folder / "unused", archive)
        self.assertFalse((self.folder / "unused").exists())
        with self.assertRaises(public.Blocked):
            public.export(files, self.checkout, self.checkout / "dist", None)

    def test_only_the_reviewed_stick_software_is_published(self):
        image = (ROOT / public.STICK_IMAGE).read_bytes()
        public.validate_name(public.STICK_IMAGE)
        public.validate_content(public.STICK_IMAGE, image)
        with self.assertRaises(public.Blocked):
            public.validate_content(public.STICK_IMAGE, image + b"x")
        for name in ("firmware/other.bin", "firmware/sticks3/other.h", "tools/notes.csv"):
            with self.subTest(name=name), self.assertRaises(public.Blocked):
                public.validate_name(name)

    def test_missing_inputs_are_reported(self):
        with self.assertRaisesRegex(public.Blocked, "Missing release inputs"):
            public.collect(self.checkout, required={"app.py", "absent.py"})


class PublicationTest(unittest.TestCase):
    def test_docker_context_covers_runtime_and_excludes_credentials(self):
        rules = (ROOT / ".dockerignore").read_text().splitlines()
        self.assertEqual(next(r for r in rules if r and not r.startswith("#")), "**")
        allowed = {r[1:] for r in rules if r.startswith("!") and not r.endswith("/")}
        for directory, suffixes in [("templates", (".html",)), ("static", (".css", ".js"))]:
            for path in (ROOT / directory).iterdir():
                if path.is_file() and path.suffix in suffixes:
                    self.assertIn(path.relative_to(ROOT).as_posix(), allowed)
        for name in allowed:
            self.assertNotIn("*", name)
            self.assertTrue((ROOT / name).is_file(), name)
            public.validate_name(name)
        self.assertTrue({"accounts.py", "app.py", "contracts/voice-commands.json", "static/TAILWIND-LICENSE.txt"} <= allowed)
        self.assertFalse({"local.env", ".env", "config.json", "secret.key", ".git"} & allowed)
        compose = (ROOT / "docker-compose.yml").read_text()
        self.assertIn("127.0.0.1:5001:5001", compose)
        self.assertNotIn("OPENGM_ALLOW_LAN", compose)
        self.assertIn("USER opengm", (ROOT / "Dockerfile").read_text())

    def test_manual_workflow_has_no_publication_authority(self):
        workflow = (ROOT / ".github/workflows/build.yml").read_text()
        for expected in ("workflow_dispatch:", "contents: read", "dotnet build windows-app/OpenGM.csproj",
                         "swift build --package-path macos-app", "python -m unittest discover -s tests", "node --test"):
            self.assertIn(expected, workflow)
        for forbidden in ("contents: write", "gh-release", "upload-artifact", "pyinstaller", "schedule:", "push:"):
            self.assertNotIn(forbidden, workflow)
