"""Deterministic loopback DNS answers for Mihomo API and integration tests."""
import socket
import socketserver
import struct
import threading


class _Answer(socketserver.BaseRequestHandler):
    def handle(self):
        query, sock = self.request
        end = 12
        while query[end]:
            end += query[end] + 1
        kind = struct.unpack_from("!H", query, end + 1)[0]
        answer = b""
        if kind in (1, 28):
            address = (
                socket.inet_pton(socket.AF_INET, "192.0.2.38")
                if kind == 1
                else socket.inet_pton(socket.AF_INET6, "2001:db8::38")
            )
            answer = b"\xc0\x0c" + struct.pack("!HHIH", kind, 1, 90, len(address)) + address
        sock.sendto(
            query[:2]
            + b"\x81\x80"
            + struct.pack("!HHHH", 1, int(bool(answer)), 0, 0)
            + query[12 : end + 5]
            + answer,
            self.client_address,
        )


class DNSFixture(socketserver.ThreadingUDPServer):
    def __init__(self):
        super().__init__(("127.0.0.1", 0), _Answer)
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def mixin(self):
        return {
            "mixin": {
                "dns": {
                    "enable": True,
                    "ipv6": True,
                    "nameserver": ["udp://127.0.0.1:" + str(self.server_address[1])],
                }
            }
        }

    def __exit__(self, *exc):
        self.shutdown()
        super().__exit__(*exc)
