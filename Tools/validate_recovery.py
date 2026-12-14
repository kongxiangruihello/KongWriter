"""Terminate a KongWriter process after debounced checkpoint persistence."""
from pathlib import Path
import json
import subprocess
import sys
from tempfile import TemporaryDirectory
import time


def main(executable):
    with TemporaryDirectory() as directory:
        writer = subprocess.Popen([executable, "--journal-test", directory])
        try:
            deadline = time.monotonic() + 9
            while time.monotonic() < deadline and writer.poll() is None:
                if list(Path(directory).glob("*.delta")):
                    break
                time.sleep(.05)
            assert list(Path(directory).glob("*.delta")), "No delta during continuous typing"
            writer.kill()
            assert writer.wait(timeout=5) < 0
            subprocess.run([executable, "--check-journal", directory], check=True, timeout=12)
        finally:
            if writer.poll() is None:
                writer.kill()
                writer.wait(timeout=5)
    # A second run keeps typing through the next full snapshot. Validate the
    # base alone as an older reader would, without using the new index.
    with TemporaryDirectory() as directory:
        writer = subprocess.Popen([executable, "--journal-test", directory])
        try:
            deadline = time.monotonic() + 24
            while time.monotonic() < deadline and writer.poll() is None:
                files = list(Path(directory).glob("*.json"))
                if files:
                    record = json.loads(files[0].read_bytes())
                    if record["document"]["chapters"][0]["title"].startswith("连续写作"):
                        break
                time.sleep(.1)
            else:
                raise AssertionError("No new full checkpoint during continuous typing")
            writer.kill()
            writer.wait(timeout=5)
            for index in Path(directory).glob("*.index"):
                index.unlink()
            subprocess.run([executable, "--check-journal", directory], check=True, timeout=12)
            print("Periodic full checkpoint reopened without an index.")
        finally:
            if writer.poll() is None:
                writer.kill()
                writer.wait(timeout=5)
    with TemporaryDirectory() as directory:
        ready = Path(directory) / "ready"
        writer = subprocess.Popen([executable, "--write-recovery-test", directory])
        try:
            deadline = time.monotonic() + 14
            while not ready.exists() and time.monotonic() < deadline and writer.poll() is None:
                time.sleep(.05)
            assert ready.exists() and writer.poll() is None, "KongWriter did not persist two checkpoints"
            writer.kill()
            assert writer.wait(timeout=5) < 0
            subprocess.run([executable, "--read-recovery-test", directory], check=True, timeout=12)
        finally:
            if writer.poll() is None:
                writer.kill()
                writer.wait(timeout=5)


if __name__ == "__main__":
    main(sys.argv[1])
