#!/usr/bin/env python3
"""Collect only fixed, non-secret metadata after APK verification fails."""
import os
from pathlib import Path
import re
import subprocess
import sys

apk = Path(sys.argv[1])
out = Path(sys.argv[2])
out.mkdir(parents=True, exist_ok=True)
tools = Path(os.environ['ANDROID_HOME']) / 'build-tools/35.0.0'


def run(*args):
    try:
        result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                text=True, errors='replace', timeout=60, check=False)
        return result.returncode, result.stdout
    except (OSError, subprocess.TimeoutExpired):
        return -1, ''


def save(name, lines):
    (out / name).write_text('\n'.join(lines) + '\n', encoding='utf-8')


code, badging = run(str(tools / 'aapt'), 'dump', 'badging', str(apk))
package = bool(re.search(r"^package: name='io\.woowtech\.agent\.dev' ", badging, re.M))
debug = 'application-debuggable' in badging.splitlines()
labels = re.findall(r'^application-label(?:-[^:]*)?:.*$', badging, re.M)
bad_labels = sum(not bool(re.fullmatch(r"application-label(?:-[^:]*)?:'WOOWTECH TEST'", line)) for line in labels)
save('aapt-badging.txt', [f'aapt exit: {code}', f'expected package: {package}',
                           f'debuggable: {debug}', f'labels found: {len(labels)}',
                           f'labels different from WOOWTECH TEST: {bad_labels}'])
code, permissions = run(str(tools / 'aapt'), 'dump', 'permissions', str(apk))
save('aapt-permissions.txt', [f'aapt exit: {code}',
    "INTERNET permission: " + str("uses-permission: name='android.permission.INTERNET'" in permissions)])
r_code, resources = run(str(tools / 'aapt'), 'dump', 'resources', str(apk))
m_code, manifest = run(str(tools / 'aapt'), 'dump', 'xmltree', str(apk), 'AndroidManifest.xml')
config = bool(re.search(r':string/(google_app_id|google_api_key|gcm_defaultSenderId|project_id)(:|\s|$)', resources))
entry = bool(re.search(r'com\.google\.firebase\.provider\.FirebaseInitProvider|com\.wangzan101\.mika\.woowbot\.push\.BotFirebaseMessagingService', manifest))
save('aapt-manifest-resources.txt', [f'resources aapt exit: {r_code}', f'Firebase resource found: {config}',
                                     f'manifest aapt exit: {m_code}', f'Firebase entry point found: {entry}'])
code, signature = run(str(tools / 'apksigner'), 'verify', '--verbose', '--print-certs', str(apk))
digests = re.findall(r'^Signer #[0-9]+ certificate SHA-256 digest: ([0-9a-fA-F]{64})$', signature, re.M)
save('apksigner.txt', [f'apksigner exit: {code}', f'SHA-256 signer digests found: {len(digests)}'] +
                       [f'certificate SHA-256: {digest.lower()}' for digest in digests])
print('Sanitized aapt and apksigner diagnostics collected; APK and raw output excluded.')
