"""Tests for bin/_vault_set.py, with a stand-in for ansible's vault."""
import contextlib
import importlib.util
import io
import os
import sys
import tempfile
import types
import unittest
from unittest import mock

try:
    import yaml
except ImportError:  # the nix check has pyyaml; a bare python3 may not
    yaml = None

SCRIPT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "bin/_vault_set.py")


class FakeVault:
    """The vault file is "FAKE" and the plain text."""

    def __init__(self, _secrets):
        pass

    def is_encrypted(self, blob):
        return blob.startswith(b"FAKE")

    def decrypt(self, blob):
        return blob[4:]

    def encrypt(self, plain):
        return b"FAKE" + plain


def load():
    fake = types.ModuleType("ansible.parsing.vault")
    fake.VaultLib, fake.VaultSecret = FakeVault, lambda b: b
    modules = {"ansible": types.ModuleType("ansible"), "ansible.parsing": types.ModuleType("ansible.parsing"),
               "ansible.parsing.vault": fake}
    with mock.patch.dict(sys.modules, modules):
        spec = importlib.util.spec_from_file_location("_vault_set", SCRIPT)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
    return mod


@unittest.skipIf(yaml is None, "pyyaml not installed")
class VaultSet(unittest.TestCase):
    def run_set(self, plain, args, stdin):
        with tempfile.TemporaryDirectory() as d:
            vault, password = os.path.join(d, "vault.yml"), os.path.join(d, "pass")
            with open(vault, "wb") as fh:
                fh.write(b"FAKE" + plain.encode())
            with open(password, "w") as fh:
                fh.write("x")
            argv = ["vault-set", *args, "--file", vault, "--password-file", password]
            with mock.patch.object(sys, "argv", argv), mock.patch.object(sys, "stdin", io.StringIO(stdin)), \
                    contextlib.redirect_stdout(io.StringIO()):
                try:
                    load().main()
                    error = None
                except SystemExit as e:
                    error = str(e)
            with open(vault, "rb") as fh:
                return fh.read()[4:].decode(), error

    def test_replaces_every_line_of_a_block_value(self):
        for block in ("\n  a: one\n\n  b: two\n", "\n- one\n- two\n", " |\n  one\n  two\n"):
            with self.subTest(block=block):
                out, error = self.run_set(f"first: 1\nkey:{block}# note\nlast: 2\n", ["key", "--object"], '{"c": "three"}')
                self.assertIsNone(error)
                self.assertEqual(out, 'first: 1\nkey: {"c": "three"}\n# note\nlast: 2\n')

    def test_replaces_one_line_and_adds_a_key(self):
        out, error = self.run_set("key: old\nkey2: b\n", ["key"], "new\n")
        self.assertEqual((out, error), ('key: "new"\nkey2: b\n', None))
        out, error = self.run_set("key2: b", ["key"], "new")
        self.assertEqual((out, error), ('key2: b\nkey: "new"\n', None))

    def test_keeps_values_with_an_ansible_tag(self):
        tagged = "a: !unsafe '{{ x }}'\nb: !vault |\n  $ANSIBLE_VAULT;1.1;AES256\n  6162\nc: !unsafe [1, 2]\n"
        out, error = self.run_set(tagged + "key: old\n", ["key"], "new")
        self.assertEqual((out, error), (tagged + 'key: "new"\n', None))
        out, error = self.run_set(tagged, ["b"], "new")
        self.assertEqual((out, error), ("a: !unsafe '{{ x }}'\nb: \"new\"\nc: !unsafe [1, 2]\n", None))

    def test_does_not_replace_an_unsafe_value(self):
        plain = "key: !unsafe '{{ s3cret }}'\n"
        out, error = self.run_set(plain, ["key"], "new")
        self.assertEqual(out, plain)
        self.assertIn("!unsafe", error)
        self.assertNotIn("s3cret", error)

    def test_writes_nothing_when_the_result_is_not_the_wanted_vault(self):
        # A comment at column 0 inside the block hides the lines after it.
        plain = "key:\n  a: s3cret\n# note\n  b: s3cret\n"
        out, error = self.run_set(plain, ["key"], "new")
        self.assertEqual(out, plain)
        self.assertIn("nothing written", error)
        self.assertNotIn("s3cret", error)


if __name__ == "__main__":
    unittest.main()
