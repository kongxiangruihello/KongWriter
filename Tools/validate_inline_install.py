"""Run Sparkle against two disposable bundles on a loopback feed."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from xml.sax.saxutils import quoteattr
import plistlib
import socket
import subprocess
import sys
import time
import uuid


def run(*args, **options):
    return subprocess.run(args, check=True, **options)


def wait_until(test, timeout=45):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        match = test()
        if match:
            return match
        time.sleep(.20)
    raise RuntimeError("Timed out waiting for the disposable Sparkle application")


def swift_tools(root, name):
    return next((root / ".build" / "artifacts").rglob(name))


def prepare(source, destination, settings):
    destination.parent.mkdir(parents=True)
    run("ditto", source, destination)
    plist = destination / "Contents" / "Info.plist"
    info = plistlib.loads(plist.read_bytes())
    info.update(settings)
    plist.write_bytes(plistlib.dumps(info))


def verify_source_windows(binary, scratch):
    home_receipt = scratch / "home-receipt"
    source_receipt = scratch / "source-windows.txt"
    source_windows = {"txt": "plain", "md": "markdown", "html": "html"}
    expected = []
    for suffix, kind in source_windows.items():
        (scratch / f"sample.{suffix}").write_text("KongWriter 《論語》𠮷", encoding="utf-8")
        expected += [f"new-{kind}", f"open-{kind}"]
    (scratch / "page.css").write_text(".note { color: rgb(12, 34, 56); }", encoding="utf-8")
    with (scratch / "sample.html").open("a", encoding="utf-8") as page:
        page.write("""
        <meta charset="utf-8"><link rel="stylesheet" href="./page.css">
        <script>
        window.addEventListener("load", () => {
            const style = getComputedStyle(document.querySelector(".note"));
            document.body.dataset.preview = style.display + "|" + style.color;
        });
        </script>
        """)
    with subprocess.Popen([binary, "--home-launch-test", home_receipt]) as home:
        try:
            wait_until(home_receipt.exists, timeout=30)
            assert home_receipt.read_text() == "KongWriter home"
            print("The packaged app opened the writing home at launch.", flush=True)
            wait_until(source_receipt.exists, timeout=55)
            actual = source_receipt.read_text().splitlines()
            assert actual == expected, f"Source windows: {actual}"
        finally:
            home.terminate()
            home.wait(timeout=10)
    chrome = Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    if chrome.is_file():
        rendered = run(chrome, "--headless", "--no-first-run", "--no-default-browser-check",
                       f"--user-data-dir={scratch / 'browser-profile'}", "--dump-dom",
                       (scratch / "sample.html").as_uri(), timeout=30, capture_output=True, encoding="utf-8")
        assert 'data-preview="flex|rgb(12, 34, 56)"' in rendered.stdout, rendered.stdout
        assert "浏览器预览𠮷" in rendered.stdout, rendered.stdout
        print("Chrome rendered the latest HTML, JavaScript, embedded and relative CSS.", flush=True)
    print("The packaged app created and opened TXT, Markdown, and HTML in their source editor.", flush=True)


def main():
    root = Path(__file__).resolve().parent.parent
    signer = swift_tools(root, "sign_update")
    with TemporaryDirectory() as temporary:
        scratch = Path(temporary).resolve()
        base = scratch / "base"
        run("ditto", "-x", "-k", root / "dist" / "KongWriter-development.zip", base)
        source = base / "KongWriter.app"
        binary = source / "Contents" / "MacOS" / "KongWriter"
        fixture = scratch / "serve"
        fixture.mkdir()
        disconnect = fixture / "disconnect"

        class UpdateHandler(SimpleHTTPRequestHandler):
            def do_GET(self):
                if self.path.endswith(".zip") and disconnect.exists():
                    self.connection.shutdown(socket.SHUT_RDWR)
                    self.close_connection = True
                else:
                    super().do_GET()

        server = ThreadingHTTPServer(("127.0.0.1", 0), partial(UpdateHandler, directory=fixture))
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        origin = f"http://127.0.0.1:{server.server_port}"
        secret = scratch / "temporary-key"
        key_script = (
            "import CryptoKit; import Foundation; "
            "let key = Curve25519.Signing.PrivateKey(); "
            "try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1])); "
            "print(key.publicKey.rawRepresentation.base64EncodedString())"
        )
        public = run("swift", "-e", key_script, str(secret), capture_output=True, text=True).stdout.strip()
        secret.chmod(0o600)
        receipt = scratch / "receipt"
        prefs = "com.kongwriter.inline-test." + uuid.uuid4().hex
        shared = {
            "CFBundleIdentifier": prefs,
            "SUEnableAutomaticChecks": False,
            "SUFeedURL": origin + "/appcast.xml",
            "SUPublicEDKey": public,
            "SURequireSignedFeed": True,
            "SUVerifyUpdateBeforeExtraction": True,
            "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True, "NSAllowsArbitraryLoads": True},
            "KongWriterHarnessReceipt": str(receipt),
        }
        old = scratch / "installed" / "KongWriter.app"
        new = scratch / "next" / "KongWriter.app"
        prepare(source, old, {
            **shared,
            "CFBundleVersion": "16",
            "KongWriterReleaseTag": "v0.1.0-alpha.16",
            # The temporary Objective-C installer driver has no Swift document classes.
            "CFBundleDocumentTypes": [],
            "UTImportedTypeDeclarations": [],
        })
        prepare(source, new, {**shared, "CFBundleVersion": "17", "KongWriterReleaseTag": "v0.1.0-alpha.17"})
        framework = source / "Contents" / "Frameworks"
        old_executable = old / "Contents" / "MacOS" / "KongWriter"
        run("clang", "-fobjc-arc", "-F", framework, "-framework", "Cocoa", "-framework", "Sparkle",
            "-Wl,-rpath,@executable_path/../Frameworks", root / "Tools" / "InlineUpdateHarness.m",
            "-o", old_executable)
        for app in (old, new):
            run("codesign", "--force", "--sign", "-", app)
            run("codesign", "--verify", "--deep", "--strict", app)
        asset = fixture / "KongWriter-17.zip"
        run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", new, asset)
        archive = asset.read_bytes()
        signature = run(signer, "-p", "--ed-key-file", secret, asset, capture_output=True, text=True).stdout.strip()
        feed = fixture / "appcast.xml"
        feed.write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
            '<channel><title>KongWriter disposable update test</title><item><title>alpha.17</title>'
            '<sparkle:version>17</sparkle:version><sparkle:shortVersionString>0.1.0</sparkle:shortVersionString>'
            f'<enclosure url={quoteattr(origin + "/" + asset.name)} length="{len(archive)}" '
            f'type="application/octet-stream" sparkle:edSignature={quoteattr(signature)} /></item></channel></rss>',
            encoding="utf-8",
        )
        run(signer, "--ed-key-file", secret, feed)
        run(signer, "--verify", "--ed-key-file", secret, feed)
        checkpoints = scratch / "checkpoints"
        with subprocess.Popen([binary, "--write-recovery-test", checkpoints]) as saved:
            wait_until(lambda: (checkpoints / "ready").exists(), timeout=15)
            saved.kill()
            saved.wait(timeout=5)

        def version():
            try:
                return plistlib.loads((old / "Contents" / "Info.plist").read_bytes())["CFBundleVersion"]
            except FileNotFoundError:
                return None

        procs = []
        relaunch = None
        try:
            disconnect.touch()
            dropped = subprocess.Popen([old_executable])
            procs.append(dropped)
            dropped.wait(timeout=60)
            assert receipt.read_text().startswith("rejected: "), receipt.read_text()
            assert version() == "16"
            run("codesign", "--verify", "--deep", "--strict", old)
            print("Disconnected transfer rejected; alpha.16 still installed.", flush=True)
            disconnect.unlink()
            receipt.unlink()
            asset.unlink()
            incomplete = subprocess.Popen([old_executable])
            procs.append(incomplete)
            incomplete.wait(timeout=60)
            assert receipt.read_text().startswith("rejected: "), receipt.read_text()
            assert version() == "16"
            run("codesign", "--verify", "--deep", "--strict", old)
            print("Missing network asset rejected; alpha.16 still installed.", flush=True)
            receipt.unlink()

            # Change the archive without changing the advertised signature or length.
            asset.write_bytes(bytes([archive[0] ^ 1]) + archive[1:])
            rejected = subprocess.Popen([old_executable])
            procs.append(rejected)
            rejected.wait(timeout=60)
            assert receipt.read_text().startswith("rejected: "), receipt.read_text()
            assert version() == "16"
            run("codesign", "--verify", "--deep", "--strict", old)
            print("Changed archive rejected; alpha.16 still installed.", flush=True)

            asset.write_bytes(archive)
            receipt.unlink()
            installed = subprocess.Popen([old_executable])
            procs.append(installed)
            wait_until(lambda: version() == "17", timeout=70)
            installed.wait(timeout=20)
            run("codesign", "--verify", "--deep", "--strict", old)

            def new_pid():
                listing = run("ps", "-axo", "pid=,command=", capture_output=True, text=True).stdout
                for line in listing.splitlines():
                    fields = line.split(None, 1)
                    if len(fields) == 2 and fields[1] == str(old_executable) and int(fields[0]) != installed.pid:
                        return int(fields[0])
                return None

            relaunch = wait_until(new_pid, timeout=30)
            run(old_executable, "--read-recovery-test", checkpoints, timeout=18)
            print("Sparkle replaced alpha.16 with alpha.17, relaunched it and both draft checkpoints reopened.", flush=True)
        finally:
            if relaunch:
                import os
                import signal
                try:
                    os.kill(relaunch, signal.SIGTERM)
                except ProcessLookupError:
                    pass
            for process in procs:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=8)
            server.shutdown()

        verify_source_windows(binary, scratch)


if __name__ == "__main__":
    main()
