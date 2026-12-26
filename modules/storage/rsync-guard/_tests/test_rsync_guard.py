"""Every case runs the installed wrapper on a small tree of its own."""

import os
import subprocess
import sys
import tempfile
import unittest

GUARD = sys.argv.pop(1)


class Guard(unittest.TestCase):
    def setUp(self):
        self.box = tempfile.TemporaryDirectory()
        root = os.path.realpath(self.box.name)
        self.home = root + "/u"
        for d in ("/u/code/project", "/src", "/u/code/other"):
            os.makedirs(root + d)
        open(root + "/u/code/project/old", "w").close()
        open(root + "/src/new", "w").close()
        os.symlink(self.home, root + "/link")
        self.root = root

    def tearDown(self):
        self.box.cleanup()

    def run_it(self, *args, cwd=None):
        env = dict(os.environ, HOME=self.home)
        return subprocess.run([GUARD, *args], cwd=cwd or self.root, env=env, capture_output=True, text=True)

    def refused(self, *args, cwd=None):
        r = self.run_it(*args, cwd=cwd)
        self.assertEqual(r.returncode, 4, f"{args}: {r.stderr}")
        self.assertIn("refused", r.stderr)
        self.assertTrue(os.path.exists(self.home + "/code/project/old"), args)

    def test_every_spelling_of_home_and_code(self):
        h = self.home
        for dest in (h, h + "/", h + "//", h + "/.", h + "/code/..", h + "/code", h + "/code/", h + "/code/other/../",
                     self.root + "/link", self.root + "/link/code/", "u", "./u/code", self.root, "/", "//", "/home",
                     "/root", "/proc/self/cwd/u"):
            with self.subTest(dest):
                self.refused("-a", "--delete", "src/", dest)

    def test_one_folder_deeper(self):
        for shelf in ("code/sandbox", ".config", ".local/share", ".local/share/forgerie-rs", "build", ".cache"):
            os.makedirs(f"{self.home}/{shelf}", exist_ok=True)
            with self.subTest(shelf):
                self.refused("-a", "--delete", "src/", f"{self.home}/{shelf}/")
                self.refused("-a", "--delete", "src/", f"aka:/home/simon/{shelf}/")
                self.refused("-a", "--delete", "src/", f"aka:~/{shelf}")
        for project in ("one", "two"):
            os.makedirs(f"{self.root}/many/{project}/.git")
        self.refused("-a", "--delete", "src/", self.root + "/many/")
        self.assertEqual(self.run_it("-a", "--delete", "src/", self.root + "/many/one/").returncode, 0)

    def test_the_folder_one_stands_in(self):
        self.refused("-a", "--delete", self.root + "/src/", ".", cwd=self.home)
        self.refused("-a", "--delete", self.root + "/src/", "./", cwd=self.home + "/code")
        self.refused("-a", "--delete", self.root + "/src/", "..", cwd=self.home + "/code/other")

    def test_every_way_to_say_delete(self):
        for flag in ("--del", "--delete-before", "--delete-during", "--delete-delay", "--delete-after",
                     "--delete-excluded", "--delete-missing-args"):
            with self.subTest(flag):
                self.refused("-a", flag, "src/", self.home)
                self.refused("-a", "src/", self.home, flag)

    def test_an_option_after_the_destination_hides_nothing(self):
        self.refused("-a", "--delete", "src/", self.home, "--exclude", "x")
        self.refused("-a", "--delete", "src/", self.home, "-e", "ssh")
        self.refused("--delete", "-a", "--", "src/", self.home)

    def test_other_machines(self):
        for dest in ("aka:", "aka:.", "aka:~", "aka:~/", "simon@aka:/", "aka:/home/simon", "aka:/home/simon/code/",
                     "aka:code", "aka:~/code/x/..", "aka:/home/simon/../simon/"):
            with self.subTest(dest):
                self.refused("-a", "--delete", "src/", dest)

    def test_another_machine_that_writes_here(self):
        self.refused("--server", "-logDtpre.iLsfxCIvu", "--delete-during", ".", self.home + "/")
        self.refused("--server", "-logDtpre.iLsfxCIvu", "--delete-during", ".", "code", cwd=self.home)

    def test_a_sender_that_hides_its_arguments(self):
        shell = self.root + "/shell"
        with open(shell, "w") as f:
            f.write('#!/bin/sh\nshift\nexec "$@"\n')
        os.chmod(shell, 0o755)
        far = ("-e", shell, f"--rsync-path={GUARD}")
        r = self.run_it("-a", "--delete", "-s", *far, "src/", f"x:{self.root}/copy/")
        self.assertIn("without -s", r.stderr)
        self.assertFalse(os.path.exists(self.root + "/copy"))
        r = self.run_it("-a", "--delete", *far, "src/", f"x:{self.root}/copy/")
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_a_named_folder_is_no_problem(self):
        r = self.run_it("-a", "--delete", "src/", self.home + "/code/project/")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(os.listdir(self.home + "/code/project"), ["new"])

    def test_home_as_a_source_and_without_delete(self):
        self.assertEqual(self.run_it("-a", "--delete", self.home + "/", "copy/").returncode, 0)
        self.assertEqual(self.run_it("-a", "src/", self.home).returncode, 0)

    def test_a_dry_run_may_look(self):
        r = self.run_it("-an", "--delete", "src/", self.home)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(os.path.exists(self.home + "/code/project/old"))

    def test_the_real_exit_code_comes_back(self):
        self.assertEqual(self.run_it("-a", "missing/", "copy/").returncode, 23)


unittest.main()
