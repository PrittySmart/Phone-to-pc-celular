#!/usr/bin/env python3
"""Portable protocol tests, run against the same native code included in the IPA."""
import ctypes
import ipaddress
import os
import pathlib
import platform
import socket
import socketserver
import struct
import subprocess
import tempfile
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
MAGIC = b"sp.udp-over-tcp.arpa"

def exact(s, n):
    out = bytearray()
    while len(out) < n:
        b = s.recv(n-len(out))
        if not b:
            raise EOFError(f"expected {n}, got {len(out)}")
        out.extend(b)
    return bytes(out)

class EchoTCP(socketserver.BaseRequestHandler):
    def handle(self):
        while True:
            b = self.request.recv(65536)
            if not b:
                self.request.shutdown(socket.SHUT_WR)
                return
            self.request.sendall(b)

class EchoUDP(socketserver.BaseRequestHandler):
    def handle(self):
        data, s = self.request
        s.sendto(data, self.client_address)

class TCPServer(socketserver.ThreadingTCPServer):
    daemon_threads=True
class UDPServer(socketserver.ThreadingUDPServer):
    daemon_threads=True
class UDP6Server(UDPServer):
    address_family=socket.AF_INET6

def start_server(cls, handler, host="127.0.0.1"):
    s = cls((host,0),handler)
    threading.Thread(target=s.serve_forever,daemon=True).start()
    return s

def socks(port, dest, dport):
    s=socket.create_connection(("127.0.0.1",port),timeout=5)
    s.sendall(b"\x05\x01\x00")
    assert exact(s,2)==b"\x05\x00"
    try:
        addr=ipaddress.ip_address(dest)
        a=b"\x01"+addr.packed if addr.version==4 else b"\x04"+addr.packed
    except ValueError:
        dest=dest.encode("ascii")
        a=b"\x03"+bytes([len(dest)])+dest
    s.sendall(b"\x05\x01\x00"+a+struct.pack("!H",dport))
    assert exact(s,10)==b"\x05\x00\x00\x01"+bytes(6)
    return s

def udp_echo(s, ip, port, data):
    a=ipaddress.ip_address(ip)
    s.sendall(bytes([0 if a.version==4 else 1])+a.packed+struct.pack("!HH",port,len(data))+data)
    t=exact(s,1)[0]
    address=ipaddress.ip_address(exact(s,4 if t==0 else 16))
    rp,size=struct.unpack("!HH",exact(s,4))
    assert address==a and rp==port and exact(s,size)==data,(address,rp,size)

def run():
    with tempfile.TemporaryDirectory() as tmp:
        libpath=pathlib.Path(tmp)/("relay.dylib" if platform.system()=="Darwin" else "relay.so")
        flag="-dynamiclib" if platform.system()=="Darwin" else "-shared"
        subprocess.run(["cc","-std=c11","-Wall","-Wextra","-Werror","-O2","-pthread","-fPIC",flag,str(ROOT/"App/relay.c"),"-o",str(libpath)],check=True)
        lib=ctypes.CDLL(str(libpath))
        lib.bridge_start.argtypes=[ctypes.c_uint16]
        lib.bridge_start.restype=ctypes.c_int
        lib.bridge_tcp_bytes.restype=ctypes.c_uint64
        lib.bridge_udp_sent.restype=ctypes.c_uint64
        lib.bridge_udp_received.restype=ctypes.c_uint64
        tcp=start_server(TCPServer,EchoTCP)
        udp=start_server(UDPServer,EchoUDP)
        udp2=start_server(UDPServer,EchoUDP)
        servers=[tcp,udp,udp2]
        probe=socket.socket()
        probe.bind(("127.0.0.1",0))
        port=probe.getsockname()[1]
        assert lib.bridge_start(port)!=0, "occupied port must be rejected"
        probe.close()
        try:
            assert lib.bridge_start(port)==0
            assert lib.bridge_running()==1
            assert lib.bridge_start(port)!=0
            with socks(port,"127.0.0.1",tcp.server_address[1]) as s:
                for n in [1,16384,65536,512*1024]:
                    # Concurrent read/write to exercise full duplex without deadlock.
                    data=os.urandom(n)
                    sender=threading.Thread(target=s.sendall,args=(data,))
                    sender.start()
                    assert exact(s,n)==data
                    sender.join(5)
                    assert not sender.is_alive()
                s.shutdown(socket.SHUT_WR)
                assert s.recv(1)==b""
            print("PASS TCP: bidirectional transfer, large payloads and half-close")
            with socks(port,"localhost",tcp.server_address[1]) as s:
                s.sendall(b"domain")
                assert exact(s,6)==b"domain"
            print("PASS domain destination")
            with socket.create_connection(("127.0.0.1",port),timeout=5) as s:
                s.sendall(b"\x05\x01\x02")
                assert exact(s,2)==b"\x05\xff"
            print("PASS unsupported authentication rejected")
            with socks(port,MAGIC.decode(),0) as s:
                for n in (0,1,256,1280,4096):
                    udp_echo(s,"127.0.0.1",udp.server_address[1],os.urandom(n))
                    udp_echo(s,"127.0.0.1",udp2.server_address[1],os.urandom(n))
                try:
                    udp6=start_server(UDP6Server,EchoUDP,"::1")
                    servers.append(udp6)
                except OSError:
                    print("SKIP IPv6: unavailable")
                else:
                    udp_echo(s,"::1",udp6.server_address[1],b"IPv6 datagram")
                    print("PASS IPv6 UDP")
            print("PASS UDP-over-TCP v1: multiple endpoints and datagram sizes")
            assert lib.bridge_udp_sent()>=10 and lib.bridge_udp_received()>=10
            assert lib.bridge_tcp_bytes()>1048576
            with socks(port,"127.0.0.1",tcp.server_address[1]) as active:
                lib.bridge_stop()
                assert not lib.bridge_running()
                assert active.recv(1)==b""
            assert lib.bridge_start(port)==0
            with socks(port,"127.0.0.1",tcp.server_address[1]) as s:
                s.sendall(b"again")
                assert exact(s,5)==b"again"
            print("PASS stop, existing client shutdown, port reuse and reconnect")
        finally:
            lib.bridge_stop()
            for s in servers:
                s.shutdown()
                s.server_close()
    print("ALL RELAY TESTS PASSED (not an iOS hardware/background test)")

if __name__=="__main__":
    run()
