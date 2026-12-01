#!/usr/bin/env python3
"""Exercise receipt validation with complete and deliberately corrupted receipts."""
import importlib.util
import json
from pathlib import Path

here = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('validator', here / 'validate-android-results.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
fixture = (here.parents[1] / 'app/src/profileWireTest/assets/woowbot/joint-release/joint-vectors.json').read_bytes()
cases = json.loads(fixture)['cases']
RUN = 'joint_35_1234567890123456'
def receipts():
    records, logs = [], []
    for index, case in enumerate(cases):
        name = f'exactBytesAndExpectedResult[{index}: {case["name"]}]'
        identity = f'vector-{index + 1:02d}'
        common = f'INSTRUMENTATION_STATUS: class={module.WIRE[:-1]}\nINSTRUMENTATION_STATUS: test={name}\n'
        records.append(common + 'INSTRUMENTATION_STATUS: numtests=43\nINSTRUMENTATION_STATUS_CODE: 1\n' +
                       f'INSTRUMENTATION_STATUS: jointRun={RUN}\nINSTRUMENTATION_STATUS: jointTest={identity}\nINSTRUMENTATION_STATUS: jointPid=123\nINSTRUMENTATION_STATUS_CODE: 2\n' +
                       common + 'INSTRUMENTATION_STATUS_CODE: 0\n')
        result = case['expected']
        logs.append(f'I/JointRelease(  123): JR1 run={RUN} test={identity} event=vector api=35 index={index + 1} expected={result} actual={result}\n')
    inst = ''.join(records) + 'INSTRUMENTATION_CODE: -1\n'
    log = (f'I/JointRelease(  123): JT1 run={RUN} test=vector-01 event=tls api=35 trusted=pass hostname=refused issuer=refused classic=pass source=pass tamper=refused status401=refused\n' + ''.join(logs))
    return inst, log


if __name__ == "__main__":
    inst, log = receipts()
    assert not module.validate(fixture, inst, log, 35, RUN)[0]
    logs = log.splitlines(keepends=True)
    for bad_inst, bad_log in [(inst, ''.join(logs[:-1])), (inst.replace('INSTRUMENTATION_STATUS_CODE: 0', 'INSTRUMENTATION_STATUS_CODE: -2', 1), log),
                              (inst, log + logs[0]), (inst.replace('INSTRUMENTATION_STATUS_CODE: 0', 'INSTRUMENTATION_STATUS_CODE: -2', 1), log),
                              (inst, log.replace('actual=verified-no-capabilities', 'actual=JOINT_RELEASE_UNVERIFIED', 1)),
                              (inst, log.replace('JointRelease(  123)', 'JointRelease(  124)', 1)), (inst + 'extra\n', log)]:
        assert module.validate(fixture, bad_inst, bad_log, 35, RUN)[0]
    assert module.validate(fixture, inst, log.replace('hostname=refused', 'hostname=pass'), 35, RUN)[0]
    assert module.validate(fixture, inst, '\n'.join(x for x in log.splitlines() if 'JT1 ' not in x), 35, RUN)[0]
    assert module.validate(fixture + b' ', inst, log, 35, RUN)[0]
    assert module.validate(fixture, inst.replace('exactBytesAndExpectedResult[', 'exactBytesAndExpected['), log, 35, RUN)[0]
    print('Joint result validator: complete receipt accepted; missing, duplicate, failed, altered and mismatched receipts rejected')
