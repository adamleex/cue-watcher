"""Build a relocatable, self-contained local macOS app; no host Python needed."""
from pathlib import Path
import concurrent.futures
import os
import shutil
import subprocess
import sys
from sign_app import sign

ROOT = Path(__file__).resolve().parent
APP = ROOT / "dist/Cue Watch.app"
FRAMEWORK = Path(sys.base_prefix)
RUNTIME = APP / "Contents/Resources/runtime"
PYTHON = RUNTIME / "python"

def command(*args):
    return subprocess.check_output(list(map(str, args)), text=True, stderr=subprocess.STDOUT)

def copytree(source, target):
    shutil.copytree(source, target, dirs_exist_ok=True, ignore=shutil.ignore_patterns("__pycache__", "*.pyc", ".cache", ".DS_Store"))

def dependencies(path):
    try:
        output = command("otool", "-L", path)
        ids = set()
        for line in command("otool", "-D", path).splitlines():
            if line and not line.endswith(":") and not "(architecture " in line:
                ids.add(line.strip())
        return [line.strip().split(" (compatibility")[0] for line in output.splitlines() if line.startswith("\t") and line.strip().split(" (compatibility")[0] not in ids]
    except subprocess.CalledProcessError:
        return []

def main():
    if APP.exists():
        raise SystemExit(f"Package already exists: {APP}. Move it aside before repackaging.")
    copytree(ROOT / "build/Cue Watch.app", APP)
    (PYTHON / "bin").mkdir(parents=True)
    (PYTHON / "lib").mkdir()
    # The framework's bin/python3.12 is a launcher that respawns Python.app.
    # Embed the actual interpreter so no framework app/path is required.
    shutil.copy2(FRAMEWORK / "Resources/Python.app/Contents/MacOS/Python", PYTHON / "bin/python3.12")
    shutil.copy2(FRAMEWORK / "Python", PYTHON / "lib/libpython3.12.dylib")
    copytree(FRAMEWORK / "lib/python3.12", PYTHON / "lib/python3.12")
    # Replace host-installed packages with exactly the working project environment.
    shutil.rmtree(PYTHON / "lib/python3.12/site-packages")
    copytree(ROOT / ".venv/lib/python3.12/site-packages", PYTHON / "lib/python3.12/site-packages")
    for name in ["test", "idlelib", "ensurepip"]:
        shutil.rmtree(PYTHON / "lib/python3.12" / name, ignore_errors=True)
    shutil.copy2(ROOT / "whisper_worker.py", RUNTIME / "whisper_worker.py")
    copytree(ROOT / "models/whisper-small", RUNTIME / "models/whisper-small")
    fixtures = APP / "Contents/Resources/SelfTest"
    fixtures.mkdir(parents=True, exist_ok=True)
    for name in ["cue.wav", "cue-en.wav"]:
        shutil.copy2(ROOT / "build/fixtures" / name, fixtures / name)
    shutil.copy2(ROOT / "requirements-lock.txt", RUNTIME / "requirements-lock.txt")
    license_file = FRAMEWORK / "lib/python3.12/LICENSE.txt"
    if license_file.exists(): shutil.copy2(license_file, PYTHON / "LICENSE.txt")

    candidates = [PYTHON / "bin/python3.12"] + list(PYTHON.rglob("*.so")) + list(PYTHON.rglob("*.dylib"))
    external_copies = {str(FRAMEWORK / "Python"): PYTHON / "lib/libpython3.12.dylib"}
    processed = set()
    while candidates:
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            scans = list(pool.map(dependencies, candidates))
        next_candidates = []
        for file, deps in zip(candidates, scans):
            if file in processed: continue
            processed.add(file)
            changed = False
            # Strip unused Intel slice, also keeping package size manageable.
            try:
                arches = command("lipo", "-archs", file).strip().split()
                if "arm64" in arches and len(arches) > 1:
                    command("lipo", file, "-thin", "arm64", "-output", file)
                    changed = True
            except subprocess.CalledProcessError:
                pass
            for dep in dict.fromkeys(deps):
                if not dep.startswith("/") or dep.startswith(("/usr/lib/", "/System/Library/")):
                    continue
                target = external_copies.get(dep)
                if target is None:
                    source = Path(dep)
                    if not source.is_file(): raise RuntimeError(f"Unresolved library: {dep} in {file}")
                    target = PYTHON / "lib" / source.name
                    if target.exists(): raise RuntimeError(f"Conflicting external library: {dep}")
                    shutil.copy2(source, target)
                    external_copies[dep] = target
                    next_candidates.append(target)
                replacement = "@loader_path/" + os.path.relpath(target, file.parent)
                command("install_name_tool", "-change", dep, replacement, file)
                changed = True
            if file.suffix == ".dylib":
                command("install_name_tool", "-id", "@loader_path/" + file.name, file)
                changed = True
            if changed:
                command("codesign", "--force", "--sign", "-", file)
        candidates = next_candidates
    copytree(ROOT / "ThirdParty", APP / "Contents/Resources/ThirdParty")
    shutil.copy2(ROOT / "THIRD_PARTY_NOTICES.md", APP / "Contents/Resources/THIRD_PARTY_NOTICES.md")
    shutil.copy2(ROOT / "LICENSE", APP / "Contents/Resources/LICENSE")
    # Reject unexpected outward symlinks; this app must survive workspace deletion.
    for file in APP.rglob("*"):
        if file.is_symlink() and not file.resolve().is_relative_to(APP.resolve()):
            raise RuntimeError(f"External symlink: {file}")
    sign(APP)
    command("codesign", "--verify", "--deep", "--strict", APP)
    print(f"Packaged: {APP}\nAudited native binaries: {len(processed)}\nCopied external libraries: {len(external_copies)}")

if __name__ == "__main__": main()
