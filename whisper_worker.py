"""Local-only streaming worker. PCM and transcripts travel over pipes, never files."""
import argparse
import base64
import json
import sys
import time

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    args = parser.parse_args()
    import numpy as np
    import mlx_whisper
    # Load model before announcing readiness; no remote model fallback.
    from mlx_whisper.transcribe import ModelHolder
    import mlx.core as mx
    ModelHolder.get_model(args.model, mx.float16)
    print(json.dumps({"ready": True}), flush=True)
    emitted_until = -1.0
    for line in sys.stdin:
        started = time.monotonic()
        try:
            request = json.loads(line)
            samples = np.frombuffer(base64.b64decode(request["audio"], validate=True), dtype="<f4").copy()
            if len(samples) > 16000 * 8:
                raise ValueError("audio chunk exceeds eight seconds")
            tokens = []
            # Skip silence to reduce Whisper hallucinations and needless work.
            if len(samples) and float(np.sqrt(np.mean(samples ** 2))) > 0.002:
                result = mlx_whisper.transcribe(
                    samples, path_or_hf_repo=args.model, language=request["language"],
                    initial_prompt=request["prompt"], word_timestamps=True,
                    condition_on_previous_text=False, temperature=0.0, verbose=None,
                    no_speech_threshold=0.6,
                )
                base = float(request["start"])
                for segment in result.get("segments", []):
                    if segment.get("no_speech_prob", 0) > 0.6:
                        continue
                    for word in segment.get("words", []):
                        end = base + float(word["end"])
                        if end <= emitted_until + 0.08:
                            continue
                        text = word["word"].strip()
                        if text:
                            tokens.append({"text": text, "start": base + float(word["start"])})
                            emitted_until = max(emitted_until, end)
            print(json.dumps({"tokens": tokens, "seconds": time.monotonic() - started}, ensure_ascii=False), flush=True)
        except Exception as error:
            print(json.dumps({"error": str(error)}), flush=True)

if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(json.dumps({"error": str(error)}), flush=True)
        sys.exit(1)
