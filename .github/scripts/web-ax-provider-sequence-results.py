#!/usr/bin/env python3
"""Exact seven class / 48 method comparison. Completeness never changes a JUnit failure."""
import hashlib
import importlib.util
import json
from pathlib import Path
import re

HERE = Path(__file__).resolve().parent
SOURCE = '63fd3356ee1c11a0606628157a6a940da47c9413'
PACKAGE = 'io.woowtech.agent.pocomediaqa'
COMPONENT = PACKAGE + '.test/com.wangzan101.mika.woowbot.ReaderLikeAccessibilityService'
VERSIONS = {'stock124': '124.0.6367.219', 'snapshot161': '161.0.8199.0'}
MANIFEST = json.loads((HERE / 'web-ax-provider-sequence-order.json').read_text())
LIMIT = 8 * 1024 * 1024
SETTING_KEYS = {'secure/' + k for k in ('enabled_accessibility_services','accessibility_enabled',
    'show_ime_with_hard_keyboard','default_input_method','enabled_input_methods','selected_input_method_subtype')} | {
    'system/font_scale','global/window_animation_scale','global/transition_animation_scale','global/animator_duration_scale'}
spec = importlib.util.spec_from_file_location('original_share_results', HERE / 'web-share-results.py')
legacy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(legacy)
spec = importlib.util.spec_from_file_location('sequence_io', HERE / 'web-ax-provider-sequence-io.py')
io = importlib.util.module_from_spec(spec)
spec.loader.exec_module(io)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def strict_json(text):
    def pairs(items):
        result = {}
        for key, value in items:
            require(key not in result, 'Duplicate JSON key')
            result[key] = value
        return result
    return json.loads(text, object_pairs_hook=pairs,
                      parse_constant=lambda _: (_ for _ in ()).throw(ValueError('Nonfinite JSON')))


def service_valid(record, visible):
    require(isinstance(record, dict) and record.get('requiredComponent') == COMPONENT and
            type(record.get('automationFlags')) is int and record['automationFlags'] == 1 and
            type(record.get('managerEnabled')) is bool, 'Reader identity/flags malformed')
    services = record.get('enabledServicesVisibleToApp')
    require(isinstance(services, list), 'Reader services missing')
    for service in services:
        require(isinstance(service, dict) and isinstance(service.get('id'), str) and
                all(type(service.get(k)) is int for k in ('eventTypes', 'feedbackType', 'flags', 'capabilities')),
                'Malformed reader metadata')
    if visible:
        found = [s for s in services if s['id'] == COMPONENT]
        require(record['managerEnabled'] and len(found) == 1 and
                found[0]['eventTypes'] & 20484 == 20484 and found[0]['feedbackType'] & 1 == 1 and
                found[0]['capabilities'] & 1 == 1, 'Reader not actually visible')
    keyboard = record.get('keyboardEnvironment', {})
    require(type(keyboard.get('api')) is int and keyboard['api'] == 35 and
            keyboard.get('hardware') in ('ranchu', 'goldfish') and
            keyboard.get('showImeWithHardKeyboard') == '1' and
            keyboard.get('defaultInputMethod') == 'com.android.inputmethod.latin/.LatinIME',
            'Keyboard environment differs')


def audit_class(raw, item):
    name = item['className']
    cls = 'com.wangzan101.mika.woowbot.' + name
    expected_order = [cls + '#' + m for m in item['methods']]
    observed, problems = legacy.parse_results(raw, set(expected_order))
    errors = []
    normal = {m + ': failed' for m, status in observed.items() if status == 'failed'}
    if normal:
        normal.add('JUnit reported assertion failures')
    errors.extend(p for p in problems if p not in normal)
    starts, services, acks = [], [], []
    current, active, ended, last_key = {}, None, False, None
    stacks = {}
    try:
        require(len(raw.encode()) <= LIMIT and '\ufffd' not in raw, 'Class raw exceeds cap or invalid UTF8')
        for line in raw.splitlines():
            match = re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)', line)
            if match:
                require(not ended, 'Status after terminal')
                key, value = match.groups()
                require(key not in current, 'Duplicate status field')
                current[key], last_key = value, key
            elif line.startswith('INSTRUMENTATION_STATUS_CODE:'):
                require(not ended, 'Status code after terminal')
                code = line.partition(':')[2].strip()
                method = current.get('class', '') + '#' + current.get('test', '')
                if code == '1':
                    require(active is None and method in expected_order, 'Overlapping/wrong method start')
                    require(set(current) <= {'class','test','numtests','current','id','stream'}, 'Diagnostic on start')
                    starts.append(method)
                    active = method
                elif code in ('0', '-2'):
                    require(active == method, 'Unbound method terminal')
                    if code == '-2':
                        stack = current.get('stack', '')
                        stacks[method] = stack
                        # Do not treat teardown/setup exceptions as comparable functional failures.
                        require(stack.startswith(('java.lang.AssertionError', 'org.junit.ComparisonFailure')) and
                                not re.search(r'\.(?:tearDown|afterMethod|afterClass|setUp|beforeMethod|beforeClass)\(|MultipleFailureException|There were \d+ errors', stack),
                                'Failure cleanup/setup is unknown')
                        require(any('.' + m + '(' in stack for m in item['methods']), 'Missing method body failure frame')
                    active = None
                elif code == '2':
                    if 'class' in current or 'test' in current:
                        require(active is not None and method == active, 'Wrong diagnostic method')
                    for key, value in current.items():
                        if key in ('class','test','numtests','current','id','stream','stack'):
                            continue
                        if key == 'real_service_configuration':
                            data = strict_json(value)
                            services.append((active, len(starts), data))
                        else:
                            require(active is not None, 'Unbound diagnostic')
                            if key == 'vanilla_destroy_acknowledged':
                                require(value == 'true', 'Vanilla destruction not acknowledged')
                                acks.append(active)
                            elif value.startswith('{'):
                                strict_json(value)
                            require(key != 'failed_editable_dom_child_probe', 'Mutation probe forbidden')
                else:
                    raise ValueError('Error/skip/unknown status code')
                current, last_key = {}, None
            elif line.startswith('INSTRUMENTATION_CODE:'):
                require(not ended and not current and active is None and line == 'INSTRUMENTATION_CODE: -1',
                        'Terminal framing invalid')
                ended = True
            elif line.startswith('INSTRUMENTATION_RESULT:'):
                require(active is None and not current and not ended, 'Premature result record')
                last_key = None
            elif last_key in ('stack', 'stream'):
                current[last_key] += '\n' + line
        require(ended and not current and active is None, 'Unfinished instrumentation')
        require(starts == expected_order, 'Actual JUnit start order differs')
        prefix = {'BotWebRealServiceProductDeviceTest':'product',
                  'BotWebRealServiceVanillaDeviceTest':'vanilla',
                  'BotWebAssistSnapshotDeviceTest':'assist-positive-control'}.get(name)
        if prefix:
            phases = ['before', 'before-WebView']
            expected_bindings = [(None, 0), (None, 0)]
            per_method = [prefix + '-before-method'] + ([] if prefix == 'assist-positive-control' else [prefix + '-ready']) + [prefix + '-after-method']
            for i, method in enumerate(expected_order, 1):
                phases.extend(per_method)
                expected_bindings.extend([(method, i)] * len(per_method))
            phases.extend(['after-test-before-restore', 'restored'])
            expected_bindings.extend([(None, len(expected_order))] * 2)
            require([s[2].get('phase') for s in services] == phases and
                    [(s[0], s[1]) for s in services] == expected_bindings, 'Reader phase order/binding incomplete')
            for _, _, data in services:
                service_valid(data, data['phase'] not in ('before', 'restored'))
                require(data['keyboardEnvironment'] == services[0][2]['keyboardEnvironment'], 'Keyboard environment changed')
            require({k:v for k,v in services[0][2].items() if k != 'phase'} ==
                    {k:v for k,v in services[-1][2].items() if k != 'phase'}, 'Class reader restoration differs')
        else:
            require(not services, 'Unexpected reader class lifetime')
        require(acks == (expected_order if prefix == 'vanilla' else []), 'Vanilla cleanup receipts incomplete')
    except (ValueError, KeyError, TypeError) as error:
        errors.append(str(error))
    return {'complete': not errors, 'allPassed': not errors and all(s == 'passed' for s in observed.values()),
            'observed': observed, 'startOrder': starts, 'errors': errors,
            'readerPhaseCount': len(services), 'failureMethods': sorted(stacks),
            'rawSHA256': hashlib.sha256(raw.encode()).hexdigest()}


def audit_directory(directory, receipt):
    errors, classes = [], {}
    root = Path(directory)
    try:
        require(type(receipt.get('schema')) is int and receipt.get('schema') == 1 and receipt.get('apkSource') == SOURCE and receipt.get('arm') in VERSIONS,
                'Receipt source/arm invalid')
        require(re.fullmatch('[a-f0-9]{40}', receipt.get('workflowSource', '')) is not None, 'Workflow source missing')
        require(receipt.get('manifestSHA256') == hashlib.sha256((HERE / 'web-ax-provider-sequence-order.json').read_bytes()).hexdigest(), 'Order manifest differs')
        require(all(type(receipt.get(k)) is int and receipt[k] > 0 for k in ('runId','runAttempt','jobId')), 'Run/job/attempt missing')
        job = strict_json((root / 'job.json').read_text())
        require(job['id'] == receipt['jobId'] and job['head_sha'] == receipt['workflowSource'] and
                job['run_id'] == receipt['runId'] and job['run_attempt'] == receipt['runAttempt'] and
                job['name'] == 'provider-sequence-' + receipt['arm'], 'Job provenance differs')
        provenance = strict_json((root / 'fixed-build.json').read_text())
        io.validate_build(provenance['run'], provenance['build'], provenance['artifact'], MANIFEST)
        require(strict_json((root / 'acquisition.json').read_text()) == receipt['acquisition'], 'Acquisition receipt differs')
        require(receipt.get('classOrder') == [x['className'] for x in MANIFEST['classes']], 'Class grouping differs')
        require(receipt.get('runnerErrors') == [] and receipt.get('priorSettingsCaptured') is True,
                'Runner/setup unknown')
        require(receipt['cleanup']['verified'] is True and receipt['cleanup']['processesStopped'] is True and
                receipt['cleanup']['errors'] == [] and set(receipt['cleanup']['settingsRestored']) ==
                {'enabled_accessibility_services', 'accessibility_enabled'} and all(
                v.get('attempted') is True and v.get('verified') is True for v in receipt['cleanup']['settingsRestored'].values()),
                'Runner cleanup not verified')
        require(receipt.get('settingsUnchanged') is True and set(receipt['settingsBefore']) == SETTING_KEYS and
                all(isinstance(v,str) for v in receipt['settingsBefore'].values()) and
                receipt['settingsBefore']['secure/show_ime_with_hard_keyboard'] == '1' and
                receipt['settingsBefore']['secure/default_input_method'] == 'com.android.inputmethod.latin/.LatinIME' and
                receipt['settingsBefore'] == receipt['settingsAfter'],
                'Settings not restored')
        require(receipt['environment']['sdk'] == '35' and receipt['environment']['qemu'] == '1' and
                receipt['environment']['hardware'] in ('ranchu','goldfish') and
                receipt['environment']['providerVersion'] == VERSIONS[receipt['arm']] and
                receipt['providerAfter'] == VERSIONS[receipt['arm']], 'Provider/emulator differs')
        require(receipt['reboot']['verified'] is True and receipt['reboot']['before'] != receipt['reboot']['after'] and all(re.fullmatch('[a-f0-9-]{36}',receipt['reboot'][k]) for k in ('before','after')), 'Matched reboot absent')
        require(receipt['acquisition']['verified'] is True and receipt['acquisition']['build'] == MANIFEST['build'], 'APK provenance differs')
        require(set(receipt['acquisition']['apks']) == {PACKAGE, PACKAGE + '.test'} and all(
                type(x.get('bytes')) is int and x['bytes'] > 0 and re.fullmatch('[a-f0-9]{64}', x.get('sha256', '')) and
                re.fullmatch('[a-f0-9]{64}',x.get('certificate',''))
                for x in receipt['acquisition']['apks'].values()), 'APK pair identity missing')
        require(len({x['certificate'] for x in receipt['acquisition']['apks'].values()}) == 1, 'App/test certificates differ')
        if receipt['arm'] == 'snapshot161':
            require(receipt['providerPackaging']['payloadUnchanged'] is True and
                    receipt['providerPackaging']['originalSha256'] == '915f94683f1f3fdf9e626bc95615dc98491d7707eeb3e24f3de90a0558033f86' and
                    receipt['providerPackaging']['publicAospTestCertificate'] == 'a40da80a59d170caa950cf15c18c454d47a39b26989d8b640ecd745ba71bf5dc' and
                    type(receipt['providerPackaging']['payloadEntriesCompared']) is int and receipt['providerPackaging']['payloadEntriesCompared'] > 0,
                    'Provider signature/payload evidence absent')
        require(set(receipt['classes']) == set(receipt['classOrder']), 'Missing/extra classes')
        for item in MANIFEST['classes']:
            name = item['className']
            raw = (root / item['rawFile']).read_text()
            audit = audit_class(raw, item)
            classes[name] = audit
            require(receipt['classes'][name]['exitCode'] == 0 and receipt['classes'][name]['timedOut'] is False and receipt['classes'][name]['truncated'] is False and
                    receipt['classes'][name]['rawSHA256'] == audit['rawSHA256'], 'Class raw/exit mismatch')
            errors.extend(name + ': ' + e for e in audit['errors'])
    except (ValueError, KeyError, TypeError, OSError) as error:
        errors.append(str(error))
    states = {k:v for a in classes.values() for k,v in a['observed'].items()}
    eligible = not errors and len(states) == 48 and all(s in ('passed','failed') for s in states.values())
    return {'schema':1, 'comparisonEligible': eligible, 'allPassed': eligible and all(s == 'passed' for s in states.values()),
            'passed': sum(s == 'passed' for s in states.values()), 'failed': sum(s == 'failed' for s in states.values()),
            'observed': states, 'classes': classes, 'errors': errors}


def compare_receipts(left_dir, right_dir):
    dirs = (Path(left_dir), Path(right_dir))
    try:
        receipts = [strict_json((d / 'receipt.json').read_text()) for d in dirs]
    except (ValueError, OSError) as error:
        return {'comparisonEligible':False, 'arms':{}, 'errors':[str(error)]}
    audits = [audit_directory(d,r) for d,r in zip(dirs, receipts)]
    errors = []
    try:
        require([r['arm'] for r in receipts] == ['stock124', 'snapshot161'], 'Exact two arms required')
        require(all(a['comparisonEligible'] for a in audits), 'Incomplete arm')
        for key in ('workflowSource','apkSource','manifestSHA256','acquisition','settingsBefore','settingsAfter','classOrder','runId','runAttempt'):
            require(receipts[0][key] == receipts[1][key], 'Cross-arm mismatch: ' + key)
        for key in ('fingerprint','sdk','qemu','hardware'):
            require(receipts[0]['environment'][key] == receipts[1]['environment'][key], 'Different system image')
        require(receipts[0]['jobId'] != receipts[1]['jobId'], 'Fresh independent jobs required')
    except (ValueError, KeyError, TypeError) as error:
        errors.append(str(error))
    return {'comparisonEligible': not errors, 'arms': dict(zip(VERSIONS, audits)), 'errors':errors,
            'scope':'One full fixed sequence per provider; preserves failures; not leaf-cache causality, POCO, or product repair'}


if __name__ == '__main__':
    import sys
    if len(sys.argv) != 4:
        raise SystemExit('Usage: web-ax-provider-sequence-results.py STOCK_DIR SNAPSHOT_DIR OUTPUT_JSON')
    result = compare_receipts(sys.argv[1], sys.argv[2])
    Path(sys.argv[3]).write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({'comparisonEligible':result['comparisonEligible'],
                     'arms':{k:{n:v[n] for n in ('passed','failed','allPassed')} for k,v in result['arms'].items()},
                     'errors':result['errors']}))
    raise SystemExit(0 if result['comparisonEligible'] and all(x['allPassed'] for x in result['arms'].values()) else 1)
