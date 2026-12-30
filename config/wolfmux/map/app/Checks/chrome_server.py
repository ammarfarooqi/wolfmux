"""The made-up map on a loopback port, for the comparison in Chrome only. Not in the app."""

from pathlib import Path
import sys

resources = Path(sys.argv[1]).resolve()
sys.path.insert(0, str(resources))

from made_up_server import MadeUpFeed, NoFolder  # noqa: E402
from server import MapServer, load_assets  # noqa: E402

with MapServer(0, MadeUpFeed(), load_assets(resources / "wolfmux/config/wolfmux/map/web")) as server:
    server.runtime = NoFolder()
    server.owns_endpoint = lambda: True
    print(server.url, flush=True)  # Made-up data: this key opens nothing real.
    server.serve_forever()
