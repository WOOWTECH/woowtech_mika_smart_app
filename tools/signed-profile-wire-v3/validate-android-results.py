#!/usr/bin/env python3
"""Validate one identified Android instrumentation run and brief-format logcat offline."""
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
RUN_ID = re.compile(r'[A-Za-z0-9_-]{16,64}\Z')
BRIEF = re.compile(r'^([VDIWEF])/([^\s(]+)\s*\(\s*(\d+)\):\s?(.*)$')


def validate(fixture_bytes, instrumentation, logcat, api, run_id):
    errors = []
    if not RUN_ID.fullmatch(run_id):
        return ['invalid run ID'], []
    if hashlib.sha256(fixture_bytes).hexdigest() != HASH:
        return ['fixture hash mismatch'], []
    cases = json.loads(fixture_bytes)['cases']
    if len(cases) != 76:
        return ['fixture must contain exactly 76 cases'], []
    tests = {PROVIDER: 'provider'}
    tests.update({WIRE + f'originalBytesAndExpected[{i}: {case["name"]}]': f'vector-{i + 1:02d}'
                  for i, case in enumerate(cases)})
    if len(tests) != 77 or len(set(tests.values())) != 77:
        return ['duplicate fixture test identities'], []

    # One sequential runner: 1=start, 2=identity progress, 0=pass, final code=-1.
    # A terminal code, failure, or any nonblank output after it can never be hidden by a later success.
    started, finished, marked, pids, numtests = set(), set(), set(), set(), set()
    fields, active, terminal = {}, None, False
    interesting = {'class', 'test', 'numtests', 'profileWireRun', 'profileWireTest', 'profileWirePid'}
    for line in instrumentation.splitlines():
        if terminal:
            if line.strip():
                errors.append('output after terminal instrumentation code')
            continue
        if line.startswith('INSTRUMENTATION_FAILED') or 'FAILURES!!!' in line or line.startswith('INSTRUMENTATION_RESULT: shortMsg='):
            errors.append('instrumentation failure marker')
        match = re.match(r'^INSTRUMENTATION_STATUS: ([A-Za-z0-9_]+)=(.*)$', line)
        if match and match.group(1) in interesting:
            field, value = match.groups()
            if field in fields:
                errors.append(f'duplicate instrumentation field before status: {field}')
            fields[field] = value
            continue
        status = re.fullmatch(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', line)
        if status:
            code = int(status.group(1))
            if 'numtests' in fields:
                if not fields['numtests'].isdigit():
                    errors.append('invalid numtests')
                else:
                    numtests.add(int(fields['numtests']))
            name = fields.get('class', '') + '#' + fields.get('test', '')
            if code == 1:
                if active is not None or name not in tests or name in started:
                    errors.append(f'invalid or duplicate test start: {name}')
                else:
                    active = name
                    started.add(name)
                if any(k in fields for k in ('profileWireRun', 'profileWireTest', 'profileWirePid')):
                    errors.append('identity marker mixed with test start')
            elif code == 2:
                if active is None or active in marked:
                    errors.append('identity marker without an active unmarked test')
                elif (fields.get('profileWireRun') != run_id or fields.get('profileWireTest') != tests[active]
                      or not fields.get('profileWirePid', '').isdigit() or int(fields['profileWirePid']) < 1):
                    errors.append(f'bad run/test/process marker for {active}')
                else:
                    if ('class' in fields or 'test' in fields) and name != active:
                        errors.append('marker class/test differs from active test')
                    marked.add(active)
                    pids.add(int(fields['profileWirePid']))
            elif code == 0:
                if active is None or name != active or active not in marked or active in finished:
                    errors.append(f'invalid or unmarked test completion: {name}')
                else:
                    finished.add(active)
                    active = None
            elif code == -2:
                # AndroidJUnitRunner continues with the next test after an assertion failure.
                # Consume the matching failure only to report subsequent tests accurately;
                # it is never recorded as a pass, and the entire receipt still fails.
                errors.append(f'test failed: {name}')
                if active is None or name != active or active not in marked:
                    errors.append(f'invalid or unmarked test failure: {name}')
                else:
                    active = None
            else:
                errors.append(f'non-passing or unsupported test status: {code}')
            fields = {}
            continue
        code = re.fullmatch(r'INSTRUMENTATION_CODE: (-?\d+)', line)
        if code:
            terminal = True
            if code.group(1) != '-1':
                errors.append(f'non-success terminal instrumentation code: {code.group(1)}')
            if fields or active is not None or finished != set(tests):
                errors.append('premature or incomplete terminal instrumentation code')
    if not terminal:
        errors.append('missing terminal instrumentation code')
    if fields or active is not None:
        errors.append('incomplete test status')
    if numtests != {77} or started != set(tests) or finished != set(tests) or marked != set(tests):
        errors.append(f'incomplete instrumentation: counts={sorted(numtests)} starts={len(started)} markers={len(marked)} passes={len(finished)}')
    if len(pids) != 1:
        errors.append(f'expected one test process, got {sorted(pids)}')

    providers, records, log_pids = set(), {}, set()
    for line in logcat.splitlines():
        entry = BRIEF.fullmatch(line)
        if not entry or entry.group(2) != 'ProfileWireV3':
            continue
        level, _, pid, message = entry.groups()
        if not message.startswith('PW3 '):
            continue  # optional human-readable debug diagnostics, not evidence
        log_pids.add(int(pid))
        if level != 'I':
            errors.append('structured evidence has wrong log level')
        parts = message.split(' ')
        values = {}
        for part in parts[1:]:
            if '=' not in part:
                errors.append('malformed structured log field')
                continue
            key, value = part.split('=', 1)
            if key in values:
                errors.append(f'duplicate log field: {key}')
            values[key] = value
        test_id = values.get('test')
        if values.get('run') != run_id or values.get('api') != str(api) or test_id not in tests.values():
            errors.append('wrong run, test identity, or API in logcat')
            continue
        if values.get('event') == 'provider':
            expected = {'run': run_id, 'test': test_id, 'event': 'provider', 'api': str(api),
                        'backend': 'tink-android-1.24.0-no-prefix', 'usable': 'true',
                        'candidateValid': 'true', 'candidateTampered': 'false', 'candidateBadSignature': 'false',
                        'candidateBadSpki': 'false', 'candidateWrongKey': 'false', 'candidateShortSignature': 'false'}
            platform_spki = values.pop('platformSpki', None)
            if values != expected or platform_spki not in ('true', 'false') or test_id in providers or test_id in records:
                errors.append(f'invalid, duplicated or late provider result for {test_id}')
            providers.add(test_id)
        elif values.get('event') == 'vector':
            match = re.fullmatch(r'vector-(\d{2})', test_id or '')
            if not match:
                errors.append('vector record has wrong test identity')
                continue
            number = int(match.group(1))
            if number not in range(1, 77):
                errors.append(f'vector number out of range: {number}')
                continue
            expected = {'run': run_id, 'test': test_id, 'event': 'vector', 'api': str(api), 'index': str(number),
                        'expected': cases[number - 1]['expected'], 'actual': cases[number - 1]['expected']}
            if values != expected or test_id not in providers or test_id in records:
                errors.append(f'invalid, unpaired or duplicate vector result for {test_id}')
            records[test_id] = (number, cases[number - 1]['name'], values.get('expected'), values.get('actual'))
        else:
            errors.append('unknown structured log event')
    if providers != set(tests.values()):
        errors.append(f'missing/extra provider identities: {sorted(set(tests.values()) - providers)} / {sorted(providers - set(tests.values()))}')
    expected_vectors = {f'vector-{i:02d}' for i in range(1, 77)}
    if set(records) != expected_vectors:
        errors.append(f'missing/extra vector identities: {sorted(expected_vectors - records.keys())} / {sorted(records.keys() - expected_vectors)}')
    if len(pids) != 1 or log_pids != pids:
        errors.append(f'logcat and instrumentation process mismatch: {sorted(log_pids)} vs {sorted(pids)}')
    return errors, [records[key] for key in sorted(records)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--instrumentation', type=Path, required=True)
    parser.add_argument('--logcat', type=Path, required=True)
    parser.add_argument('--api', type=int, required=True)
    parser.add_argument('--run-id', required=True)
    parser.add_argument('--fixture', type=Path, default=Path(__file__).resolve().parents[2] / 'app/src/profileWireTest/assets/woowbot/signed-profile-v3/profile-wire-v3-vectors.json')
    args = parser.parse_args()
    try:
        errors, records = validate(args.fixture.read_bytes(), args.instrumentation.read_text(), args.logcat.read_text(), args.api, args.run_id)
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print(f'FAIL reading evidence: {exc}', file=sys.stderr)
        return 1
    for index, name, expected, actual in records:
        print(f'{index:02d} | {name} | expected={expected} | actual={actual}')
    for error in errors:
        print('FAIL ' + error, file=sys.stderr)
    if errors:
        return 1
    print(f'PASS run={args.run_id} API={args.api} provider and 76 distinct original vector results')
    return 0


if __name__ == '__main__':
    sys.exit(main())
