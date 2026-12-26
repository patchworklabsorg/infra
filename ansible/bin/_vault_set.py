"""Set one key in a whole-file Ansible vault. Value comes from stdin. See bin/vault-set."""
import argparse
import json
import os
import re
import sys

import yaml
from ansible.parsing.vault import VaultLib, VaultSecret

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class VaultLoader(yaml.SafeLoader):
    """Reads Ansible's own tags (!vault, !unsafe) as (tag, value), so a changed tag is a difference."""


def _tagged(loader, tag, node):
    if isinstance(node, yaml.MappingNode):
        return tag, loader.construct_mapping(node, deep=True)
    if isinstance(node, yaml.SequenceNode):
        return tag, loader.construct_sequence(node, deep=True)
    return tag, loader.construct_scalar(node)


VaultLoader.add_multi_constructor("!", _tagged)


def replace_key(plain, key, line):
    """Replace the entry of a top-level key with `line`. None when the key is absent.

    An entry can span several lines (a block mapping or list). Its other lines are indented,
    or start with "- ", with blank lines between them.
    """
    pat = re.compile(rf"^{re.escape(key)}:.*(?:\n+(?:[ \t]+\S|-(?:[ \t]|$)).*)*", re.M)
    new, n = pat.subn(lambda _m: line, plain, count=1)
    return new if n else None


def check_vault(old, new, key, value):
    """Stop unless `new` is `old` with only `key` changed. Never prints YAML errors: they quote the vault."""
    try:
        had = yaml.load(old, VaultLoader) or {}
        unsafe = isinstance(had.get(key), tuple) and had[key][0] == "unsafe"
        want = {**had, key: value}
        ok = yaml.load(new, VaultLoader) == want
    except (yaml.YAMLError, TypeError, AttributeError):
        ok = unsafe = False
    if unsafe:
        sys.exit(f"vault-set: {key} is tagged !unsafe and the new value would lose the tag, nothing written. "
                 "Edit it with ansible-vault edit.")
    if not ok:
        sys.exit(f"vault-set: setting {key} would damage the vault, nothing written. Edit it with ansible-vault edit.")


def main():
    ap = argparse.ArgumentParser(prog="vault-set")
    ap.add_argument("key")
    ap.add_argument("--json", metavar="FIELD", help="stdin holds JSON; take this field")
    ap.add_argument("--file", default=os.path.join(REPO, "vault/vault.yml"))
    ap.add_argument("--password-file", default=os.path.expanduser("~/.vault-pass-patchwork"))
    ap.add_argument("--object", action="store_true",
                    help="stdin holds a JSON object of strings; store it as a mapping")
    ap.add_argument("--no-clobber", action="store_true", help="leave an existing key untouched")
    a = ap.parse_args()

    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", a.key):
        sys.exit(f"vault-set: bad key name {a.key!r}")

    raw = sys.stdin.read()
    if a.object:
        value = json.loads(raw)
        if not isinstance(value, dict) or not all(isinstance(v, str) for v in value.values()):
            sys.exit("vault-set: --object needs a JSON object of strings")
        # JSON is valid YAML, so the mapping fits on the key's one line.
        line = f"{a.key}: {json.dumps(value, sort_keys=True)}"
    elif a.json:
        m = re.search(r"\{.*\}", raw, re.S)
        if not m:
            sys.exit("vault-set: no JSON object on stdin")
        value = json.loads(m.group(0))
        for part in a.json.split("."):
            value = value[part]
    else:
        value = raw.rstrip("\n")
    if not a.object:
        if not isinstance(value, str) or not value:
            sys.exit("vault-set: empty value, nothing written")
        line = f"{a.key}: {json.dumps(value)}"

    with open(a.password_file, "rb") as fh:
        secret = VaultSecret(fh.read().strip())
    vault = VaultLib([("default", secret)])
    # Write to the real file. A symlink (inventory/group_vars/all/vault.yml)
    # would be replaced by a plain file at os.replace() below.
    a.file = os.path.realpath(a.file)
    with open(a.file, "rb") as fh:
        blob = fh.read()
    if not vault.is_encrypted(blob):
        sys.exit(f"vault-set: {a.file} is not a whole-file vault")
    plain = vault.decrypt(blob).decode()

    new = replace_key(plain, a.key, line)
    if new is not None:
        if a.no_clobber:
            print(f"vault-set: {a.key} already set, left as is (--no-clobber)")
            return
        action = "replaced"
    else:
        new = plain if plain.endswith("\n") else plain + "\n"
        new += line + "\n"
        action = "added"
    check_vault(plain, new, a.key, value)

    enc = vault.encrypt(new.encode())
    mode = os.stat(a.file).st_mode & 0o777
    tmp = a.file + ".tmp"
    with open(tmp, "wb") as fh:
        fh.write(enc)
    os.chmod(tmp, mode)
    os.replace(tmp, a.file)
    print(f"vault-set: {a.key} {action} in {os.path.relpath(a.file, REPO)}")


if __name__ == "__main__":
    main()
