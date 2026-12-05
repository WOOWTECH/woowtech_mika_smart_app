#!/usr/bin/env python3
"""One-build, same-head team/candidate union. No retries or simulator mutation."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

import ci_ipad_candidate as candidate
from ci_full_regression import bounded_process

ROOT = Path(__file__).resolve().parents[1]
SCOPES = ('focused', 'remaining-wk', 'remaining-ui')
TEAM = {
    'BotWebExternalActionsTests': 12, 'BotWebExternalLifecycleTests': 14,
    'BotWebProfileIsolationTests': 1, 'BotWebMediaLifecycleTests': 17,
    'BotWebReadingFixtureContractTests': 2,
    'BotWebProfileRestartFixtureContractTests': 4,
    'BotWebReadingUITests': 3, 'BotWebProfileRestartUITests': 2,
    'BotWebRequestCompatibilityTests': 4,
}
RELEASE_UI = 'WoowAssistantUITests/WoowAssistantUITests/testSettingsAboutShowsInstalledVersionAndReturnsToSettings'
DELAYED_CANCEL_UI = 'WoowAssistantUITests/WoowAssistantUITests/testDelayedConnectionCancelThenRetestCannotPublishOldResult'
DELAYED_LEAVE_UI = 'WoowAssistantUITests/WoowAssistantUITests/testDelayedConnectionLeaveCannotPublishOldResultAndLaterSaveWorks'
NATIVE_PAIRING_UI = tuple('WoowAssistantUITests/BotNativePairingUITests/' + method for method in (
    'testIncomingNativeReplyDoesNotMoveOlderHistoryAndLatestButtonReachesIt',
    'testLongNativeHistoryKeepsReplyAboveKeyboardAndRestoresLatestAfterRelaunch',
    'testSyntheticCancelThenConfirmPersistsAfterRelaunch',
))
MAXIMUM = {'focused': 300, 'remaining-wk': 240, 'remaining-ui': 300}
# Run47465563975 spent2077s in the first20 of22 UI cases, then the
# 36-minute outer boundary interrupted the next case and its result bundle.
# Leave room for the complete group and finalization, keeping each case's
# 180/300-second allowance, assertions and once-only review unchanged.
BUDGET = {'focused': 37 * 60, 'remaining-wk': 15 * 60, 'remaining-ui': 48 * 60}


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def read(path):
    return json.loads(path.read_text())


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def methods(name, count):
    target = 'WoowAssistantUITests' if name.endswith('UITests') else 'AssistantBrowserIntegrationTests'
    source = ROOT / 'Tests' / target / (name + '.swift')
    found = re.findall(r'^    (?:@MainActor )?func (test\w+)\(', source.read_text(), re.M)
    if len(found) != count or len(set(found)) != count:
        raise ValueError('Unexpected method inventory: ' + name)
    return [f'{target}/{name}/{method}' for method in found]


def make_plan():
    existing = candidate.plan()
    sha = existing['source_sha']
    if os.environ.get('GITHUB_SHA', sha) != sha:
        raise ValueError('Checkout differs from dispatched SHA')
    team = [s for name, count in TEAM.items() for s in methods(name, count)]
    about_source = ROOT / 'Tests/WoowAssistantUITests/WoowAssistantUITests.swift'
    about_method = RELEASE_UI.rsplit('/', 1)[1]
    if len(re.findall(r'^    func ' + re.escape(about_method) + r'\(', about_source.read_text(), re.M)) != 1:
        raise ValueError('Missing or repeated release About/license UI check')
    team.append(RELEASE_UI)
    focused = [s for s in team if '/BotWebReading' in s]
    focused += methods('BotWebFixedEditorFocusCaptureTests', 4)
    focused += methods('BotWebRequestCompatibilityTests', 4)
    # Run47479871783 reached this failure after the rest of the UI group.
    # Gate on the same case first, removing it from the remainder so that
    # every selected method still runs exactly once in this build.
    focused.append(DELAYED_CANCEL_UI)
    # Keep both halves of the previous combined case required and once-only.
    # Splitting retains the300s ceiling and the complete late-result checks.
    focused.append(DELAYED_LEAVE_UI)
    # Run47491360843 completed14/160 before discovering these three failures.
    # Include them in the first scope; a failed scope blocks the remainder.
    # Xcode controls case order within that scope. Keep all196 exactly once.
    focused.extend(NATIVE_PAIRING_UI)
    wk, ui = existing['scopes']['wk'], existing['scopes']['ui']
    if (DELAYED_CANCEL_UI not in ui or DELAYED_LEAVE_UI not in ui or not set(NATIVE_PAIRING_UI).issubset(ui)
            or len(focused) != 18 or len(team) != 60 or any(len(s) != len(set(s)) for s in (wk, ui))):
        raise ValueError('Invalid or duplicate source inventory')
    remaining = (set(team) | set(wk) | set(ui)) - set(focused)
    scopes = {'focused': sorted(focused),
              'remaining-wk': sorted(s for s in remaining if not s.startswith('WoowAssistantUITests/')),
              'remaining-ui': sorted(s for s in remaining if s.startswith('WoowAssistantUITests/'))}
    return {'schema_version': 1, 'source_sha': sha, 'scopes': scopes,
            'expected_count': sum(map(len, scopes.values())),
            'candidate_counts': {'wk': len(wk), 'ui': len(ui)},
            'team_count': len(team), 'default_test_execution_time': 180,
            'maximum_test_execution_time': MAXIMUM,
            'scope_notes': existing['scope_notes']}


def checked_plan(output):
    plan = read(output / 'plan.json')
    if plan != make_plan() or (output / 'source-sha.txt').read_text().strip() != plan['source_sha']:
        raise ValueError('Source or plan changed after selection')
    return plan


def initialize(output):
    if (output / 'plan.json').exists():
        raise ValueError('Refusing to replace an existing delivery plan')
    plan = make_plan()
    save(output / 'plan.json', plan)
    (output / 'source-sha.txt').write_text(plan['source_sha'] + '\n')
    for scope in SCOPES:
        (output / (scope + '-selectors.txt')).write_text('\n'.join(plan['scopes'][scope]) + '\n')
        save(output / (scope + '-receipt.json'), {
            'schema_version': 1, 'source_sha': plan['source_sha'],
            'scope': scope, 'status': 'blocked', 'verified': False,
            'expected_count': len(plan['scopes'][scope]),
        })
    return plan


def bind_build(output, derived):
    plan = checked_plan(output)
    products = derived.resolve() / 'Build/Products'
    if not (products / 'Debug-iphonesimulator/WoowAssistant.app').is_dir():
        raise ValueError('Missing built Simulator app')
    runs = sorted(products.glob('*.xctestrun'))
    if not runs or (output / 'build-receipt.json').exists():
        raise ValueError('Missing test products or repeated build binding')
    save(output / 'build-receipt.json', {
        'schema_version': 1, 'source_sha': plan['source_sha'], 'verified': True,
        'plan_sha256': digest(output / 'plan.json'), 'derived_data': str(derived.resolve()),
        'build_log_sha256': digest(output / 'build.log'),
        'xctestrun_sha256': {str(p.relative_to(products)): digest(p) for p in runs},
    })


def check_build(output, derived):
    plan = checked_plan(output)
    build = read(output / 'build-receipt.json')
    products = derived.resolve() / 'Build/Products'
    current = {str(p.relative_to(products)): digest(p) for p in sorted(products.glob('*.xctestrun'))}
    if not (build.get('verified') is True and build['source_sha'] == plan['source_sha']
            and build['plan_sha256'] == digest(output / 'plan.json')
            and build['derived_data'] == str(derived.resolve())
            and build['build_log_sha256'] == digest(output / 'build.log')
            and current and build['xctestrun_sha256'] == current):
        raise ValueError('Build/source/plan/products binding changed')
    return plan


def completion(expected, summary, tree, log, device):
    report = candidate.completion(expected, summary, log)
    starts = re.findall(r"Test Case '-\[(\w+)\.(\w+) (test\w+)\]' started\.", log)
    started = ['/'.join(item) for item in starts]
    cases = []

    def walk(nodes):
        for node in nodes:
            if node.get('nodeType') == 'Test Case':
                cases.append(('/'.join(node.get('nodeIdentifierURL', '').split('/')[-3:]), node.get('result')))
            walk(node.get('children', []))

    walk(tree.get('testNodes', []))
    devices = tree.get('devices', [])
    device_ok = (len(devices) == 1 and devices[0].get('deviceId') == device
                 and devices[0].get('architecture') == 'x86_64'
                 and devices[0].get('modelName') == 'iPad (A16)'
                 and devices[0].get('osVersion') == '26.2'
                 and devices[0].get('platform') == 'iOS Simulator')
    report.update(started=started, xcresult_cases=cases, device_verified=device_ok)
    report['verified'] = bool(report['verified'] and sorted(started) == sorted(expected)
                              and sorted(cases) == sorted((s, 'Passed') for s in expected)
                              and device_ok)
    return report


def command(scope, selectors, output, derived, device):
    return ['xcodebuild', '-project', 'WoowAssistant.xcodeproj', '-scheme', 'WoowAssistant',
            '-destination', 'platform=iOS Simulator,id=' + device,
            '-derivedDataPath', str(derived), '-resultBundlePath', str(output / (scope + '.xcresult')),
            '-parallel-testing-enabled', 'NO', '-collect-test-diagnostics', 'never',
            '-test-timeouts-enabled', 'YES', '-default-test-execution-time-allowance', '180',
            '-maximum-test-execution-time-allowance', str(MAXIMUM[scope]),
            *['-only-testing:' + s for s in selectors], 'test-without-building',
            'CODE_SIGN_IDENTITY=-', 'CODE_SIGNING_ALLOWED=YES']


def run_scope(output, derived, scope):
    plan = check_build(output, derived)
    for previous in SCOPES[:SCOPES.index(scope)]:
        if read(output / (previous + '-receipt.json')).get('verified') is not True:
            raise ValueError('Earlier scope has not passed: ' + previous)
    log = output / (scope + '.log')
    if (log.exists() or (output / (scope + '.xcresult')).exists()
            or (output / (scope + '-command.json')).exists()):
        raise ValueError('Refusing to repeat a scope')
    device = (output / 'simulator-id.txt').read_text().strip()
    cmd = command(scope, plan['scopes'][scope], output, derived, device)
    save(output / (scope + '-command.json'), cmd)
    save(output / (scope + '-receipt.json'), {
        'schema_version': 1, 'source_sha': plan['source_sha'], 'scope': scope,
        'status': 'running', 'verified': False, 'expected_count': len(plan['scopes'][scope]),
    })
    exit_code = bounded_process(cmd, log, BUDGET[scope])
    exports = {}
    for kind in ('summary', 'tests'):
        exports[kind] = False
        if not (output / (scope + '.xcresult')).is_dir():
            continue
        with (output / (scope + '-' + kind + '.json')).open('wb') as target:
            with (output / (scope + '-' + kind + '-export.log')).open('wb') as errors:
                try:
                    result = subprocess.run(['xcrun', 'xcresulttool', 'get', 'test-results', kind,
                                             '--path', str(output / (scope + '.xcresult'))],
                                            stdout=target, stderr=errors, timeout=90, check=False)
                    exports[kind] = result.returncode == 0
                except subprocess.TimeoutExpired:
                    errors.write(b'Export timed out\n')
    report = {'verified': False}
    if all(exports.values()):
        try:
            report = completion(plan['scopes'][scope], read(output / (scope + '-summary.json')),
                                read(output / (scope + '-tests.json')), log.read_text(errors='replace'), device)
        except (ValueError, TypeError, KeyError):
            report['error'] = 'Invalid xcresult export'
    report.update(schema_version=1, source_sha=plan['source_sha'], scope=scope,
                  plan_sha256=digest(output / 'plan.json'), expected_count=len(plan['scopes'][scope]),
                  exit_code=exit_code, exports=exports, status='completed')
    report['verified'] = report['verified'] and exit_code == 0
    save(output / (scope + '-receipt.json'), report)
    return report


def finish(output, derived):
    report = {'schema_version': 1, 'verified': False, 'scopes': {}}
    try:
        saved = read(output / 'plan.json')
        report.update(source_sha=saved['source_sha'], plan_sha256=digest(output / 'plan.json'))
        report['scopes'] = {s: read(output / (s + '-receipt.json')) for s in SCOPES}
        plan = check_build(output, derived)
        report.update(source_sha=plan['source_sha'], plan_sha256=digest(output / 'plan.json'),
                      expected_count=plan['expected_count'])
        device = (output / 'simulator-id.txt').read_text().strip()
        for scope in SCOPES:
            receipt = read(output / (scope + '-receipt.json'))
            if receipt.get('verified'):
                fresh = completion(plan['scopes'][scope], read(output / (scope + '-summary.json')),
                                   read(output / (scope + '-tests.json')),
                                   (output / (scope + '.log')).read_text(errors='replace'), device)
                receipt['verified'] = (fresh['verified'] and receipt.get('exit_code') == 0
                                       and receipt.get('source_sha') == plan['source_sha']
                                       and receipt.get('plan_sha256') == report['plan_sha256'])
            report['scopes'][scope] = receipt
        report['verified'] = all(r.get('verified') is True for r in report['scopes'].values())
    except (OSError, ValueError, KeyError, TypeError) as error:
        report['error'] = str(error)
    save(output / 'receipt.json', report)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('plan', 'bind-build', 'run', 'verify'))
    parser.add_argument('--output', type=Path, default=ROOT / 'build/team-delivery')
    parser.add_argument('--derived-data', type=Path, default=ROOT / 'build/DerivedData')
    parser.add_argument('--scope', choices=SCOPES)
    args = parser.parse_args()
    if args.action == 'plan':
        initialize(args.output)
    elif args.action == 'bind-build':
        bind_build(args.output, args.derived_data)
    else:
        if args.action == 'run' and not args.scope:
            parser.error('--scope is required for run')
        report = (run_scope(args.output, args.derived_data, args.scope) if args.action == 'run'
                  else finish(args.output, args.derived_data))
        if not report['verified']:
            raise SystemExit(1)


if __name__ == '__main__':
    main()
