#!/usr/bin/env python3
"""Test-only CONNECT proxy and TLS peer; binds IPv4 loopback and never forwards."""
import base64
import json
import pathlib
import signal
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading


def openssl(*args):
    subprocess.run(['/usr/bin/openssl', *args], check=True, stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL, timeout=20)


def certificate(directory, name, host):
    key = directory / (name + '-ca.key')
    ca = directory / (name + '-ca.pem')
    config = directory / (name + '-ca.cnf')
    config.write_text('[req]\ndistinguished_name=dn\nx509_extensions=ca\n[dn]\n'
                      '[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n')
    openssl('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-sha256', '-days', '2',
            '-subj', '/CN=Native workspace test CA', '-keyout', str(key), '-out', str(ca),
            '-config', str(config))
    leaf_key = directory / (name + '-leaf.key')
    csr = directory / (name + '.csr')
    leaf = directory / (name + '-leaf.pem')
    ext = directory / (name + '.ext')
    ext.write_text('basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\n'
                   'extendedKeyUsage=serverAuth\nsubjectAltName=DNS:' + host + '\n')
    openssl('req', '-new', '-newkey', 'rsa:2048', '-nodes', '-sha256',
            '-subj', '/CN=' + host, '-keyout', str(leaf_key), '-out', str(csr))
    openssl('x509', '-req', '-sha256', '-days', '2', '-in', str(csr), '-CA', str(ca),
            '-CAkey', str(key), '-CAcreateserial', '-out', str(leaf), '-extfile', str(ext))
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(leaf), str(leaf_key))
    return ca, context


def read_headers(sock):
    data = b''
    while b'\r\n\r\n' not in data:
        part = sock.recv(1)
        if not part or len(data) >= 16384:
            raise ValueError('invalid headers')
        data += part
    return data.decode('iso-8859-1').split('\r\n')


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            self.request.settimeout(10)
            connect = read_headers(self.request)[0].split(' ')
            if len(connect) != 3 or connect[0] != 'CONNECT' or not connect[1].endswith(':443'):
                return
            host = connect[1][:-4].lower()
            if host not in ('fixture.example.invalid', 'wrong.fixture.example.invalid',
                            'untrusted.fixture.example.invalid'):
                return
            with self.server.lock:
                self.server.connect_counts[host] = self.server.connect_counts.get(host, 0) + 1
            self.request.sendall(b'HTTP/1.1 200 Connection Established\r\n\r\n')
            context = self.server.untrusted if host == 'untrusted.fixture.example.invalid' else self.server.trusted
            with context.wrap_socket(self.request, server_side=True) as peer:
                lines = read_headers(peer)
                parts = lines[0].split(' ')
                if len(parts) != 3 or parts[0] != 'POST':
                    return
                path = parts[1]
                headers_in = {}
                for line in lines[1:]:
                    if ':' in line:
                        name, value = line.split(':', 1)
                        headers_in[name.lower()] = value.strip()
                length = int(headers_in.get('content-length', '-1'))
                if not 0 <= length <= 4096:
                    return
                request_body = b''
                while len(request_body) < length:
                    piece = peer.recv(length - len(request_body))
                    if not piece:
                        return
                    request_body += piece
                body_valid = json.loads(request_body) == {'path': 'synthetic/file.bin'}
                has_cookie = 'cookie' in headers_in
                bearer_valid = headers_in.get('authorization') == 'Bearer omb_sess_' + 'x' * 43
                prefix = '/api/threads/thread-1/messages/'
                if not path.startswith(prefix) or not path.endswith('/file'):
                    return
                mode = path[len(prefix):-len('/file')]
                if mode not in ('success', 'redirect', 'redirect-target', 'forbidden', 'cookie', 'check', 'stats'):
                    return
                with self.server.lock:
                    self.server.request_counts[mode] = self.server.request_counts.get(mode, 0) + 1
                    self.server.observations[mode] = {'cookiePresent': has_cookie, 'bearerValid': bearer_valid,
                                                      'bodyValid': body_valid}
                    if mode == 'redirect-target':
                        self.server.redirect_count += 1
                    target_count = self.server.redirect_count
                    connect_counts = dict(self.server.connect_counts)
                    request_counts = dict(self.server.request_counts)
                    observations = dict(self.server.observations)
                status, headers, body = '200 OK', [], bytes(range(256)) * 257
                if mode == 'redirect':
                    status = '302 Found'
                    headers.append('Location: https://fixture.example.invalid/api/threads/thread-1/messages/redirect-target/file')
                elif mode == 'forbidden':
                    status = '403 Forbidden'
                elif mode == 'cookie':
                    headers.append('Set-Cookie: fixture=value; Path=/; Secure')
                elif mode == 'stats':
                    body = json.dumps({'redirectCount': target_count, 'connections': connect_counts,
                                       'requests': request_counts, 'observations': observations}).encode()
                header = ('HTTP/1.1 ' + status + '\r\nContent-Type: application/octet-stream\r\n' +
                          'Content-Disposition: attachment; filename="fixture.bin"\r\n' +
                          ''.join(h + '\r\n' for h in headers) +
                          'Content-Length: ' + str(len(body)) + '\r\nConnection: close\r\n\r\n').encode()
                peer.sendall(header + body)
        except (OSError, ValueError, ssl.SSLError):
            return


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = False


def main():
    with tempfile.TemporaryDirectory(prefix='native-tls-fixture-') as tmp:
        directory = pathlib.Path(tmp)
        ca, trusted = certificate(directory, 'trusted', 'fixture.example.invalid')
        _, untrusted = certificate(directory, 'other', 'untrusted.fixture.example.invalid')
        with Server(('127.0.0.1', 0), Handler) as server:
            server.trusted, server.untrusted = trusted, untrusted
            server.lock = threading.Lock()
            server.redirect_count = 0
            server.connect_counts = {}
            server.request_counts = {}
            server.observations = {}
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            der = ssl.PEM_cert_to_DER_cert(ca.read_text())
            print(json.dumps({'port': server.server_address[1], 'ca': base64.b64encode(der).decode()}), flush=True)
            sys.stdin.readline()
            server.shutdown()
            thread.join(timeout=5)


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    main()
