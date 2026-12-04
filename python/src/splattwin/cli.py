"""Einstieg fuer alles auf der Kommandozeile: `uv run splattwin <befehl>`.

serve       lokaler Server fuer die Seiten (Buehne, Regie, Viewer) und das Live-Tracking der Mac-App
process     eine Aufnahme ganz durchrechnen (Splat, Kopf, Gelenke)
splat       Video -> Splat (einzelner Schritt)
merge-head  Kopf-Splat auf Koerper-Splat setzen (einzelner Schritt)
rig         Gelenke im Splat bestimmen (einzelner Schritt)
avatar      Mesh-Avatar (GLB, z. B. von Avaturn) als Lauf ablegen
track       Ergebnis von EasyMocap als track.json ablegen (gemeinsames Format fuer Bewegung)
play        Bewegung aus einer track.json auf der Buehne abspielen
"""

import argparse

from splattwin import paths


def main(argv: list[str] | None = None) -> None:
    ap = argparse.ArgumentParser(
        prog="splattwin", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    sub = ap.add_subparsers(dest="command", required=True, metavar="befehl")

    p = sub.add_parser("serve", help="lokaler Server (Seiten, Kalibrierung, Aufnahmen, Buehne)")
    p.add_argument("port", type=int, nargs="?", default=8931)
    p.add_argument("--lan", action="store_true", help="auch im lokalen Netz erreichbar (Buehne, Presenter-Login)")
    p.add_argument("--public", action="store_true", help="hinter einem Tunnel mit HTTPS (Login-Cookie nur ueber HTTPS)")

    p = sub.add_parser("process", help="Aufnahme ganz durchrechnen")
    p.add_argument("capture", help="Name der Aufnahme oder Pfad zu data/captures/<name>.json")

    from splattwin.pipeline import splat

    p = sub.add_parser(
        "splat", help="Video -> Splat", description=splat.__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    splat.add_arguments(p)

    p = sub.add_parser("merge-head", help="Kopf-Splat auf Koerper-Splat setzen")
    p.add_argument("body", help="Lauf mit dem Koerper (Name oder Ordner)")
    p.add_argument("head", help="Lauf mit dem Kopf (Name oder Ordner)")

    p = sub.add_parser("rig", help="Gelenke im Splat bestimmen (rig.json)")
    p.add_argument("run", help="Lauf (Name oder Ordner)")

    p = sub.add_parser("avatar", help="Mesh-Avatar (GLB) als Lauf ablegen (avatar.glb, rig.json)")
    p.add_argument("glb", help="GLB mit Skelett wie bei Mixamo, z. B. von Avaturn")
    p.add_argument("run", help="Lauf (Name oder Ordner)")

    p = sub.add_parser("track", help="Ergebnis von EasyMocap als track.json ablegen (contracts/track-smplx)")
    p.add_argument("name", help="Name oder Ordner (data/mocap/easymocap/<name>)")

    p = sub.add_parser("play", help="Bewegung aus einer Datei auf der Buehne abspielen, wie live aus der Mac-App")
    p.add_argument("track", help="track.json, ihr Ordner oder der Name (data/mocap/<quelle>/<name>)")
    p.add_argument("--slot", choices=["A", "B"], default="A", help="Platz auf der Buehne")
    p.add_argument("--run", default="", help="Lauf fuer den Avatar, z. B. avaturn-kevin (sonst der Roboter)")
    p.add_argument("--name", default="", help="Namensschild (sonst das Verfahren, z. B. easymocap)")
    p.add_argument("--port", type=int, default=8931, help="Port des Servers auf diesem Rechner")
    p.add_argument("--loop", action="store_true", help="wiederholen bis Ctrl-C")
    p.add_argument("--still", action="store_true", help="Figur bleibt an ihrem Platz")

    args = ap.parse_args(argv)
    if args.command == "serve":
        from splattwin.server.app import serve

        serve(args.port, args.lan, args.public)
    elif args.command == "process":
        from splattwin.pipeline import process

        process.run(args.capture)
    elif args.command == "splat":
        splat.run(args)
    elif args.command == "merge-head":
        from splattwin.pipeline import merge_head

        merge_head.run(paths.run_dir(args.body), paths.run_dir(args.head))
    elif args.command == "rig":
        from splattwin.pipeline import rig

        rig.run(paths.run_dir(args.run))
    elif args.command == "avatar":
        from pathlib import Path

        from splattwin.pipeline import mesh_avatar

        mesh_avatar.run(Path(args.glb), paths.run_dir(args.run))
    elif args.command == "track":
        from pathlib import Path

        from splattwin.mocap import easymocap

        folder = Path(args.name)
        easymocap.run(folder if folder.exists() else paths.MOCAP / "easymocap" / args.name)
    elif args.command == "play":
        import asyncio

        from splattwin.mocap import play
        from splattwin.mocap import track as tracks

        track = tracks.read(tracks.locate(args.track))
        frames = play.live_frames(track, move=not args.still)
        print(f"{len(frames)} Bilder mit {track.fps:g} pro Sekunde auf Platz {args.slot}", flush=True)
        url = f"ws://127.0.0.1:{args.port}/ws/send?slot={args.slot}"
        try:
            asyncio.run(play.send(frames, url, {"name": args.name or track.source, "run": args.run}, loop=args.loop))
        except KeyboardInterrupt:
            pass
