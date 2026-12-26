# Part of the Encore project (2026-12-26): reads the irises with Google's Face Landmarker (Apache 2.0).
"""Pictures of a face come in on stdin, twenty numbers each go out on stdout. Nothing is kept or sent.

MediaPipe reports usage figures to Google and has no switch for it. So Encore starts this with all networking
blocked by macOS, and it refuses to run when it isn't.
"""
import hashlib
import json
import socket
import sys
import types

SIDE = 512
SHA256 = "64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff"
# Eye corners, upper and lower lid, middle of the iris.
EYES = ((33, 133, 159, 145, 468), (362, 263, 386, 374, 473))


def network_is_blocked() -> bool:
    """Only knocks on this Mac's own door: a block forbids it, without one it is refused or answered."""
    with socket.socket() as s:
        s.settimeout(1)
        try:
            s.connect(("127.0.0.1", 9))
        except PermissionError:
            return True
        except OSError:
            pass
    return False


def measure(points, shapes: dict) -> list[float]:
    """Iris across and up, the model's own guess at the same, and how open the eyes are, in eye widths."""
    both = []
    for a, b, upper, lower, iris in EYES:
        (ax, ay), (bx, by), (ux, uy), (lx, ly), (ix, iy) = (points[i] for i in (a, b, upper, lower, iris))
        dx, dy = bx - ax, by - ay
        width2 = max(1e-9, dx * dx + dy * dy)
        mx, my = ix - (ax + bx) / 2, iy - (ay + by) / 2
        both.append(((mx * dx + my * dy) / width2, (mx * dy - my * dx) / width2, (((ux - lx) ** 2 + (uy - ly) ** 2) / width2) ** 0.5))
    x, y, opening = (sum(v) / 2 for v in zip(*both))

    def shape(name: str) -> float:
        return shapes.get(name, 0.0)

    left = (shape("eyeLookOutLeft") + shape("eyeLookInRight")) / 2
    right = (shape("eyeLookInLeft") + shape("eyeLookOutRight")) / 2
    up = (shape("eyeLookUpLeft") + shape("eyeLookUpRight")) / 2
    down = (shape("eyeLookDownLeft") + shape("eyeLookDownRight")) / 2
    # A fifth, so they are about as big as the others.
    return [x, y, (right - left) / 5, (up - down) / 5, opening]


def marks(points, pose) -> list[float]:
    """Both corners and the iris of each eye, across and down in parts of the picture, and the way the face points: right, up, towards the camera."""
    places = [v for a, b, _, _, iris in EYES for i in (a, b, iris) for v in points[i]]
    return places + [float(pose[row][2]) for row in range(3)]


def main() -> int:
    if not network_is_blocked():
        print("The network isn't blocked, so this won't run", file=sys.stderr)
        return 3
    with open(sys.argv[1], "rb") as f:
        model = f.read()
    if hashlib.sha256(model).hexdigest() != SHA256:
        print("The model file is not the expected one", file=sys.stderr)
        return 4
    import numpy as np

    for unused in ("cv2", "matplotlib", "matplotlib.pyplot", "sounddevice"):  # drawing and sound
        sys.modules.setdefault(unused, types.ModuleType(unused))
    import mediapipe as mp
    from mediapipe.tasks.python import BaseOptions, vision

    reader = vision.FaceLandmarker.create_from_options(vision.FaceLandmarkerOptions(
        base_options=BaseOptions(model_asset_buffer=model), running_mode=vision.RunningMode.VIDEO,
        num_faces=1, output_face_blendshapes=True, output_facial_transformation_matrixes=True))
    pictures, answers = sys.stdin.buffer, sys.stdout
    print("ready", file=answers, flush=True)
    clock = 0
    while len(raw := pictures.read(SIDE * SIDE * 4)) == SIDE * SIDE * 4:
        clock += 50
        rgb = np.ascontiguousarray(np.frombuffer(raw, np.uint8).reshape(SIDE, SIDE, 4)[..., :3])
        found = reader.detect_for_video(mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb), clock)
        answer = None
        if found.face_landmarks and len(found.face_landmarks[0]) >= 478:
            shapes = {c.category_name: c.score for c in found.face_blendshapes[0]} if found.face_blendshapes else {}
            points, poses = [(p.x, p.y) for p in found.face_landmarks[0]], found.facial_transformation_matrixes
            answer = [round(v, 5) for v in measure(points, shapes) + (marks(points, poses[0]) if poses else [])]
        print(json.dumps(answer), file=answers, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
