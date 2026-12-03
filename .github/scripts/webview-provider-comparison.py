#!/usr/bin/env python3
"""Fixed APK / two engine comparison. Never operates outside disposable GitHub emulators.

Uses existing, unchanged assertions and parser. A failed trial remains failed. Snapshot
161 is an upstream diagnostic, not a shipped app/provider or physical TalkBack result.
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

SOURCE = '802c92729bccf26f0a4977098931e9dba8740409'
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
RECEIPT = Path('provider-comparison.json')


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1048576), b''):
            h.update(chunk)
    return h.hexdigest()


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
               'engineArm': mode, 'scope': 'synthetic OS reader, fixed emulator input trials; not TalkBack',
               'providerUrl': URL, 'providerSha256': APK_SHA, 'providerVersion': VERSION,
               'productChanged': True, 'baselineSourceHead': '66217a90f76974e4b6cc75ba64b1f1681a9f3e5c', 'setupComplete': False}
    RECEIPT.write_text(json.dumps(receipt, indent=2) + '\n')
    try:
        provider = Path('SystemWebView.apk')
        if mode == 'download':
            with urllib.request.urlopen(URL, timeout=180) as src, Path('provider.zip').open('wb') as dst:
                while chunk := src.read(1048576):
                    dst.write(chunk)
            with zipfile.ZipFile('provider.zip') as archive, archive.open(ENTRY) as src, provider.open('wb') as dst:
                while chunk := src.read(1048576):
                    dst.write(chunk)
            Path('provider.zip').unlink()
            if provider.stat().st_size != 419024753 or digest(provider) != APK_SHA:
                raise RuntimeError('Public provider pin mismatch')
            return
        if mode not in ('stock', 'snapshot161'):
            raise RuntimeError('Unknown engine arm')
        if adb('shell', 'getprop', 'ro.kernel.qemu').strip() != '1' or adb('shell', 'getprop', 'ro.build.version.sdk').strip() != '35':
            raise RuntimeError('Refusing any device except the API 35 emulator')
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
        # Both arms reboot before the same tests, with no app host started yet.
        reboot()
        receipt['providerActual'] = adb('shell', 'dumpsys', 'webviewupdate')
        expected_version = VERSION if mode == 'snapshot161' else '124.0.6367.219'
        if f'Current WebView package (name, version): (com.android.webview, {expected_version})' not in receipt['providerActual']:
            raise RuntimeError('Selected WebView version not active')
        receipt['apkHashes'] = {str(p): digest(p) for p in sorted(Path('device-apks').rglob('*.apk'))}
        # Scope this experiment to input. Preserve the exact compiled methods/assertions.
        # The original 48-case release gate is untouched on the product branches.
        wanted = {
            'cases': {'BotWebRealServiceProductDeviceTest', 'BotWebRealServiceVanillaDeviceTest', 'WebFocusNodeLabelsDeviceTest', 'BotInputPreservingWebViewProviderDeviceTest'},
            'diagnostics': {'BotWebDefaultAutomationVanillaDeviceTest', 'BotWebRealServiceVanillaRepeatDeviceTest', 'BotWebNavigationComparisonDeviceTest'},
        }
        receipt['selectors'] = {}
        for kind, names in wanted.items():
            path = Path(f'.github/scripts/web-share-focus-{kind}.json')
            original = json.loads(path.read_text())
            selected = {key: value for key, value in original.items() if key in names}
            if set(selected) != names:
                raise RuntimeError('Missing fixed selectors')
            path.write_text(json.dumps(selected, indent=2))
            receipt['selectors'][kind] = selected
        receipt['setupComplete'] = True
        RECEIPT.write_text(json.dumps(receipt, indent=2) + '\n')
        result = subprocess.run([sys.executable, '.github/scripts/web-share-focus-instrument.py', 'device-apks'], env={**os.environ, 'GITHUB_SHA': SOURCE})
        receipt['instrumentationExitCode'] = result.returncode
        raise SystemExit(result.returncode)
    except Exception as error:
        receipt['setupError'] = str(error)
        raise
    finally:
        RECEIPT.write_text(json.dumps(receipt, indent=2) + '\n')


if __name__ == '__main__':
    main(sys.argv[1])
