#!/usr/bin/env python3
"""Same fixed APK and warm-host selector, newer pinned provider on a disposable emulator.

The old-provider warm failure is retained from run47387850445. This single diagnostic
changes the engine and its startup, not a unique upstream patch. No product recovery,
physical TalkBack, or shipped-provider acceptance can be inferred from a pass.
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.request
import zipfile

SOURCE = 'cbe81a0aaa94009dcfff5ec5b71b727024487fc4'
BASELINE_RUN = 47387850445
APK_PINS = {
    '-debug.apk': (120401399, '71e24687435bfd6fd89576bf0eea4cb4503bd5dd3ac5e4e52a1be71cd802bcf9'),
    '-androidTest.apk': (18514126, '9692e663f2d41a34158f2f57182fe4d5a85d7543d50ae4d84aa30770cc5d661a'),
}
URL = 'https://storage.googleapis.com/chromium-browser-snapshots/AndroidDesktop_x64/1761334/chrome-android-desktop.zip'
ENTRY = 'chrome-android-desktop/apks/SystemWebView.apk'
APK_SHA = '915f94683f1f3fdf9e626bc95615dc98491d7707eeb3e24f3de90a0558033f86'
CERT_SHA = '32a2fc74d731105859e5a85df16d95f102d85b22099b8064c5d8915c61dad1e0'
VERSION = '161.0.8199.0'
AOSP_CERT = 'a40da80a59d170caa950cf15c18c454d47a39b26989d8b640ecd745ba71bf5dc'
PUBLIC_TEST_FILES = {
    'testkey.pk8': '495675d32e89a149d5abe191f4e9c0e218b9068714e9b53a7c91e164a0741a23',
    'testkey.x509.pem': 'a4384ba815b9499a5ce349b4e33c1755278873fe2eac150a068823f526e6dbde',
}
ADB = ['adb', '-s', 'emulator-5554']
RECEIPT = Path('provider-process-comparison.json')


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1048576), b''):
            h.update(chunk)
    return h.hexdigest()


def verify_apks(root):
    apks = list(root.rglob('*.apk'))
    if len(apks) != 2:
        raise RuntimeError('Exact fixed APK pair required')
    result = {}
    for suffix, (size, pin) in APK_PINS.items():
        selected = [p for p in apks if p.name.endswith(suffix)]
        if len(selected) != 1 or selected[0].is_symlink():
            raise RuntimeError('APK identity or symlink rejected')
        p = selected[0]
        if p.stat().st_size != size or digest(p) != pin:
            raise RuntimeError('Fixed APK bytes differ')
        result[str(p)] = {'bytes': size, 'sha256': pin}
    return result


def adb(*args, check=True):
    result = subprocess.run([*ADB, *args], capture_output=True, text=True, timeout=180)
    if check and result.returncode:
        raise RuntimeError('ADB ' + repr(args) + ' exit=' + str(result.returncode) + ': ' + result.stdout + result.stderr)
    return result.stdout + result.stderr


def reboot():
    old_boot = adb('shell', 'cat', '/proc/sys/kernel/random/boot_id').strip()
    adb('reboot')
    for _ in range(90):
        boot = adb('shell', 'cat', '/proc/sys/kernel/random/boot_id', check=False).strip()
        if re.fullmatch(r'[a-f0-9-]{36}', boot) and boot != old_boot and adb('shell', 'getprop', 'sys.boot_completed', check=False).strip() == '1':
            return
        time.sleep(2)
    raise RuntimeError('Emulator did not reboot')


def main(mode):
    if os.environ.get('GITHUB_ACTIONS') != 'true':
        raise RuntimeError('Disposable GitHub Actions emulator required; never POCO')
    receipt = {'workflowHead': os.environ['GITHUB_SHA'], 'apkSourceHead': SOURCE,
               'engineArm': mode, 'scope': 'warm process-lifetime selector on a different provider; not product fix or TalkBack',
               'providerUrl': URL, 'providerSha256': APK_SHA, 'providerVersion': VERSION,
               'productChanged': False, 'baselineSourceHead': SOURCE, 'baselineRun': BASELINE_RUN, 'setupComplete': False}
    RECEIPT.write_text(json.dumps(receipt, indent=2) + '\n')
    try:
        provider = Path('SystemWebView.apk')
        if mode == 'download':
            with urllib.request.urlopen(URL, timeout=180) as src, Path('provider.zip').open('wb') as dst:
                total = 0
                while chunk := src.read(1048576):
                    total += len(chunk)
                    if total > 1_500_000_000:
                        raise RuntimeError('Public archive exceeds diagnostic cap')
                    dst.write(chunk)
            with zipfile.ZipFile('provider.zip') as archive, archive.open(ENTRY) as src, provider.open('wb') as dst:
                total = 0
                while chunk := src.read(1048576):
                    total += len(chunk)
                    if total > 419024753:
                        raise RuntimeError('Public provider exceeds pinned size')
                    dst.write(chunk)
            Path('provider.zip').unlink()
            if provider.stat().st_size != 419024753 or digest(provider) != APK_SHA:
                raise RuntimeError('Public provider pin mismatch')
            return
        if mode != 'snapshot161':
            raise RuntimeError('Unknown engine arm')
        if adb('shell', 'getprop', 'ro.kernel.qemu').strip() != '1' or adb('shell', 'getprop', 'ro.build.version.sdk').strip() != '35':
            raise RuntimeError('Refusing any device except the API 35 emulator')
        receipt['apkHashes'] = verify_apks(Path('device-apks'))
        receipt['fingerprint'] = adb('shell', 'getprop', 'ro.build.fingerprint').strip()
        receipt['initialStorage'] = adb('shell', 'df', '-h')
        receipt['providerBefore'] = adb('shell', 'dumpsys', 'webviewupdate')
        if 'Current WebView package (name, version): (com.android.webview, 124.0.6367.219)' not in receipt['providerBefore']:
            raise RuntimeError('Stock provider differs from the original reproduction')
        if mode == 'snapshot161':
            if digest(provider) != APK_SHA:
                raise RuntimeError('Provider bytes changed')
            build_tools = Path(os.environ['ANDROID_HOME']) / 'build-tools/35.0.0'
            signature = subprocess.check_output([str(build_tools / 'apksigner'), 'verify', '--print-certs', str(provider)], text=True)
            if 'Signer #1 certificate SHA-256 digest: ' + CERT_SHA not in signature:
                raise RuntimeError('Provider certificate pin mismatch')
            receipt['providerSignature'] = signature
            # AOSP normally re-signs prebuilts with its public development certificate.
            # Match that certificate first, then change ONLY the upstream APK signature.
            # No writable partition, root, package removal, or production key is involved.
            paths = adb('shell', 'pm', 'path', 'com.android.webview').strip().splitlines()
            if len(paths) != 1 or not re.fullmatch(r'package:/[A-Za-z0-9_./-]+\.apk', paths[0]):
                raise RuntimeError('Unexpected installed provider path')
            # Avoid the host adb sync/compression path, which exited silently on this runner.
            # Stream only the public installed provider APK; never a user-data path.
            if not paths[0].startswith(('package:/product/app/', 'package:/system/app/', 'package:/system/product/app/')):
                raise RuntimeError('Provider is not the fresh system-image prebuilt')
            with Path('StockWebView.apk').open('wb') as output:
                copied = subprocess.run([*ADB, 'exec-out', 'cat', paths[0][8:]], stdout=output,
                                        stderr=subprocess.PIPE, timeout=180)
            receipt['stockProviderCopy'] = {'exitCode': copied.returncode,
                                           'bytes': Path('StockWebView.apk').stat().st_size}
            if copied.returncode or not Path('StockWebView.apk').stat().st_size:
                raise RuntimeError('Provider stream failed: ' + repr(copied.stderr))
            stock_signature = subprocess.check_output([str(build_tools / 'apksigner'), 'verify', '--print-certs', 'StockWebView.apk'], text=True)
            receipt['stockProviderSignature'] = stock_signature
            if 'Signer #1 certificate SHA-256 digest: ' + AOSP_CERT not in stock_signature:
                raise RuntimeError('Emulator provider is not signed with the pinned public AOSP test key')
            for name, pin in PUBLIC_TEST_FILES.items():
                url = 'https://android.googlesource.com/platform/build/+/refs/tags/android-15.0.0_r1/target/product/security/' + name + '?format=TEXT'
                data = base64.b64decode(urllib.request.urlopen(url, timeout=60).read(), validate=True)
                if hashlib.sha256(data).hexdigest() != pin:
                    raise RuntimeError('Public AOSP test material pin mismatch')
                Path(name).write_bytes(data)
            signed = Path('EmulatorWebView.apk')
            subprocess.run([str(build_tools / 'apksigner'), 'sign', '--key', 'testkey.pk8', '--cert', 'testkey.x509.pem', '--out', str(signed), str(provider)], check=True, timeout=180)
            def payload(path):
                with zipfile.ZipFile(path) as archive:
                    names = archive.namelist()
                    if len(names) != len(set(names)):
                        raise RuntimeError('Duplicate APK entry')
                    # Ignore only JAR signing metadata, not arbitrary META-INF resources.
                    signature_entry = re.compile(r'META-INF/(?:MANIFEST\.MF|[^/]+\.(?:SF|RSA|DSA|EC))', re.I)
                    return {name: hashlib.sha256(archive.read(name)).hexdigest() for name in names if not signature_entry.fullmatch(name)}
            before, after = payload(provider), payload(signed)
            if before != after:
                raise RuntimeError('Provider payload changed while signing')
            signed_certificate = subprocess.check_output([str(build_tools / 'apksigner'), 'verify', '--print-certs', str(signed)], text=True)
            if 'Signer #1 certificate SHA-256 digest: ' + AOSP_CERT not in signed_certificate:
                raise RuntimeError('Re-signed provider certificate mismatch')
            receipt['providerPackaging'] = {'originalSha256': APK_SHA, 'signedSha256': digest(signed),
                'publicAospTestCertificate': AOSP_CERT, 'payloadEntriesCompared': len(before), 'payloadUnchanged': True}
            receipt['providerInstall'] = adb('install', '-r', str(signed))
            if 'Success' not in receipt['providerInstall']:
                raise RuntimeError('Re-signed provider installation failed')
            receipt['selectProvider'] = adb('shell', 'cmd', 'webviewupdate', 'set-webview-implementation', 'com.android.webview')
        # This new-provider arm reboots before starting an app host. The historical
        # stock-provider run did not use this setup; do not claim matched boot timing.
        reboot()
        receipt['providerActual'] = adb('shell', 'dumpsys', 'webviewupdate')
        expected_version = VERSION if mode == 'snapshot161' else '124.0.6367.219'
        if f'Current WebView package (name, version): (com.android.webview, {expected_version})' not in receipt['providerActual']:
            raise RuntimeError('Selected WebView version not active')
        # Keep compiled selector, readiness bounds, assertions and parser unchanged.
        # workflowHead is the current orchestration revision; apkSourceHead is fixed SOURCE.
        receipt['apkHashesAfterProviderSetup'] = verify_apks(Path('device-apks'))
        if receipt['apkHashesAfterProviderSetup'] != receipt['apkHashes']:
            raise RuntimeError('APK pair changed during provider setup')
        receipt['selector'] = 'com.wangzan101.mika.woowbot.BotWebProcessLifetimeDeviceTest#textareaActionClickAfterElevenHosts'
        receipt['processLifetimeArm'] = 'warm'
        receipt['setupComplete'] = True
        RECEIPT.write_text(json.dumps(receipt, indent=2) + '\n')
        result = subprocess.run([sys.executable, '.github/scripts/web-process-lifetime.py', 'device-apks', 'warm'], timeout=1080)
        receipt['instrumentationExitCode'] = result.returncode
        raise SystemExit(result.returncode)
    except Exception as error:
        receipt['setupError'] = str(error)
        raise
    finally:
        RECEIPT.write_text(json.dumps(receipt, indent=2) + '\n')


if __name__ == '__main__':
    main(sys.argv[1])
