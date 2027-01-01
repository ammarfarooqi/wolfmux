"""The folder of a first project, chosen in the Mac app's own folder window (rule F1b).

teamctl (lib/map-team.sh) is the only caller, when the sheet is made and again under the team's lock.
Only while Wolfmux knows no project; "could not be read" is not "none". Nothing here changes anything.

    picked()  the chosen folder with its links followed
    top()     the top folder of its repository, with the numbers that tell it from another folder at the same path
"""

import json
import os
import pwd
import re
import stat
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from teamact import projects  # noqa: E402  (this folder is not on the path under python3 -I)
from touch import Refused, _is_showable  # noqa: E402


def _plain(path):
    if "\n" in path or not _is_showable(path):
        raise Refused("The folder's path has characters that cannot be shown.")
    return path


def _look(path):
    try:
        found = os.lstat(path)
    except OSError as error:
        raise Refused("The folder cannot be read.") from error
    if not stat.S_ISDIR(found.st_mode):
        raise Refused("This is not a folder.")
    return found


def _same(one, other):
    return (one.st_dev, one.st_ino) == (other.st_dev, other.st_ino)


def _above(path):
    """The folder itself and every folder above it. Compared by number: capitals do not count in a Mac's paths."""
    found = [_look(path)]
    while os.path.dirname(path) != path:
        path = os.path.dirname(path)
        found.append(_look(path))
    return found


WRITES = {"write", "append", "add_file", "add_subdirectory", "delete", "delete_child", "writeattr", "writeextattr",
          "writesecurity", "chown"}


def _only_mine(path):
    """Refused when another user owns this or can change it, by its mode or by an access list."""
    found = os.stat(path)
    if found.st_uid != os.getuid():
        raise Refused("This folder, or its git folder, belongs to another user.")
    open_to = bool(found.st_mode & (stat.S_IWGRP | stat.S_IWOTH))
    if sys.platform == "darwin":
        listed = subprocess.run(["/bin/ls", "-lde", os.path.realpath(path)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                check=True, timeout=10).stdout.decode("utf-8", "replace")
        me = "user:" + pwd.getpwuid(os.getuid()).pw_name
        for who, rights in re.findall(r"^ \d+: (.+?) (?:inherited )?allow (\S+)$", listed, re.M):
            open_to = open_to or (who != me and bool(WRITES & set(rights.split(","))))
    if open_to:
        raise Refused("Other users of this Mac can change this folder or its git folder.")


def _unknown(data):
    if projects(data):
        raise Refused("Wolfmux knows a project by now. Choose it in the list.")


def picked(data, path):
    _unknown(data)
    if not os.path.isabs(path):
        raise Refused("The folder's path is not complete.")
    path = _plain(os.path.realpath(_plain(path)))
    _look(path)
    return path


def top(data, home, chosen, path):
    _unknown(data)
    path = _plain(os.path.realpath(_plain(path)))
    chain, around = _above(path), _above(chosen)
    if len(chain) == 1:
        raise Refused("The whole disk cannot be a project.")
    homes = [os.stat(one) for one in {home, pwd.getpwuid(os.getuid()).pw_dir} if one and os.path.isdir(one)]
    if any(_same(chain[0], one) for one in homes):
        raise Refused("Your home folder itself cannot be a project. Choose a folder in it.")
    own = os.stat(data) if os.path.isdir(data) else None
    if own and any(_same(one, own) for one in chain + around):
        raise Refused("This folder belongs to Wolfmux itself.")
    # A .git file can name any repository on this Mac: what is founded must hold the folder that was chosen.
    git = os.path.join(path, ".git")
    if not any(_same(one, chain[0]) for one in around) or os.path.islink(git) or not os.path.isdir(git):
        raise Refused("This folder is only a second copy or a part of another project. Choose the main folder.")
    for one in (path, git, os.path.join(git, "config"), os.path.join(git, "hooks")):
        if os.path.lexists(one):
            _only_mine(one)
    return {"root": path, "device": chain[0].st_dev, "inode": chain[0].st_ino}


def main(verb, *rest):
    try:
        said = picked(*rest) if verb == "picked" else json.dumps(top(*rest))
    except Refused as why:
        print(why, file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError, TypeError):
        print("The folder could not be checked.", file=sys.stderr)
        return 1
    print(said)
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
