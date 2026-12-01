#!/usr/bin/env python3
"""Test-only CONNECT proxy and TLS peer; binds IPv4 loopback and never forwards."""
import base64
import json
import pathlib
import signal
import socket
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
    return ca, leaf, context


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
        self.server.bump('tcp_accepted')
        try:
            self.request.settimeout(10)
            connect = read_headers(self.request)[0].split(' ')
            if len(connect) != 3 or connect[0] != 'CONNECT' or not connect[1].endswith(':443'):
                self.server.bump('connect_invalid')
                return
            self.server.bump('connect_valid')
            host = connect[1][:-4].lower()
            if host not in ('fixture.example.invalid', 'wrong.fixture.example.invalid',
                            'untrusted.fixture.example.invalid'):
                self.server.bump('host_rejected')
                return
            self.server.bump('host_allowed')
            with self.server.lock:
                self.server.connect_counts[host] = self.server.connect_counts.get(host, 0) + 1
            self.request.sendall(b'HTTP/1.1 200 Connection Established\r\n\r\n')
            self.server.bump('tunnel_sent')
            context = self.server.untrusted if host == 'untrusted.fixture.example.invalid' else self.server.trusted
            with context.wrap_socket(self.request, server_side=True) as peer:
                self.server.bump('tls_established')
                lines = read_headers(peer)
                self.server.bump('http_headers')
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
                self.server.bump('http_body_complete')
                request_json = json.loads(request_body)
                body_valid = request_json == {'path': 'synthetic/file.bin'}
                has_cookie = 'cookie' in headers_in
                bearer_valid = headers_in.get('authorization') == 'Bearer omb_sess_' + 'x' * 43
                prefix = '/api/threads/thread-1/messages/'
                if not path.startswith(prefix) or not path.endswith('/file'):
                    return
                mode = path[len(prefix):-len('/file')]
                if mode == 'message_1':
                    if request_json == {'path': 'fixture.bin'}:
                        mode = 'files3_success'
                    elif request_json == {'path': 'denied.bin'}:
                        mode = 'files3_forbidden'
                    else:
                        return
                    body_valid = True
                if mode not in ('success', 'redirect', 'redirect-target', 'forbidden', 'cookie', 'check', 'stats',
                                'files3_success', 'files3_forbidden'):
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
                elif mode in ('forbidden', 'files3_forbidden'):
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
                self.server.bump('response_sent')
        except socket.timeout:
            self.server.bump('timeout')
        except ssl.SSLError as error:
            self.server.bump('tls_error')
            # Do not emit exception text, SNI, peer data or certificate content.
            reasons = {
                'TLSV1_ALERT_UNKNOWN_CA': 'tls_alert_unknown_ca',
                'SSLV3_ALERT_CERTIFICATE_UNKNOWN': 'tls_alert_certificate_unknown',
                'SSLV3_ALERT_BAD_CERTIFICATE': 'tls_alert_bad_certificate',
                'SSLV3_ALERT_HANDSHAKE_FAILURE': 'tls_alert_handshake_failure',
                'TLSV1_ALERT_PROTOCOL_VERSION': 'tls_alert_protocol_version',
                'WRONG_VERSION_NUMBER': 'tls_wrong_version',
                'NO_SHARED_CIPHER': 'tls_no_shared_cipher',
                'UNSUPPORTED_PROTOCOL': 'tls_unsupported_protocol',
                'UNEXPECTED_EOF_WHILE_READING': 'tls_unexpected_eof',
            }
            category = reasons.get(error.reason, 'tls_other')
            if isinstance(error, ssl.SSLEOFError):
                category = 'tls_unexpected_eof'
            self.server.bump(category)
        except OSError:
            self.server.bump('socket_error')
        except (ValueError, TypeError):
            self.server.bump('input_error')
            return


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = False
    stage_names = ('tcp_accepted', 'connect_invalid', 'connect_valid', 'host_rejected', 'host_allowed',
                   'tunnel_sent', 'tls_established', 'http_headers', 'http_body_complete', 'response_sent',
                   'timeout', 'tls_error', 'socket_error', 'input_error', 'tls_alert_unknown_ca',
                   'tls_alert_certificate_unknown', 'tls_alert_bad_certificate', 'tls_alert_handshake_failure',
                   'tls_alert_protocol_version', 'tls_wrong_version', 'tls_no_shared_cipher',
                   'tls_unsupported_protocol', 'tls_unexpected_eof', 'tls_other')

    def bump(self, stage):
        with self.lock:
            self.stage_counts[stage] += 1


def main():
    with tempfile.TemporaryDirectory(prefix='native-tls-fixture-') as tmp:
        directory = pathlib.Path(tmp)
        ca, leaf, trusted = certificate(directory, 'trusted', 'fixture.example.invalid')
        _, _, untrusted = certificate(directory, 'other', 'untrusted.fixture.example.invalid')
        with Server(('127.0.0.1', 0), Handler) as server:
            server.trusted, server.untrusted = trusted, untrusted
            server.lock = threading.Lock()
            server.stage_counts = {name: 0 for name in Server.stage_names}
            server.redirect_count = 0
            server.connect_counts = {}
            server.request_counts = {}
            server.observations = {}
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            der = ssl.PEM_cert_to_DER_cert(ca.read_text())
            leaf_der = ssl.PEM_cert_to_DER_cert(leaf.read_text())
            print(json.dumps({'port': server.server_address[1], 'ca': base64.b64encode(der).decode(),
                              'leaf': base64.b64encode(leaf_der).decode()}), flush=True)
            for command in sys.stdin:
                if command.strip() != 'diagnostics':
                    break
                with server.lock:
                    counts = dict(server.stage_counts)
                print(json.dumps({'stages': counts}), flush=True)
            server.shutdown()
            thread.join(timeout=5)


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    main()
