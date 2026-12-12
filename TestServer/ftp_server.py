#!/usr/bin/env python3
import argparse
import os
import socket
import socketserver
import sys
import threading

DATA = (b"SwiftLoad-FTP-0123456789abcdef" * 8192)[:256 * 1024]


class FTPHandler(socketserver.BaseRequestHandler):
    def setup(self):
        self.passive_listener = None
        self.encoding = "utf-8"

    def sendline(self, text):
        self.request.sendall((text + "\r\n").encode("ascii"))

    def open_passive(self):
        if self.passive_listener:
            self.passive_listener.close()
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        self.passive_listener = listener
        return listener.getsockname()[1]

    def accept_data(self):
        if not self.passive_listener:
            return None
        self.passive_listener.settimeout(10)
        conn, _ = self.passive_listener.accept()
        self.passive_listener.close()
        self.passive_listener = None
        return conn

    def handle(self):
        self.sendline("220 SwiftLoad test FTP")
        rest_offset = 0
        while True:
            data = b""
            while not data.endswith(b"\n"):
                chunk = self.request.recv(1)
                if not chunk:
                    return
                data += chunk
            try:
                line = data.decode("utf-8", "replace").strip()
            except Exception:
                continue
            if not line:
                continue
            parts = line.split(" ", 1)
            command = parts[0].upper()
            argument = parts[1] if len(parts) > 1 else ""

            if command in ("USER", "PASS"):
                self.sendline("230 Logged in")
            elif command == "SYST":
                self.sendline("215 UNIX Type: L8")
            elif command == "FEAT":
                self.request.sendall(b"211 Features:\r\n SIZE\r\n REST STREAM\r\n UTF8\r\n211 End\r\n")
            elif command == "OPTS":
                self.sendline("200 OK")
            elif command == "PWD" or command == "XPWD":
                self.sendline('257 "/" is current directory')
            elif command == "CWD":
                self.sendline("250 OK")
            elif command == "TYPE":
                self.sendline("200 Type set")
            elif command == "NOOP":
                self.sendline("200 OK")
            elif command == "PASV":
                port = self.open_passive()
                p1, p2 = divmod(port, 256)
                self.sendline(f"227 Entering Passive Mode (127,0,0,1,{p1},{p2})")
            elif command == "EPSV":
                port = self.open_passive()
                self.sendline(f"229 Entering Extended Passive Mode (|||{port}|)")
            elif command == "SIZE":
                self.sendline(f"213 {len(DATA)}")
            elif command == "REST":
                try:
                    rest_offset = max(0, min(int(argument), len(DATA)))
                    self.sendline(f"350 Restarting at {rest_offset}")
                except ValueError:
                    self.sendline("501 Bad offset")
            elif command == "RETR":
                if "file.bin" not in argument:
                    self.sendline("550 Not found")
                    continue
                conn = self.accept_data()
                if not conn:
                    self.sendline("425 No passive connection")
                    continue
                self.sendline("150 Opening data connection")
                try:
                    conn.sendall(DATA[rest_offset:])
                    conn.close()
                    self.sendline("226 Transfer complete")
                except OSError:
                    self.sendline("426 Transfer aborted")
                rest_offset = 0
            elif command == "LIST" or command == "NLST":
                conn = self.accept_data()
                if not conn:
                    self.sendline("425 No passive connection")
                    continue
                self.sendline("150 Opening data connection")
                conn.sendall(b"file.bin\r\n")
                conn.close()
                self.sendline("226 Transfer complete")
            elif command == "QUIT":
                self.sendline("221 Bye")
                return
            else:
                self.sendline("502 Command not implemented")

    def finish(self):
        if self.passive_listener:
            self.passive_listener.close()


class ThreadedFTPServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    server = ThreadedFTPServer(("127.0.0.1", args.port), FTPHandler)
    print(f"ready {server.server_address[1]}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
