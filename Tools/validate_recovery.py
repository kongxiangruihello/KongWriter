"""Terminate a KongWriter process after debounced checkpoint persistence."""
from pathlib import Path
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
