import asyncio
import json
import math
import threading
import time

import numpy as np
import pytest

from splattwin import contracts, paths
from splattwin.io.live_frame import BODY
from splattwin.mocap import easymocap, play
from splattwin.mocap import track as tracks
from splattwin.mocap.track import JOINTS, PARENTS, Track, forward, rotations
from splattwin.server.stage import frame_ok

J = {name: i for i, name in enumerate(JOINTS)}
FACING_CAMERA = np.array([math.pi, 0.0, 0.0])  # SMPL schaut nach +z und y oben, die Kamera hat y unten


def skeleton() -> np.ndarray:
    """Grobes Skelett in der Ruhehaltung von SMPL (T-Pose, x links der Person, y oben), 24 Gelenke."""
    rest = np.zeros((24, 3))
    for name, p in {
        "pelvis": (0, 0.95, 0), "left_hip": (0.09, 0.9, 0), "right_hip": (-0.09, 0.9, 0),
        "spine1": (0, 1.05, 0), "spine2": (0, 1.2, 0), "spine3": (0, 1.3, 0), "neck": (0, 1.5, 0),
        "head": (0, 1.6, 0), "left_knee": (0.1, 0.5, 0), "right_knee": (-0.1, 0.5, 0),
        "left_ankle": (0.1, 0.08, 0), "right_ankle": (-0.1, 0.08, 0), "left_foot": (0.1, 0, 0.13),
        "right_foot": (-0.1, 0, 0.13), "left_collar": (0.07, 1.42, 0), "right_collar": (-0.07, 1.42, 0),
        "left_shoulder": (0.18, 1.45, 0), "right_shoulder": (-0.18, 1.45, 0), "left_elbow": (0.45, 1.45, 0),
        "right_elbow": (-0.45, 1.45, 0), "left_wrist": (0.7, 1.45, 0), "right_wrist": (-0.7, 1.45, 0),
    }.items():  # fmt: skip
        rest[J[name]] = p
    rest[22], rest[23] = (0.78, 1.45, 0), (-0.78, 1.45, 0)  # Haende von SMPL
    return rest


def track(n=1, orient=(0.0, 0.0, 0.0), transl=(0.0, 0.0, 0.0), pose=None) -> Track:
    body = np.zeros((n, 63)) if pose is None else pose
    return Track(30, np.tile(orient, (n, 1)), body, np.tile(transl, (n, 1)), skeleton()[:22])


def test_rest_pose_is_the_skeleton_moved():
    joints, world = forward(track(transl=(1, 2, 3)))
    assert np.allclose(joints[0], skeleton()[:22] + (1, 2, 3))
    assert np.allclose(world[0], np.eye(3))


def test_root_turns_around_the_pelvis():
    joints, _ = forward(track(orient=(0, 0, math.pi / 2)))  # Vierteldrehung um z: links zeigt nach oben
    rest = skeleton()
    assert np.allclose(joints[0, 0], rest[0])
    arm = joints[0, J["left_wrist"]] - joints[0, J["left_shoulder"]]
    assert np.allclose(arm, (0, 0.52, 0), atol=1e-9)


def test_a_joint_moves_only_what_hangs_on_it():
    pose = np.zeros((1, 63))
    pose[0, 3 * (J["left_elbow"] - 1) + 1] = -math.pi / 2  # Ellbogen beugen: Unterarm nach vorn
    joints, _ = forward(track(pose=pose))
    rest = skeleton()
    moved = [j for j in range(22) if not np.allclose(joints[0, j], rest[j])]
    assert moved == [J["left_wrist"]]
    assert np.allclose(joints[0, J["left_wrist"]] - rest[J["left_elbow"]], (0, 0, 0.25), atol=1e-9)


def test_parents_come_first():
    assert all(p < j for j, p in enumerate(PARENTS))


def test_easymocap_rh_th_become_orient_and_transl():
    """EasyMocap dreht um den Ursprung des Modells: Punkt = R(Rh) * Modell + Th. Gleiche Gelenke danach."""
    rng = np.random.default_rng(1)
    n, rest = 5, skeleton()
    poses, Rh, Th = rng.normal(0, 0.4, (n, 69)), rng.normal(0, 1, (n, 3)), rng.normal(0, 1, (n, 3))
    model, _ = forward(Track(30, np.zeros((n, 3)), poses[:, :63], np.zeros((n, 3)), rest[:22]))
    expected = np.einsum("nij,nkj->nki", rotations(Rh), model) + Th[:, None]
    t = easymocap.convert(poses, Rh, Th, rest, 30)
    assert np.allclose(forward(t)[0], expected)
    assert not np.allclose(t.transl, Th)
    # smplfull: 72 Werte, die ersten drei sind 0
    full = np.concatenate([np.zeros((n, 3)), poses], axis=1)
    assert np.allclose(easymocap.convert(full, Rh, Th, rest, 30).body_pose, t.body_pose)


def test_easymocap_reads_the_result_folder(tmp_path):
    rest = skeleton()
    (tmp_path / "smpl").mkdir()
    for n in range(3):
        person = {
            "id": 0,
            "Rh": [[math.pi, 0, 0]],
            "Th": [[0, 0.1 * n, 3]],
            "poses": [[0.0] * 69],
            "shapes": [[0.0] * 10],
        }
        (tmp_path / "smpl" / f"{n:06d}.json").write_text(json.dumps({"annots": [person]}))
    (tmp_path / "joints3d.json").write_text(json.dumps({"rest": rest.tolist(), "frames": []}))
    (tmp_path / "meta.json").write_text(json.dumps({"fps": "30000/1001"}))
    t = easymocap.read(tmp_path)
    assert len(t) == 3 and t.fps == pytest.approx(29.97, abs=0.01)
    assert t.rest.shape == (22, 3) and t.betas.shape == (10,)
    with pytest.raises(SystemExit):
        easymocap.read(tmp_path / "leer")
    # splattwin track: als track.json nach Vertrag daneben, gleiche Gelenke
    easymocap.run(tmp_path)
    again = tracks.read(tmp_path / "track.json")
    assert (again.source, again.model) == ("easymocap", "smpl")
    assert np.allclose(forward(again)[0], forward(t)[0], atol=1e-4)


def test_track_file_follows_the_contract(tmp_path):
    rng = np.random.default_rng(2)
    t = Track(
        25,
        rng.normal(0, 1, (4, 3)),
        rng.normal(0, 0.4, (4, 63)),
        rng.normal(0, 1, (4, 3)),
        skeleton()[:22],
        "gvhmr",
        "smplx",
    )
    tracks.write(tmp_path / "track.json", t)
    data = json.loads((tmp_path / "track.json").read_text())
    assert "betas" not in data and len(data["body_pose"][0]) == 63
    again = tracks.read(tmp_path / "track.json")
    assert (again.fps, again.source, again.model, again.betas) == (25, "gvhmr", "smplx", None)
    assert np.allclose(again.body_pose, t.body_pose, atol=1e-5)
    # ungleich viele Bilder kann das Schema nicht ausdruecken, der Leser prueft es
    data["transl"] = data["transl"][:-1]
    (tmp_path / "kurz.json").write_text(json.dumps(data))
    with pytest.raises(contracts.ContractError, match="ungleich viele Bilder"):
        tracks.read(tmp_path / "kurz.json")
    del data["rest"]
    (tmp_path / "kurz.json").write_text(json.dumps(data))
    with pytest.raises(contracts.ContractError, match="rest"):
        tracks.read(tmp_path / "kurz.json")


def test_track_is_found_by_file_folder_or_name(tmp_path, monkeypatch):
    monkeypatch.setattr(paths, "MOCAP", tmp_path)
    for source in ("easymocap", "gvhmr"):
        (tmp_path / source / "tanz").mkdir(parents=True)
    file = tmp_path / "easymocap" / "tanz" / "track.json"
    file.write_text("{}")
    assert tracks.locate(str(file)) == file and tracks.locate(str(file.parent)) == file
    assert tracks.locate("tanz") == file
    (tmp_path / "gvhmr" / "tanz" / "track.json").write_text("{}")
    with pytest.raises(SystemExit, match="Mehrere"):
        tracks.locate("tanz")
    with pytest.raises(SystemExit, match="Keine Bewegung"):
        tracks.locate("fehlt")


def test_live_frame_of_a_person_facing_the_camera():
    f = play.live_frames(track(orient=FACING_CAMERA, transl=(0.3, 0, 4)))[0]
    pts = f.pts
    assert all(pts[i] is not None for i in BODY)
    assert np.allclose(np.add(pts[23], pts[24]), 0, atol=1e-9)  # relativ zur Mitte der Huefte
    assert pts[11][0] > 0 > pts[12][0]  # x = links der Person
    assert pts[11][1] > 0.4 and pts[27][1] < -0.7  # y oben: Schultern ueber, Fuesse unter der Huefte
    assert pts[31][2] > pts[27][2] and pts[0][2] > 0  # z zum Betrachter: Zehen und Nase vorn
    assert pts[7][0] > 0 > pts[8][0]  # linkes Ohr links
    assert np.allclose(f.face_q, (0, 0, 0, 1), atol=1e-9)  # Blick in die Kamera = keine Drehung
    assert f.height == pytest.approx(0) and f.pos == (0, 0)


def test_live_frames_height_position_and_head():
    n = 20
    pose = np.zeros((n, 63))
    pose[10:, 3 * (J["head"] - 1) + 1] = 0.5  # Kopf dreht nach links der Person
    t = track(n, orient=FACING_CAMERA, pose=pose)
    t.transl[:, 2] = 4
    t.transl[15:, 1] = 0.3  # in die Knie: in der Kamera ist y unten
    t.transl[5:, 0] = 0.5  # Schritt nach rechts im Bild
    frames = play.live_frames(t)
    assert frames[0].height == pytest.approx(0) and frames[-1].height == pytest.approx(-0.3)
    assert frames[-1].pos[0] - frames[0].pos[0] == pytest.approx(0.5)
    assert frames[1].t - frames[0].t == pytest.approx(1000 / 30)
    x, y, z, w = frames[-1].face_q
    assert (x, z) == pytest.approx((0, 0), abs=1e-9) and 2 * math.atan2(y, w) == pytest.approx(0.5)
    assert play.live_frames(t, move=False)[-1].pos == (0, 0)


def test_tilted_camera_is_levelled():
    """Kamera schaut 20 Grad nach unten: Die Person steht im Kamerabild schraeg, auf der Buehne gerade."""
    tilt = rotations(np.array([math.radians(20), 0, 0]))
    orient = tilt @ rotations(FACING_CAMERA)
    angle = math.acos((np.trace(orient) - 1) / 2)
    axis = np.array([orient[2, 1] - orient[1, 2], orient[0, 2] - orient[2, 0], orient[1, 0] - orient[0, 1]])
    t = track(3, orient=axis / (2 * math.sin(angle)) * angle, transl=(0, 0, 4))
    spine = lambda f: np.subtract(f.pts[11], f.pts[23])  # noqa: E731
    assert abs(spine(play.live_frames(t, level=False)[0])[2]) > 0.15
    level = play.live_frames(t)[0]
    assert abs(spine(level)[2]) < 1e-6
    assert np.allclose(level.face_q, (0, 0, 0, 1), atol=1e-6)


def test_frames_arrive_on_the_stage_in_order(tmp_path):
    """Schickt einen kurzen Track an einen echten Server und liest ihn als Zuschauer wieder."""
    import uvicorn
    import websockets

    from splattwin.server import app as server

    dist = tmp_path / "dist"
    dist.mkdir()
    for page in ("index", "live", "control", "login"):
        (dist / f"{page}.html").write_text(page)
    app = server.create_app(web_dist=dist, runs=tmp_path / "runs", stage_dir=tmp_path / "stage")
    srv = uvicorn.Server(uvicorn.Config(app, port=0, log_level="error"))
    thread = threading.Thread(target=srv.run, daemon=True)
    thread.start()
    while not srv.started:
        time.sleep(0.01)
    port = srv.servers[0].sockets[0].getsockname()[1]
    frames = play.live_frames(track(4, orient=FACING_CAMERA, transl=(0, 0, 4)))

    async def run() -> list[bytes]:
        got: list[bytes] = []
        async with websockets.connect(f"ws://127.0.0.1:{port}/ws/stage") as viewer:

            async def watch() -> None:
                async for msg in viewer:
                    if isinstance(msg, bytes):
                        got.append(msg)

            task = asyncio.create_task(watch())
            meta = {"name": "Test", "run": "lauf"}
            await play.send(frames, f"ws://127.0.0.1:{port}/ws/send?slot=B", meta)
            await asyncio.sleep(0.2)
            task.cancel()
        return got

    try:
        got = asyncio.run(run())
    finally:
        srv.should_exit = True
        thread.join(5)
    assert got and all(m[0] == 1 and frame_ok(m[1:]) for m in got)  # Byte 0: Platz B
    times = [int.from_bytes(m[3:7], "little") for m in got]
    assert times == sorted(times) and times[-1] == 100
