"""Disposable WsgiDAV backend with response ETags omitted for live tests."""

import argparse
from pathlib import Path

from cheroot.wsgi import Server
from wsgidav.wsgidav_app import WsgiDAVApp


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--port", type=int, required=True)
    args = parser.parse_args()
    root = args.root.absolute()
    if (not root.is_dir() or root.resolve() != root or any(root.iterdir())
            or not 1 <= args.port <= 65535):
        parser.error("Use a new empty non-symlink directory and a valid port")
    app = WsgiDAVApp({
        "provider_mapping": {"/": str(root)},
        "simple_dc": {"user_mapping": {"*": True}},
        "http_authenticator": {"accept_basic": True, "accept_digest": False},
        "verbose": 1,
    })

    def without_etag(environ, start_response):
        def respond(status, headers, exc_info=None):
            return start_response(status, [
                (name, value) for name, value in headers
                if name.lower() != "etag"
            ], exc_info)

        return app(environ, respond)

    server = Server(("127.0.0.1", args.port), without_etag)
    try:
        server.start()
    except KeyboardInterrupt:
        pass
    finally:
        server.stop()


if __name__ == "__main__":
    main()
