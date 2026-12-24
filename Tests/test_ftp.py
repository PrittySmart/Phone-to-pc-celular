#!/usr/bin/env python3
"""Local scripted server exercises the exact native FTP engine shipped in the app."""
import ctypes as C, pathlib, tempfile, subprocess, socket, socketserver, threading, platform, os
ROOT=pathlib.Path(__file__).resolve().parents[1]
CANCEL=C.CFUNCTYPE(C.c_int,C.c_void_p)
PROGRESS=C.CFUNCTYPE(None,C.c_void_p,C.c_uint64,C.c_uint64,C.c_char_p)
class Options(C.Structure):
    _fields_=[("host",C.c_char_p),("port",C.c_int),("username",C.c_char_p),("password",C.c_char_p),
              ("directory",C.c_char_p),("cancel",CANCEL),("progress",PROGRESS),("context",C.c_void_p)]
class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address=True
    daemon_threads=True
class Handler(socketserver.StreamRequestHandler):
    def reply(self,x):self.wfile.write((x+"\r\n").encode());self.wfile.flush()
    def handle(self):
        self.request.settimeout(10);passive=None;rename=None
        self.reply("220-Test FTP");self.reply("220 Ready")
        try:
            for line in self.rfile:
                try: cmd,arg=(line.decode().strip().split(" ",1)+[""])[:2]
                except UnicodeError:break
                absolute=arg.startswith("/")
                if cmd in ["SIZE","STOR","RNFR","RNTO"]:
                    if absolute:
                        assert arg.startswith("/data/pkg/")
                        arg=arg.removeprefix("/data/pkg/")
                if cmd=="USER": self.reply("331 Password")
                elif cmd=="PASS":self.reply("230 Logged in" if arg=="" else "530 Bad password")
                elif cmd=="TYPE":self.reply("200 Binary" if arg=="I" else "500")
                elif cmd=="CWD":self.reply("250 OK" if self.server.folder else "550 Missing")
                elif cmd=="MKD":self.server.folder=True;self.reply("257 Created")
                elif cmd=="SIZE":
                    if arg not in self.server.files:self.reply("550 Missing")
                    elif self.server.bad_size and arg.endswith(".part"):self.reply("213 "+str(len(self.server.files[arg])+1))
                    else:self.reply("213 "+str(len(self.server.files[arg])))
                elif cmd=="EPSV" and self.server.pasv:self.reply("502 Unsupported")
                elif cmd in ["EPSV","PASV"]:
                    if passive:passive.close()
                    passive=socket.socket();passive.bind(("127.0.0.1",0));passive.listen(1);passive.settimeout(5)
                    port=passive.getsockname()[1]
                    if cmd=="EPSV":self.reply(f"229 Entering Extended Passive Mode (|||{port}|)")
                    else:self.reply(f"227 Entering Passive Mode (203,0,113,1,{port//256},{port%256})")
                elif cmd=="STOR":
                    self.server.attempts.append((absolute,arg))
                    if self.server.refuse == "both" or (self.server.refuse == "absolute" and absolute):
                        self.reply("550 Read-only test directory" if not absolute else "550 Absolute path rejected")
                        passive.close();passive=None
                        continue
                    self.reply("150 Opening")
                    sock,_=passive.accept();sock.settimeout(5);buf=bytearray()
                    with sock:
                        while True:
                            data=sock.recv(65536)
                            if not data:break
                            buf.extend(data)
                    self.server.files[arg]=bytes(buf)
                    passive.close();passive=None;self.reply("226 Complete")
                elif cmd=="RNFR":
                    rename=arg;self.reply("350 Rename")
                elif cmd=="RNTO":
                    self.server.files[arg]=self.server.files.pop(rename);self.reply("250 Renamed")
                else:self.reply("502 Unsupported")
        except (OSError,ConnectionError):pass
        finally:
            if passive:passive.close()
def main():
    with tempfile.TemporaryDirectory() as tmp:
        root=pathlib.Path(tmp); dylib=root/("ftp.dylib" if platform.system()=="Darwin" else "ftp.so")
        subprocess.run(["cc","-std=c11","-Wall","-Wextra","-Werror","-O2","-fPIC",
                        "-dynamiclib" if platform.system()=="Darwin" else "-shared",str(ROOT/"App/ftp.c"),"-o",str(dylib)],check=True)
        lib=C.CDLL(str(dylib))
        lib.ftp_test.argtypes=[C.POINTER(Options),C.c_char_p,C.c_size_t]
        lib.ftp_upload.argtypes=[C.POINTER(Options),C.c_char_p,C.c_char_p,C.c_char_p,C.c_size_t]
        server=Server(("127.0.0.1",0),Handler);server.folder=False;server.files={};server.pasv=False;server.bad_size=False;server.refuse=None;server.attempts=[]
        threading.Thread(target=server.serve_forever,daemon=True).start()
        file=root/"input.pkg";data=os.urandom(4*1024*1024+31);file.write_bytes(data)
        done=[];flag=[False]
        @CANCEL
        def cancel(_):return flag[0]
        @PROGRESS
        def progress(_,sent,total,stage):done.append((sent,total,stage))
        opts=Options(b"127.0.0.1",server.server_address[1],b"anonymous",b"",b"/data/pkg",cancel,progress,None)
        msg=C.create_string_buffer(2048)
        assert lib.ftp_test(C.byref(opts),msg,len(msg))==0,msg.value
        assert b"FTP login works" in msg.value
        print("PASS login and missing folder diagnosis")
        def upload(name):
            return lib.ftp_upload(C.byref(opts),os.fsencode(file),name,msg,len(msg))
        assert upload(b"test-1.pkg")==0,msg.value
        assert server.files["test-1.pkg"]==data and not any(x.endswith(".part") for x in server.files)
        assert done[-1][0]==len(data) and done[-1][1]==len(data)
        assert b"verified" in msg.value
        print("PASS automatic folder creation, EPSV binary upload, byte progress and final rename")
        server.pasv=True
        assert upload(b"test-2.pkg")==0,msg.value
        assert server.files["test-2.pkg"]==data
        print("PASS PASV fallback; server-advertised host ignored")
        assert upload(b"test-2.pkg")<0 and b"already exists" in msg.value
        assert server.files["test-2.pkg"]==data
        print("PASS refuses known existing destination")
        server.bad_size=True
        assert upload(b"test-3.pkg")<0 and b"does not match" in msg.value
        assert "test-3.pkg" not in server.files and server.files["test-3.pkg.part"]==data
        print("PASS size mismatch leaves .part, never final package")
        server.bad_size=False
        server.refuse="absolute";server.attempts.clear()
        assert upload(b"compatible.pkg")==0,msg.value
        assert server.files["compatible.pkg"]==data
        assert server.attempts==[(True,"compatible.pkg.part"),(False,"compatible.pkg.part")]
        print("PASS retry relative path after 550 on absolute path")
        server.refuse="both";server.attempts.clear()
        assert upload(b"denied.pkg")<0
        assert b"550 Read-only test directory" in msg.value and b"550 Absolute path rejected" in msg.value,msg.value
        assert "denied.pkg" not in server.files and "denied.pkg.part" not in server.files
        assert len(server.attempts)==2
        print("PASS both 550 responses reported without uploading any bytes")
        server.refuse=None;flag[0]=True
        assert upload(b"test-4.pkg")<0 and b"Cancelled" in msg.value
        assert "test-4.pkg" not in server.files
        print("PASS cancelled request")
        flag[0]=False;opts.password=b"bad"
        assert lib.ftp_test(C.byref(opts),msg,len(msg))<0 and b"login failed" in msg.value
        print("PASS invalid login")
        server.shutdown();server.server_close()
        print("All FTP tests passed; physical PS4/iPhone not tested.")
if __name__=="__main__":main()
