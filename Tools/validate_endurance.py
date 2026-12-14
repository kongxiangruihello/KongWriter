"""Sample resident memory of a single macOS process with 50 concurrent offscreen editors."""
import subprocess
import sys
import time


def run(binary, seconds=28_800):
    if not 1 <= seconds <= 86_400:
        raise ValueError("duration out of range")
    samples = []
    with subprocess.Popen([binary, "--verify-endurance", str(seconds)]) as child:
        try:
            start = time.monotonic()
            while child.poll() is None:
                value = subprocess.run(["ps", "-o", "rss=", "-p", str(child.pid)],
                                       capture_output=True, text=True, check=False).stdout.strip()
                if value.isdecimal():
                    samples.append(int(value))
                if time.monotonic() - start > seconds + 120:
                    raise TimeoutError("Window test timed out")
                time.sleep(1 if seconds < 300 else 10)
            if child.returncode or not samples or time.monotonic() - start < seconds:
                raise RuntimeError(f"Editor exercise did not complete, status={child.returncode}")
        finally:
            if child.poll() is None:
                child.kill()
    print(f"RSS samples={len(samples)} peak={max(samples)/1024:.1f} MiB final={samples[-1]/1024:.1f} MiB")


if __name__ == "__main__":
    run(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 28_800)
