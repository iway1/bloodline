#!/usr/bin/env python3
"""Offline checks for the asset helper. No account, credits or game checkout required."""
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "skills/bloodline"))
import asset


class Assets(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        env = patch.dict(os.environ, FAL_KEY="test", BLOODLINE_GAME=str(self.root))
        env.start()
        self.addCleanup(env.stop)

    def test_capture(self):
        for sub in ("tools", "build/captures"):
            (self.root / sub).mkdir(parents=True)
        (self.root / "tools/capture.ts").touch()
        command = self.root / "slop"
        command.write_text("""#!/bin/sh
set -e
test "$*" = "capture waddle 300..600 --seed 1 --size 360x640 --seat 0 --clean --final"
echo clip > build/captures/output.mp4
echo "$PWD/build/captures/output.mp4"
""")
        command.chmod(0o700)
        output = self.root / "clip.mp4"
        asset.main(["capture", "waddle", "300..600", "--size", "360x640", "--seat", "0", "--clean",
                    "--final", "--output", str(output)])
        self.assertEqual(output.read_text(), "clip\n")

    def test_fal(self):
        for cmd, field, suffix, model, payload in [
            (["reaction", "surprised", "--aspect", "9:16"], "video", "mp4", "bytedance/seedance-2.5/text-to-video",
             dict(prompt="surprised", draft=True, aspect_ratio="9:16", duration="5", generate_audio=False)),
            (["narrate", "Hello", "--voice", "Bill"], "audio", "mp3", "fal-ai/elevenlabs/tts/turbo-v2.5",
             dict(text="Hello", voice="Bill"))]:
            dest = self.root / ("result." + suffix)
            media = "https://example.org/media"
            replies = [dict(request_id="id", status_url=asset.QUEUE+"status", response_url=asset.QUEUE+"result"),
                       dict(status="IN_QUEUE"), dict(status="COMPLETED"), {field: dict(url=media)}]
            with patch.object(asset, "build_opener") as client, patch.object(asset.time, "sleep"), \
                    patch.object(asset, "urlopen", return_value=io.BytesIO(b"content")) as download:
                send = client.return_value.open
                send.side_effect = [io.BytesIO(json.dumps(r).encode()) for r in replies]
                asset.main(cmd + ["--output", str(dest)])
                request = send.call_args_list[0].args[0]
                self.assertEqual(request.full_url, asset.QUEUE + model)
                self.assertEqual(request.headers["Authorization"], "Key test")
                self.assertEqual(json.loads(request.data), payload)
                download.assert_called_once_with(media, timeout=180)
                self.assertEqual(dest.read_bytes(), b"content")

    def test_reject_foreign_queue(self):
        dest = self.root / "speech.mp3"
        with patch.object(asset, "build_opener") as client:
            send = client.return_value.open
            send.return_value = io.BytesIO(b'{"request_id":"id","status_url":"https://example.org"}')
            with self.assertRaises(ValueError):
                asset.main(["narrate", "hello", "--output", str(dest)])
            self.assertEqual(send.call_count, 1)
            self.assertFalse(dest.exists())


if __name__ == "__main__":
    unittest.main()
