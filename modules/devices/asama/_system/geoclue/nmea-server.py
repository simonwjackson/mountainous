"""dmail's NMEA socket, as GeoClue sees it. nmea-server.py LATITUDE, or refuse."""
import os, socket, sys, time

path, what = "/run/dmail/nmea.sock", sys.argv[1]
os.makedirs("/run/dmail", exist_ok=True)
if os.path.exists(path):
    os.unlink(path)
s = socket.socket(socket.AF_UNIX)
s.bind(path)
os.chmod(path, 0o666)
s.listen()


def line(body):
    check = 0
    for b in body.encode():
        check ^= b
    return f"${body}*{check:02X}\r\n"


while True:
    reader, _ = s.accept()
    print("reader", flush=True)
    while what != "refuse":
        now = time.strftime("%H%M%S.00", time.gmtime())
        where = f"{what}00.00000,N,01100.00000,E"
        try:
            reader.sendall((line(f"GPGGA,{now},{where},1,08,1.5,500.0,M,47.0,M,,")
                            + line(f"GPRMC,{now},A,{where},0.00,0.0,{time.strftime('%d%m%y', time.gmtime())},,,A")).encode())
        except OSError:
            break
        time.sleep(1)
    reader.close()
