"""Optional short-lived LAN download for FileTrans's test APK only."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from ipaddress import IPv4Interface, IPv4Network, IPv4Address
import json
from pathlib import Path
import secrets
import subprocess
import sys
import time

APK = Path(__file__).resolve().parents[1] / 'dist' / 'FileTrans-test.apk'
PRIVATE = [IPv4Network(n) for n in ('10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16')]


def interfaces():
    output = subprocess.check_output(['ip', '-j', '-4', 'addr', 'show', 'up', 'scope', 'global'])
    for dev in json.loads(output):
        for addr in dev['addr_info']:
            iface = IPv4Interface((addr['local'], addr['prefixlen']))
            if any(iface.ip in block for block in PRIVATE):
                yield dev['ifname'], iface


def select_interface():
    options = list(interfaces())
    if not options:
        sys.exit('未找到内网 IPv4 地址，请检查电脑的局域网连接。')
    if len(options) == 1:
        return options[0][1]
    for index, (name, iface) in enumerate(options, 1):
        print(f'{index}. {name}  {iface.ip}')
    choice = input('输入与手机在同一局域网的网卡序号并回车：').strip()
    if choice not in map(str, range(1, len(options) + 1)):
        sys.exit('未选择网卡，已退出。')
    return options[int(choice) - 1][1]


def show_qr(url):
    # OpenCV is optional. Keep the link local, including QR generation.
    if not sys.stdout.isatty():
        return
    try:
        import cv2
    except ImportError:
        return
    if not hasattr(cv2, 'QRCodeEncoder_create'):
        return
    try:
        code = cv2.QRCodeEncoder_create().encode(url)
    except cv2.error:
        return
    # Two pixels per terminal cell, with a white quiet zone on all sides.
    code = cv2.copyMakeBorder(code, 4, 5, 4, 4, cv2.BORDER_CONSTANT, value=255)
    for top, bottom in zip(code[::2], code[1::2]):
        row = ''.join(' ▀▄█'[(not a) + 2 * (not b)]
                      for a, b in zip(top, bottom))
        print('\033[30;107m' + row + '\033[0m')


class Download(BaseHTTPRequestHandler):
    timeout = 10

    def log_message(self, *args):
        pass  # Avoid logging the private URL.

    def do_HEAD(self):
        self.send_apk(False)

    def do_GET(self):
        self.send_apk(True)

    def send_apk(self, body):
        if self.path != self.server.download_path or time.monotonic() >= self.server.expires:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'application/vnd.android.package-archive')
        self.send_header('Content-Disposition', f'attachment; filename="{APK.name}"')
        self.send_header('Content-Length', str(len(self.server.apk)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        if body:
            self.wfile.write(self.server.apk)


class LocalServer(ThreadingHTTPServer):
    def verify_request(self, request, client_address):
        peer = IPv4Address(client_address[0])
        return peer in self.network and any(peer in block for block in PRIVATE)

    def handle_error(self, request, client_address):
        if not isinstance(sys.exception(), (ConnectionError, TimeoutError)):
            super().handle_error(request, client_address)


def main():
    iface = select_interface()
    # Serve a snapshot so a rebuild cannot change the file during a download.
    apk = APK.read_bytes()
    with LocalServer((str(iface.ip), 0), Download) as server:
        server.network = iface.network
        server.apk = apk
        server.download_path = f'/{secrets.token_urlsafe(16)}/{APK.name}'
        server.expires = time.monotonic() + 600
        server.timeout = 1
        url = f'http://{iface.ip}:{server.server_port}{server.download_path}'
        print('仅供可信局域网临时使用。HTTP 未加密，10 分钟后停止接受下载，按 Ctrl+C 提前关闭。')
        print('手机或平板扫描二维码或在浏览器打开以下地址下载 APK。')
        print(url, flush=True)
        show_qr(url)
        while time.monotonic() < server.expires:
            server.handle_request()


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        print()
    except (OSError, subprocess.CalledProcessError) as exc:
        sys.exit(f'无法分享 APK，请直接复制安装包到手机。{exc}')
