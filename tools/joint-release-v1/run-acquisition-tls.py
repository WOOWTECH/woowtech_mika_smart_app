#!/usr/bin/env python3
"""Synthetic loopback TLS check for the actual candidate transport; no HA or device."""
import hashlib
import os
from pathlib import Path
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import time

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools/native-workspace-test'))
from dependencies import DEPENDENCIES, resolve

java = os.environ.get('JAVA_BIN', 'java')
keytool = str(Path(java).with_name('keytool'))
tink = Path(os.environ['TINK_JAR'])
assert hashlib.sha256(tink.read_bytes()).hexdigest() == '86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e'
scratch = Path(os.environ['JOINT_EXTERNAL_TMP']).resolve()
assert scratch.is_dir() and str(scratch).startswith('/Volumes/')
jars = {d['artifact']: resolve(d) for d in DEPENDENCIES}
compiler = [jars[n] for n in ['kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-script-runtime', 'kotlin-reflect', 'kotlin-daemon-embeddable', 'trove4j', 'kotlinx-coroutines-core-jvm', 'annotations']]
libs = [jars['kotlin-stdlib'], jars['annotations'], str(tink)]
base = root / 'app/src/androidTest/java/com/wangzan101/mika/woowbot'
files = [root / 'app/src/main/java/com/wangzan101/mika/woowbot/BotOrigin.kt'] + [base / n for n in ['BotProfileJson.kt', 'BotSignedProfileVerifier.kt', 'BotJointReleaseVerifier.kt', 'BotJointReleaseFixture.kt', 'BotJointReleaseAcquisition.kt']] + [root / 'tools/joint-release-v1/AcquisitionTlsRunner.kt', root / 'tools/joint-release-v1/AcquisitionEndToEndRunner.kt']

class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            with context.wrap_socket(self.request, server_side=True) as client:
                client.settimeout(5)
                data = b''
                while b'\r\n\r\n' not in data and len(data) < 8192:
                    chunk = client.recv(1024)
                    if not chunk:
                        return
                    data += chunk
                path = data.split(b' ', 2)[1]
                assert b'Authorization: Bearer synthetic-token\r\n' in data
                if path.endswith(b'/redirect'):
                    response = b'HTTP/1.1 302 Found\r\nLocation: /\r\nContent-Length: 0\r\n\r\n'
                elif path.endswith(b'/truncated'):
                    response = b'HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 3\r\n\r\nab'
                elif path.endswith(b'/slow'):
                    time.sleep(1)
                    response = b'HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 3\r\n\r\nabc'
                else:
                    response = b'HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 3\r\n\r\nabc'
                client.sendall(response)
        except (ssl.SSLError, OSError):
            pass

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

# The test key and truststore stay in a private directory on the encrypted internal disk.
with tempfile.TemporaryDirectory(prefix='joint-test-tls-', dir='/private/tmp') as private, tempfile.TemporaryDirectory(prefix='joint-tls-jvm-', dir=scratch) as build:
    cert, key, trust, identity = (str(Path(private) / n) for n in ('cert.pem', 'key.pem', 'trust.p12', 'identity.p12'))
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', '-subj', '/CN=fixture.localhost',
                    '-addext', 'subjectAltName=DNS:fixture.localhost', '-keyout', key, '-out', cert],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.run([keytool, '-importcert', '-noprompt', '-alias', 'test', '-file', cert, '-keystore', trust,
                    '-storetype', 'PKCS12', '-storepass', 'synthetic-only'], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.run(['openssl', 'pkcs12', '-export', '-name', 'test', '-in', cert, '-inkey', key,
                    '-out', identity, '-passout', 'pass:synthetic-only'], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    cp = os.pathsep.join
    subprocess.run([java, '-Djava.io.tmpdir='+build, '-Xmx512m', '-cp', cp(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                    '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-classpath', cp(libs), '-d', build, *map(str, files)], check=True)
    with Server(('127.0.0.1', 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            subprocess.run([java, '-Djava.io.tmpdir='+build, '-Djavax.net.ssl.trustStore='+trust,
                            '-Djavax.net.ssl.trustStorePassword=synthetic-only', '-cp', cp([build, *libs]),
                            'com.wangzan101.mika.woowbot.AcquisitionTlsRunnerKt', str(server.server_address[1])], check=True)
            subprocess.run([java, '-Djava.io.tmpdir='+build, '-cp', cp([build, *libs]),
                            'com.wangzan101.mika.woowbot.AcquisitionTlsRunnerKt', str(server.server_address[1]), 'untrusted'], check=True)
        finally:
            server.shutdown()
            thread.join()
    subprocess.run([java, '-Djava.io.tmpdir='+build, '-Djavax.net.ssl.trustStore='+trust,
                    '-Djavax.net.ssl.trustStorePassword=synthetic-only', '-cp', cp([build, *libs]),
                    'com.wangzan101.mika.woowbot.AcquisitionEndToEndRunnerKt',
                    str(root/'app/src/androidTest/assets/woowbot/joint-release/joint-vectors.json'), identity], check=True)
