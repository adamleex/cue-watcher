"""Actual local ASR + production cue rules on synthetic speech, not a Zoom test."""
import base64
import json
import os
from pathlib import Path
import selectors
import subprocess
import sys
import wave
import argparse
import numpy as np

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--model', default='whisper-small')
args = parser.parse_args()
env = dict(os.environ, HF_HUB_OFFLINE="1", NUMBA_CACHE_DIR=str(root / "build/numba-cache"))
worker = subprocess.Popen(
    [sys.executable, "-u", str(root / "whisper_worker.py"), "--model", str(root / "models" / args.model)],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, text=True,
)

def receive():
    selector = selectors.DefaultSelector()
    selector.register(worker.stdout, selectors.EVENT_READ)
    try:
        if not selector.select(90):
            raise TimeoutError("worker did not respond within 90 seconds")
        line = worker.stdout.readline()
        if not line:
            raise RuntimeError("worker exited: " + worker.stderr.read()[-1500:])
        result = json.loads(line)
        if "error" in result:
            raise RuntimeError(result["error"])
        return result
    finally:
        selector.close()

def send(samples, language, start):
    worker.stdin.write(json.dumps({"audio": base64.b64encode(samples.astype("<f4").tobytes()).decode(), "language": language, "start": start, "prompt": "Adam."}) + "\n")
    worker.stdin.flush()
    return receive()

try:
    assert receive().get("ready")
    assert send(np.zeros(64000, np.float32), "zh", 0)["tokens"] == []
    print("PASS: silence does not emit names", flush=True)
    failures = []
    for filename, language, start in [("cue.wav", "zh", 10), ("cue-en.wav", "en", 20)]:
        with wave.open(str(root / "build/fixtures" / filename)) as f:
            assert f.getframerate() == 16000 and f.getnchannels() == 1 and f.getsampwidth() == 2
            samples = np.frombuffer(f.readframes(f.getnframes()), dtype="<i2").astype(np.float32) / 32768
        assert 0 < len(samples) <= 128000, "fixture must be nonempty and <= 8 seconds"
        result = send(samples, language, start)
        text = " ".join(t["text"] for t in result["tokens"])
        # Swift stitches Chinese tokens without introducing whitespace.
        if language == "zh":
            text = "".join(t["text"] for t in result["tokens"])
        classification = subprocess.check_output([str(root / "build/classify"), text], text=True).strip()
        print(json.dumps({"fixture": filename, "text": text, "classification": classification, "seconds": result["seconds"]}, ensure_ascii=False), flush=True)
        if classification != "question": failures.append(filename)
    assert not failures, "real transcripts did not trigger direct cue: " + str(failures)
    print("PASS: synthetic Chinese + English audio -> local ASR -> production cue detector", flush=True)
finally:
    worker.terminate()
    try:
        worker.wait(timeout=10)
    except subprocess.TimeoutExpired:
        worker.kill()
