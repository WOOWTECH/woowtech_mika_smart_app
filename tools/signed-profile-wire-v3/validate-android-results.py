#!/usr/bin/env python3
"""Validate one clean Android instrumentation run and logcat; no device or network access."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

HASH = '8ecbf65a3737080ee0eced62497624237a9911bafbcd6950841f44fab0fb5268'
PACKAGE = 'com.wangzan101.mika.woowbot.'
PROVIDER = PACKAGE + 'BotSignedProfileProviderDeviceTest#providerAndSpkiKnownAnswer'
WIRE = PACKAGE + 'BotSignedProfileWireDeviceTest#'


def validate(fixture_bytes, instrumentation, logcat, api):
    errors = []
    if hashlib.sha256(fixture_bytes).hexdigest() != HASH:
        return ['fixture hash mismatch'], []
    fixture = json.loads(fixture_bytes)
    cases = fixture['cases']
    if len(cases) != 76:
        return ['fixture must contain exactly 76 cases'], []
    expected_tests = {PROVIDER} | {
        WIRE + f'originalBytesAndExpected[{i}: {case["name"]}]'
        for i, case in enumerate(cases)
    }
    if len(expected_tests) != 77:
        return ['fixture contains duplicate parameterized test identities'], []
    started, finished, current, numtests = set(), {}, {}, set()
    for line in instrumentation.splitlines():
        match = re.match(r'^INSTRUMENTATION_STATUS: (class|test|numtests)=(.*)$', line)
        if match:
            field, value = match.groups()
            if field == 'numtests':
                if not value.isdigit():
                    errors.append('invalid numtests')
                else:
                    numtests.add(int(value))
            else:
                if field in current:
                    errors.append(f'duplicate instrumentation field before status: {field}')
                current[field] = value
        status = re.match(r'^INSTRUMENTATION_STATUS_CODE: (-?\d+)$', line)
        if status:
            if set(current) != {'class', 'test'}:
                errors.append('status without exactly one class and test')
            else:
                name = current['class'] + '#' + current['test']
                code = int(status.group(1))
                if code == 1:
                    if name in started:
                        errors.append(f'duplicate test start: {name}')
                    started.add(name)
                else:
                    if name not in started or name in finished:
                        errors.append(f'duplicate or unstarted test result: {name}')
                    finished[name] = code
            current = {}
    if current:
        errors.append('incomplete instrumentation status at end of output')
    if 'INSTRUMENTATION_CODE: -1' not in instrumentation.splitlines() or 'FAILURES!!!' in instrumentation:
        errors.append('instrumentation did not finish successfully')
    if numtests != {77}:
        errors.append(f'expected runner numtests=77, got {sorted(numtests)}')
    if started != expected_tests:
        errors.append(f'test starts missing={sorted(expected_tests - started)} unexpected={sorted(started - expected_tests)}')
    if set(finished) != expected_tests:
        errors.append(f'test results missing={sorted(expected_tests - finished.keys())} unexpected={sorted(finished.keys() - expected_tests)}')
    for name, code in finished.items():
        if code != 0:
            errors.append(f'non-passing test status {code}: {name}')

    provider_count = 0
    records = {}
    for line in logcat.splitlines():
        if 'ProfileWireV3' not in line:
            continue
        if 'NOT_RUN' in line or 'NO_COMPATIBLE_ED25519_SPKI_PROVIDER' in line:
            errors.append('provider unavailable or vector NOT_RUN')
        if 'PROVIDER usable=' in line:
            provider_count += 1
            match = re.search(r'PROVIDER usable=true API=(\d+) candidateValid=true candidateTampered=false .*SPKI=ok valid=true tampered=false', line)
            if not match or int(match.group(1)) != api:
                errors.append('provider/SPKI self-test missing, failed, or wrong API')
        if ' vector=' in line and ' name=' in line:
            match = re.search(r'API=(\d+) vector=(\d+) name=(.*?) expected=(\S+) actual=(\S+)\s*$', line)
            if not match:
                errors.append('malformed vector result log')
                continue
            level, number, name, expected, actual = match.groups()
            number = int(number)
            if int(level) != api:
                errors.append(f'vector {number}: wrong API {level}')
            if number in records:
                errors.append(f'vector {number}: duplicate result')
            records[number] = (name, expected, actual)
    if provider_count != 77:
        errors.append(f'expected 77 provider self-tests, got {provider_count}')
    if set(records) != set(range(1, 77)):
        errors.append(f'vector records missing={sorted(set(range(1, 77)) - records.keys())} unexpected={sorted(records.keys() - set(range(1, 77)))}')
    for i, case in enumerate(cases, 1):
        if i in records:
            name, expected, actual = records[i]
            if (name, expected, actual) != (case['name'], case['expected'], case['expected']):
                errors.append(f'vector {i}: name/expected/actual mismatch: {records[i]!r}')
    return errors, [(i, *records[i]) for i in sorted(records)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--instrumentation', type=Path, required=True)
    parser.add_argument('--logcat', type=Path, required=True)
    parser.add_argument('--api', type=int, required=True)
    parser.add_argument('--fixture', type=Path, default=Path(__file__).resolve().parents[2] / 'app/src/androidTest/assets/woowbot/signed-profile-v3/profile-wire-v3-vectors.json')
    args = parser.parse_args()
    try:
        errors, records = validate(args.fixture.read_bytes(), args.instrumentation.read_text(), args.logcat.read_text(), args.api)
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print(f'FAIL reading evidence: {exc}', file=sys.stderr)
        return 1
    for index, name, expected, actual in records:
        print(f'{index:02d} | {name} | expected={expected} | actual={actual}')
    for error in errors:
        print('FAIL ' + error, file=sys.stderr)
    if errors:
        return 1
    print(f'PASS API={args.api} provider and 76 distinct original vector results')
    return 0


if __name__ == '__main__':
    sys.exit(main())
