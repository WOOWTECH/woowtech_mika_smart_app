#!/usr/bin/env python3
"""REST-only loopback extension of the shared TLS fixture; never forwards."""
import signal
import ssl
import sys

sys.dont_write_bytecode = True
import loopback_proxy as fixture


class RESTHandler(fixture.Handler):
    def handle(self):
        self.server.bump('tcp_accepted')
        try:
            self.request.settimeout(10)
            connect = fixture.read_headers(self.request)[0].split(' ')
            if len(connect) != 3 or connect[0] != 'CONNECT' or connect[1] != 'fixture.example.invalid:443':
                self.server.bump('connect_invalid')
                return
            self.server.bump('connect_valid')
            self.server.bump('host_allowed')
            self.request.sendall(b'HTTP/1.1 200 Connection Established\r\n\r\n')
            self.server.bump('tunnel_sent')
            with self.server.trusted.wrap_socket(self.request, server_side=True) as peer:
                self.server.bump('tls_established')
                lines = fixture.read_headers(peer)
                self.server.bump('http_headers')
                parts = lines[0].split(' ')
                if len(parts) != 3 or parts[0] != 'GET':
                    self.server.bump('input_error')
                    return
                headers = {}
                for line in lines[1:]:
                    if ':' in line:
                        name, value = line.split(':', 1)
                        headers[name.lower()] = value.strip()
                if headers.get('authorization') != 'Bearer omb_sess_' + 'x' * 43 or 'cookie' in headers:
                    self.server.bump('input_error')
                    return
                mode = parts[1]
                if mode == '/api/bots/resthold':
                    peer.recv(1)  # The client cancels after the headers counter advances.
                    return
                if mode == '/api/bots/rest304' and headers.get('if-none-match') == '"fixture-v1"':
                    raw = b'HTTP/1.1 304 Not Modified\r\nETag: "fixture-v1"\r\nContent-Length: 2097153\r\nConnection: close\r\n\r\n'
                elif mode == '/api/bots/rest304unconditional':
                    raw = b'HTTP/1.1 304 Not Modified\r\nETag: "fixture-v1"\r\nConnection: close\r\n\r\n'
                elif mode in ('/api/bots/rest204', '/api/bots/rest204wire'):
                    raw = b'HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n'
                    if mode.endswith('wire'):
                        raw += b'X'
                elif mode in ('/api/bots/rest205', '/api/bots/rest205wire'):
                    raw = b'HTTP/1.1 205 Reset Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
                    if mode.endswith('wire'):
                        raw += b'X'
                elif mode == '/api/bots/rest302':
                    raw = (b'HTTP/1.1 302 Found\r\nLocation: https://fixture.example.invalid/api/bots/resttarget\r\n'
                           b'Content-Length: 0\r\nConnection: close\r\n\r\n')
                elif mode in ('/api/bots/restok', '/api/bots/resttarget'):
                    raw = b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}'
                else:
                    self.server.bump('input_error')
                    return
                peer.sendall(raw)
                self.server.bump('response_sent')  # A local send, not proof the client consumed bytes.
        except fixture.socket.timeout:
            self.server.bump('timeout')
        except ssl.SSLError:
            self.server.bump('tls_error')
        except OSError:
            self.server.bump('socket_error')
        except (ValueError, TypeError):
            self.server.bump('input_error')


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    fixture.Handler = RESTHandler
    fixture.main()
