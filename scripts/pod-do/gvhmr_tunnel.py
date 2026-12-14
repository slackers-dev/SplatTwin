"""SSH-Tunnel zum GVHMR-Server auf dem Pod: ws://127.0.0.1:8765 hier -> 127.0.0.1:8765 auf dem Pod.

poddo oeffnet am Pod nur Port 22 und hat (noch) keinen Befehl fuer Tunnel. Dieses Skript nimmt die
SSH-Verbindung, die poddo selbst benutzt (Adresse, Schluessel, Host-Schluessel), und startet ssh -N -L.
Laeuft mit dem Python von poddo, im Projektordner:

  ~/.local/share/uv/tools/poddo/bin/python scripts/pod-do/gvhmr_tunnel.py [lokaler Port] [Port am Pod]
"""

import os
import sys

from poddo.cli import _ctx
from poddo.pod import Pods

local = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
remote = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
cfg, api, project = _ctx()
pods = Pods(api, cfg, project)
pod = pods.find("gvhmr")
if not pod:
    sys.exit("Kein Pod fuer gvhmr. Starten mit: poddo run --detach gvhmr-server")
r = pods.remote(pod)
# ssh nimmt bei doppelten Optionen den ersten Wert: ControlPath von poddo herausnehmen
opts = r._opts()
for i in range(len(opts) - 1, 0, -1):
    if opts[i - 1] == "-o" and opts[i].startswith("ControlPath="):
        del opts[i - 1 : i + 1]
args = [
    "ssh",
    *opts,
    # eigene Verbindung: die gemeinsame von poddo (ControlMaster) schliesst nach einer Weile ohne Befehle,
    # und ein Tunnel darin ginge mit ihr zu
    "-o",
    "ControlMaster=no",
    "-o",
    "ControlPath=none",
    "-N",
    "-o",
    "ExitOnForwardFailure=yes",
    "-o",
    "ServerAliveInterval=15",
    "-L",
    f"127.0.0.1:{local}:127.0.0.1:{remote}",
    f"{r.ssh.user}@{r.ssh.host}",
]
print(
    f"Tunnel: ws://127.0.0.1:{local} -> Pod {pod['id']}:{remote} (Ctrl-C beendet)",
    flush=True,
)
os.execvp("ssh", args)
