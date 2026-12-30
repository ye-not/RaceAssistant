"""Loopback Chrome CONNECT proxy. TLS stays end to end through the SSH forward."""
import select
import socket
import socketserver
import sys
from pathlib import Path


class Tunnel(socketserver.BaseRequestHandler):
    def handle(self):
        client = self.request
        client.settimeout(10)
        try:
            data = bytearray()
            while b"\r\n\r\n" not in data:
                chunk = client.recv(4096)
                if not chunk or len(data) + len(chunk) > 16384:
                    return
                data.extend(chunk)
            headers, rest = data.split(b"\r\n\r\n", 1)
            line = headers.split(b"\r\n", 1)[0]
            if line != b"CONNECT " + self.server.target + b" HTTP/1.1":
                client.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
                return
            with socket.create_connection(("127.0.0.1", 18443), timeout=10) as upstream:
                client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                upstream.sendall(rest)
                while True:
                    ready, _, _ = select.select([client, upstream], [], [], 90)
                    if not ready:
                        return
                    for src in ready:
                        chunk = src.recv(65536)
                        if not chunk:
                            return
                        (upstream if src is client else client).sendall(chunk)
        except OSError:
            return


if __name__ == "__main__":
    with socketserver.ThreadingTCPServer(("127.0.0.1", 0), Tunnel) as server:
        server.daemon_threads = True
        server.target = ("editor." + sys.argv[1] + ":443").encode("ascii")
        Path(sys.argv[2]).write_text(str(server.server_address[1]))
        server.serve_forever()
