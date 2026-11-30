#!/usr/bin/env python3
"""Convert a Play edition's Firebase client JSON (google-services.json) to external Gradle properties.
No credentials are printed. Output must remain outside this repository.

WOOWTECH Play branch (owner 2026-11-29): woowtechbot push in both Play editions. Each edition has its own Android client:
io.woowtech.assistant (WOOWTECHBOT_FIREBASE_PROPERTIES) and com.apporo.assistant.play (APPORO_PLAY_FIREBASE_PROPERTIES).
The direct edition's io.woowtech.agent client and other products are refused.
"""
import argparse
import json
import os
from pathlib import Path

PACKAGES = {
    'io.woowtech.assistant': 'WOOWTECHBOT_FIREBASE_PROPERTIES',
    'com.apporo.assistant.play': 'APPORO_PLAY_FIREBASE_PROPERTIES',
}


def convert(document, package):
    if package not in PACKAGES:
        raise ValueError('Only the Play editions (' + ', '.join(sorted(PACKAGES)) + ') are accepted')
    project = document.get('project_info', {})
    clients = [c for c in document.get('client', [])
               if c.get('client_info', {}).get('android_client_info', {}).get('package_name') == package]
    if len(clients) != 1:
        raise ValueError('Exactly one ' + package + ' client is required; other products cannot be used')
    client = clients[0]
    keys = client.get('api_key', [])
    if len(keys) != 1:
        raise ValueError('Exactly one client API key is required')
    result = {'applicationId': package,
              'google_app_id': client.get('client_info', {}).get('mobilesdk_app_id'),
              'google_api_key': keys[0].get('current_key'),
              'gcm_defaultSenderId': project.get('project_number'),
              'project_id': project.get('project_id')}
    if any(not isinstance(v, str) or not v or any(c in v for c in '\r\n\\') for v in result.values()):
        raise ValueError('Invalid or missing Firebase client configuration')
    if not result['google_app_id'].startswith('1:' + result['gcm_defaultSenderId'] + ':android:'):
        raise ValueError('App ID does not match sender/project number')
    return ''.join(k + '=' + v + '\n' for k, v in result.items())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--package', required=True, choices=sorted(PACKAGES))
    parser.add_argument('google_services_json', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[2]
    output = args.output.resolve()
    if output.is_relative_to(repo):
        parser.error('Output must be outside the repository')
    text = convert(json.loads(args.google_services_json.read_text()), args.package)
    # Never overwrite an existing config silently.
    fd = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'w') as stream:
        stream.write(text)
    print('Validated ' + args.package + ' Firebase client configuration saved; set ' + PACKAGES[args.package] + ' to its path.')


if __name__ == '__main__':
    main()
