"""A made-up place for the Touch ID key. The product has one fixed place and no switch for it: a test
changes the constants in its own process, or the text of a COPY of the tree."""

import json
import os
from pathlib import Path

import touch

REAL_PARENT = "/Library/Application Support"


class KeyPlace:
    def __init__(self, base):
        self.parent = Path(base) / "Application Support"
        self.folder = self.parent / touch.KEY_FOLDER
        self.file = self.folder / f"touch-{os.getuid()}.json"
        self.folder.mkdir(parents=True, exist_ok=True)
        for folder in (self.parent, self.folder):
            folder.chmod(0o755)

    def use(self):
        """For this process: this place, and this user in the part of root."""
        touch.KEY_PARENT, touch.KEY_OWNER = str(self.parent), os.getuid()
        return self

    def use_in(self, tree):
        """For the teamctl of a copied tree."""
        library = Path(tree) / "config/wolfmux"
        for name, old, new in (("map/touch.py", f'KEY_PARENT = "{REAL_PARENT}"', f'KEY_PARENT = "{self.parent}"'),
                               ("map/touch.py", "KEY_OWNER = 0", f"KEY_OWNER = {os.getuid()}"),
                               ("lib/settings-proof.sh", f'file="{REAL_PARENT}/', f'file="{self.parent}/')):
            text = (library / name).read_text()
            assert text.count(old) == 1, (name, old)
            (library / name).write_text(text.replace(old, new))
        return self

    def store(self, public):
        """What the root command of the app leaves behind."""
        part = self.folder / f"{self.file.name}.new"
        part.write_text(json.dumps({"v": 1, "key": public}, separators=(",", ":")))
        part.chmod(0o644)
        part.rename(self.file)
