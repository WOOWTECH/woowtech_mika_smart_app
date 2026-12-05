#!/usr/bin/env python3
"""Fixed, single-arm API35 WebView experiment; disposable CI emulators only."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys

HERE = Path(__file__).resolve().parent
SELECTOR = ('com.wangzan101.mika.woowbot.BotWebProcessLifetimeDeviceTest'
            '#textareaActionClickAfterElevenHosts')
PACKAGE = 'io.woowtech.agent.pocomediaqa'
PREFIX = 'web-process-lifetime-'


def module(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def integer(value, minimum=0):
    return type(value) is int and value >= minimum


def validate_record(r, arm):
    """Validate causal prerequisites separately from the unchanged target assertion."""
    require(type(r) is dict and type(r.get('schema')) is int and r['schema'] == 1, 'schema')
    require(arm in ('warm', 'reset') and r.get('arm') == arm, 'arm')
    require(r.get('scope') == 'eleven_no_input_hosts_not_original_method_replay', 'scope')
    require(r.get('status') in ('passed', 'failed') and r.get('targetStatus') in ('passed', 'failed'), 'status')
    for k in ('contrastEligible', 'predecessorsAllPassed', 'allCycleCleanupPassed', 'sameReaderLifetime',
              'processBoundaryVerified', 'settingsUnchanged', 'replyCountsVerified', 'watcherCleanup',
              'methodCleanup', 'targetProcessAliveAfterCleanup'):
        require(r.get(k) is True, k)
    require(r.get('manualConnections') == 0 and type(r['manualConnections']) is int, 'manual connection')
    for k in ('settingsSha256', 'fixtureSha256'):
        require(type(r.get(k)) is str and re.fullmatch('[0-9a-f]{64}', r[k]), k)
    require(integer(r.get('instrumentationPid'), 1), 'instrumentation identity')
    before, after = r.get('readerBefore'), r.get('readerAfter')
    require(type(before) is dict and before == after, 'reader lifetime changed')
    require(set(before) == {'pid', 'processToken', 'serviceToken', 'generation', 'connected', 'readerProcess'}, 'reader fields')
    require(integer(before['pid'], 1) and integer(before['generation'], 1), 'reader identity')
    require(before['connected'] is True and before['readerProcess'] is True, 'reader connection')
    for k in ('processToken', 'serviceToken'):
        require(type(before[k]) is str and re.fullmatch('[0-9a-f-]{36}', before[k]), k)
    require(before['pid'] != r['instrumentationPid'], 'reader/instrumentation shared process')
    cycles = r.get('cycles')
    require(type(cycles) is list and len(cycles) == 12, 'cycle count')
    identities, instances, providers = [], set(), set()
    for index, cycle in enumerate(cycles, 1):
        require(type(cycle) is dict and type(cycle.get('index')) is int and cycle['index'] == index, 'cycle order')
        require(cycle.get('role') == ('target' if index == 12 else 'predecessor'), 'cycle role')
        require(cycle.get('manualConnections') == 0 and type(cycle['manualConnections']) is int, 'cycle manual connection')
        require(cycle.get('status') == ('passed' if index < 12 else r['targetStatus']), 'cycle status')
        require(type(cycle.get('actionAttempts')) is int and cycle['actionAttempts'] == (0 if index < 12 else r.get('actionAttempts')), 'cycle action attempts')
        identity = cycle.get('identity', {})
        require(integer(identity.get('pid'), 1) and identity['pid'] not in (before['pid'], r['instrumentationPid']), 'host pid')
        require(identity.get('distinctFromInstrumentationAndReader') is True and identity.get('savedStateNull') is True, 'fresh host identity')
        require(identity.get('exitAfterClose') is (arm == 'reset' and index == 11), 'exit gate')
        for k in ('processToken', 'instance'):
            require(type(identity.get(k)) is str and re.fullmatch('[0-9a-f-]{36}', identity[k]), 'host token')
        require(identity['instance'] not in instances, 'reused host instance')
        instances.add(identity['instance'])
        identities.append((identity['pid'], identity['processToken']))
        cleanup = cycle.get('cleanup', {})
        require(cleanup.get('status') == 'passed' and type(cleanup.get('ackCount')) is int and cleanup['ackCount'] == 1, 'cleanup reply')
        for k in ('identityMatched', 'callbacksRemoved', 'receiverRemoved', 'viewDetached', 'webDestroyed', 'superDestroyed'):
            require(cleanup.get(k) is True, 'cleanup ' + k)
        ready = cycle.get('ready', {})
        require(ready.get('complete') is True and ready.get('truncated') is False, 'incomplete ready snapshot')
        for k in ('rootPackageMatched', 'nativeWindowMatched', 'readerVisibleToHost'):
            require(ready.get(k) is True, 'ready ' + k)
        require(ready.get('fixtureSha256') == r['fixtureSha256'], 'fixture changed')
        require(integer(ready.get('windowId')) and integer(ready.get('nodes'), 1), 'ready window')
        native, dom = ready.get('native', {}), ready.get('dom', {})
        for k in ('attached', 'shown', 'windowFocus', 'imeKnown'):
            require(native.get(k) is True, 'native ' + k)
        require(native.get('windowId') == ready['windowId'] and integer(native.get('width'), 1) and integer(native.get('height'), 1), 'native layout')
        require(native.get('imeVisible') is False and dom.get('ready') is True and dom.get('active') == 'BODY', 'pre-input state')
        require(dom.get('composerEmpty') is True and dom.get('editorEmpty') is True, 'pre-input content')
        for k in ('events', 'trace', 'submitCount', 'buttonCount'):
            require(type(dom.get(k)) is int and dom[k] == 0, 'pre-input event')
        require(type(ready.get('providerPackage')) is str and bool(ready['providerPackage']) and
                type(ready.get('providerVersion')) is str and bool(ready['providerVersion']), 'provider')
        providers.add((ready['providerPackage'], ready['providerVersion']))
    require(len(providers) == 1, 'provider changed')
    require(len(set(identities[:11])) == 1, 'predecessor process changed')
    require((identities[-1] == identities[0]) if arm == 'warm' else
            all(a != b for a, b in zip(identities[-1], identities[0])), 'target process identity')
    boundary = r.get('boundary', {})
    require(boundary.get('verified') is True and type(boundary.get('quietDelayMs')) is int and boundary['quietDelayMs'] == 2000, 'boundary schedule')
    require(integer(boundary.get('actualDelayMs'), 2000) and integer(boundary.get('polls'), 1), 'boundary observation')
    b = boundary.get('after', {})
    require((b.get('pid'), b.get('processToken')) == identities[0], 'boundary binding')
    require(type(b.get('deathCount')) is int and b['deathCount'] == (1 if arm == 'reset' else 0), 'death count')
    require(b.get('binderAlive') is (arm == 'warm'), 'process death evidence')
    require(integer(b.get('deathAtElapsedRealtimeMs')) if arm == 'reset' else b.get('deathAtElapsedRealtimeMs') == -1, 'death timestamp')
    passed = r['targetStatus'] == 'passed'
    require(r.get('originalFailureRetained') is (not passed), 'original target failure lost')
    require(type(r.get('actionAttempts')) is int and r['actionAttempts'] in (0, 1), 'target repeated')
    require(r.get('actionAccepted') in (True, False, None) and type(r.get('actionAccepted')) in (bool, type(None)), 'action result')
    if passed:
        require(r['status'] == 'passed' and r['actionAttempts'] == 1 and r['actionAccepted'] is True, 'passed action')
        require(r.get('errorTypes') == [], 'passed with errors')
        action = cycles[-1].get('afterAction', {})
        dom = action.get('dom', {})
        require(action.get('complete') is True and action.get('nativeWindowMatched') is True, 'post action snapshot')
        require(dom.get('active') == 'composer' and dom.get('hasFocus') is True and dom.get('composerFocusin') == 1, 'focus result')
        require(dom.get('composerEmpty') is True and dom.get('editorEmpty') is True, 'action altered content')
        require(all(type(dom.get(k)) is int and dom[k] == 0 for k in ('events', 'focusout', 'submitCount', 'buttonCount')), 'unexpected action event')
    else:
        require(r['status'] == 'failed', 'failure promoted to pass')
    return {'eligible': True, 'targetPassed': passed, 'provider': list(next(iter(providers)))}


def active_method_records(output):
    """Only accept telemetry settled by code 2 inside the one active exact method."""
    fields, records = {}, []
    active, pending, ended = None, None, False
    for line in output.splitlines():
        field = re.fullmatch(r'INSTRUMENTATION_STATUS: (class|test)=(.*)', line)
        if field:
            fields[field[1]] = field[2]
        record = re.fullmatch(r'INSTRUMENTATION_STATUS: webview_process_lifetime=(.+)', line)
        if record:
            require(not ended and active == SELECTOR and pending is None, 'receipt outside active method')
            pending = record[1]
        code = re.fullmatch(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', line)
        if code:
            method = fields.get('class', '') + '#' + fields.get('test', '')
            if pending is not None:
                require(code[1] == '2' and active == SELECTOR and not ended, 'receipt requires diagnostic code 2')
                require(not fields or method == SELECTOR, 'diagnostic method mismatch')
                records.append(pending)
                pending = None
            if code[1] == '1':
                active = method
            elif code[1] != '2':
                active = None
            fields = {}
        if line.startswith('INSTRUMENTATION_CODE:'):
            require(pending is None, 'unsettled receipt at terminal')
            ended = True
            active = None
    require(pending is None, 'unsettled receipt at EOF')
    return records


def validate_output(output, arm):
    observed, problems = module(HERE / 'web-share-results.py').parse_results(output, {SELECTOR})
    result = {'observed': observed, 'problems': problems, 'contrastEligible': False, 'targetPassed': False}
    try:
        records = active_method_records(output)
        require(len(records) == 1 and len(records[0].encode()) <= 96 * 1024, 'one bounded receipt required')
        result['record'] = json.loads(records[0])
        verified = validate_record(result['record'], arm)
        require(observed == {SELECTOR: 'passed' if verified['targetPassed'] else 'failed'}, 'JUnit/receipt mismatch')
        ordinary_failures = {SELECTOR + ': failed', 'JUnit reported assertion failures'} if not verified['targetPassed'] else set()
        require(not any(p not in ordinary_failures for p in problems), 'incomplete instrumentation framing')
        result.update(contrastEligible=True, targetPassed=verified['targetPassed'], provider=verified['provider'])
    except (ValueError, KeyError, TypeError) as error:
        result['problems'].append('Invalid process lifetime receipt: ' + str(error))
    return result


def main():
    require(os.environ.get('GITHUB_ACTIONS') == 'true', 'Disposable GitHub Actions emulator required')
    require(len(sys.argv) == 3 and sys.argv[2] in ('warm', 'reset'), 'APK directory and arm required')
    head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
    require(re.fullmatch('[a-f0-9]{40}', head) and head == os.environ.get('GITHUB_SHA'), 'source mismatch')
    adb = ['adb', '-s', 'emulator-5554']
    def run(*args, **kwargs):
        return subprocess.run([*adb, *args], check=True, text=True, timeout=180, **kwargs)
    require(run('shell', 'getprop', 'ro.kernel.qemu', capture_output=True).stdout.strip() == '1', 'Non-emulator refused')
    require(run('shell', 'getprop', 'ro.build.version.sdk', capture_output=True).stdout.strip() == '35', 'API35 required')
    apks = list(Path(sys.argv[1]).rglob('*.apk'))
    apps = [p for p in apks if p.name.endswith('-debug.apk')]
    tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
    require(len(apps) == len(tests) == 1 and len(apks) == 2, 'Exact app/test APK pair required')
    aapts = sorted((Path(os.environ['ANDROID_HOME']) / 'build-tools').glob('*/aapt'))
    require(bool(aapts), 'aapt unavailable')
    packages = []
    for apk, expected in ((apps[0], PACKAGE), (tests[0], PACKAGE + '.test')):
        require(not apk.is_symlink(), 'APK symlink refused')
        badging = subprocess.check_output([str(aapts[-1]), 'dump', 'badging', str(apk)], text=True, timeout=30)
        require(re.findall(r"^package: name='([^']+)'", badging, re.MULTILINE) == [expected], 'Unexpected APK package')
        packages.append({'package': expected, 'bytes': apk.stat().st_size, 'sha256': hashlib.sha256(apk.read_bytes()).hexdigest()})
    metadata = {k: run('shell', *v, capture_output=True).stdout.strip() for k, v in {
        'fingerprint': ['getprop', 'ro.build.fingerprint'], 'webview': ['dumpsys', 'webviewupdate'],
        'sdk': ['getprop', 'ro.build.version.sdk']}.items()}
    # Verify both package identities before either install. Never select physical devices.
    for apk in (apps[0], tests[0]):
        run('install', '-r', '-t', str(apk))
    listed = run('shell', 'pm', 'list', 'instrumentation', capture_output=True).stdout
    matches = re.findall(r'instrumentation:(' + re.escape(PACKAGE + '.test') + r')/(\S+) \(target=' + re.escape(PACKAGE) + r'\)', listed)
    require(len(matches) == 1, 'Exact isolated instrumentation required')
    package, runner = matches[0]
    arm = sys.argv[2]
    code, output = None, ''
    try:
        p = subprocess.run([*adb, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', SELECTOR,
            '-e', 'enableReaderLikeService', 'true', '-e', 'enableWebViewProcessLifetime', 'true',
            '-e', 'processLifetimeArm', arm, f'{package}/{runner}'], text=True, capture_output=True, timeout=900)
        code, output = p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired as error:
        output = error.stdout or ''
        if isinstance(output, bytes):
            output = output.decode(errors='replace')
    Path(PREFIX + 'instrument.txt').write_text(output)
    verified = validate_output(output, arm)
    receipt = {'source': head, 'arm': arm, 'environment': metadata, 'apks': packages,
        'exitCode': code, 'rawSHA256': hashlib.sha256(output.encode()).hexdigest(), **verified}
    Path(PREFIX + 'receipt.json').write_text(json.dumps(receipt, indent=2, ensure_ascii=False) + '\n')
    print(json.dumps({'arm': arm, 'contrastEligible': verified['contrastEligible'],
                      'targetPassed': verified['targetPassed'], 'exitCode': code}))
    require(code == 0 and verified['contrastEligible'] and verified['targetPassed'] and not verified['problems'],
            'Target failed or experiment incomplete; original result retained, no retry')


if __name__ == '__main__':
    main()
