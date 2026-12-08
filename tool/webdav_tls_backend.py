"""Disposable loopback WsgiDAV backend for strict TLS and auth live tests."""

import argparse
import json
import secrets
import subprocess
import tempfile
from pathlib import Path

from cheroot.ssl.builtin import BuiltinSSLAdapter
from cheroot.wsgi import Server
from wsgidav.wsgidav_app import WsgiDAVApp


def certificates(path):
    def openssl(*args):
        subprocess.run(["openssl", *args], cwd=path, check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256",
            "-days", "1", "-subj", "/CN=Pica disposable WebDAV CA",
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-keyout", "ca.key", "-out", "ca.pem")
    openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-sha256",
            "-subj", "/CN=Pica disposable WebDAV server",
            "-keyout", "server.key", "-out", "server.csr")
    (path / "server.ext").write_text(
        "basicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\n"
        "subjectAltName=IP:127.0.0.1\n", encoding="ascii")
    openssl("x509", "-req", "-in", "server.csr", "-CA", "ca.pem",
            "-CAkey", "ca.key", "-CAcreateserial", "-days", "1", "-sha256",
            "-extfile", "server.ext", "-out", "server.pem")
    for name in ("ca.key", "server.key"):
        (path / name).chmod(0o600)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--auth-mode", choices=("basic", "digest"), required=True)
    args = parser.parse_args()
    root = args.root.absolute()
    if (not root.is_dir() or root.resolve() != root or any(root.iterdir())
            or not root.name.startswith("pica-dav-tls-")
            or not 0 <= args.port <= 65535):
        parser.error("Use a new empty non-symlink pica-dav-tls-* directory "
                     "and a valid port (0 selects a free port)")
    root.chmod(0o700)
    data = root / "data"
    data.mkdir()
    fixture = root / "fixture.json"
    try:
        with tempfile.TemporaryDirectory(prefix="certs-", dir=root) as temporary:
            certs = Path(temporary)
            certificates(certs)
            user, password = "pica-fixture", secrets.token_hex(24)
            app = WsgiDAVApp({
                "provider_mapping": {"/": str(data)},
                "simple_dc": {"user_mapping": {"*": {
                    user: {"password": password},
                }}},
                "http_authenticator": {
                    "accept_basic": args.auth_mode == "basic",
                    "accept_digest": args.auth_mode == "digest",
                    "default_to_digest": args.auth_mode == "digest",
                },
                "verbose": 0,
            })
            server = Server(("127.0.0.1", args.port), app)
            server.ssl_adapter = BuiltinSSLAdapter(
                str(certs / "server.pem"), str(certs / "server.key"))
            try:
                server.prepare()
                url = f"https://127.0.0.1:{server.bind_addr[1]}"
                with fixture.open("x", encoding="utf-8") as output:
                    json.dump({
                        "protocol": "pica-webdav-tls-fixture-v1",
                        "url": url,
                        "user": user,
                        "password": password,
                        "authMode": args.auth_mode,
                        "caFile": f"{certs.name}/ca.pem",
                    }, output)
                fixture.chmod(0o600)
                print(f"WEBDAV_TLS_READY {url} {args.auth_mode}", flush=True)
                server.serve()
            except KeyboardInterrupt:
                pass
            finally:
                server.stop()
    finally:
        fixture.unlink(missing_ok=True)
        # Preserve any unexpected remote data instead of deleting it recursively.
        data.rmdir()


if __name__ == "__main__":
    main()
