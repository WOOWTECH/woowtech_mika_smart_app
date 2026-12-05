#!/usr/bin/env python3
"""Offline only: fake adb responses, real bounded local Python subprocesses."""
import ast
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
spec = importlib.util.spec_from_file_location('preflight', HERE/'play-virtual-touch-preflight.py')
p = importlib.util.module_from_spec(spec); spec.loader.exec_module(p)
HEAD = 'a'*40
CONFIG = '''# Typical avdmanager config.ini syntax, including spaces around equals.
PlayStore.enabled = true
abi.type = x86_64
hw.device.name = pixel_7
image.sysdir.1 = system-images/android-35/google_apis_playstore/x86_64/
tag.id = google_apis_playstore
'''
GETEVENT = '''add device 1: /dev/input/event4
  name:     "virtio_input_multi_touch_1"
  events:
    KEY (0001): BTN_TOUCH BTN_TOOL_FINGER
    ABS (0003): ABS_MT_SLOT : value 0, min 0, max 9, fuzz 0, flat 0, resolution 0
                ABS_MT_POSITION_X : value 0, min 0, max 32767, fuzz 0, flat 0, resolution 0
                ABS_MT_POSITION_Y : value 0, min 0, max 32767, fuzz 0, flat 0, resolution 0
                ABS_MT_TRACKING_ID : value 0, min 0, max 65535, fuzz 0, flat 0, resolution 0
  input props:
    INPUT_PROP_DIRECT
'''
DUMP = 'INPUT MANAGER (dumpsys input)\nEvent Hub State:\n  Device 4:\nInput Reader State:\nInput Dispatcher State:\n'
RESPONSES = {
    'state': 'device\n', 'avd-name': p.AVD+'\nOK\n', 'sdk': '35\n', 'qemu': '1\n',
    'hardware': 'ranchu\n', 'abi': 'x86_64\n', 'boot': '1\n',
    'fingerprint': 'google/sdk_gphone64_x86_64/emu64xa:15/AP3A.241005.015/123456:user/release-keys\n',
    'event-types': 'EV_SYN 0\nEV_KEY 1\nEV_ABS 3\nOK\n',
    'event-codes-abs': 'ABS_X 0\nABS_Y 1\nABS_MT_POSITION_X 53\nABS_MT_POSITION_Y 54\nOK\n',
    'event-codes-key': 'KEY_A 30\nBTN_TOUCH 330\nBTN_TOOL_FINGER 325\nOK\n',
    'getevent-lp': GETEVENT, 'dumpsys-input': DUMP,
}
FALSE_CLAIMS = ('inputReaderMappingVerified','talkBackGesturesVerified','inputEventsInjected','settingsChanged','apkInstalled')


def result(stdout=b'', stderr=b'', status='observed', code=0):
    if isinstance(stdout,str): stdout=stdout.encode()
    if isinstance(stderr,str): stderr=stderr.encode()
    return dict(stdout=stdout,stderr=stderr,status=status,exitCode=code,elapsedMs=1,capBytes=65536)


class Sandbox(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.old=Path.cwd(); os.chdir(self.tmp.name); self.addCleanup(os.chdir,self.old)
        for file in p.FILES:
            target=Path(file); target.parent.mkdir(parents=True,exist_ok=True)
            target.write_bytes((REPO/file).read_bytes())
        self.sources={f:Path(f).read_bytes() for f in p.FILES}
        self.config=Path('avds')/(p.AVD+'.avd/config.ini')
        self.config.parent.mkdir(parents=True); self.config.write_text(CONFIG)
        self.env=dict(GITHUB_ACTIONS='true',RUNNER_OS='Linux',GITHUB_EVENT_NAME='workflow_dispatch',
                      GITHUB_REF='refs/heads/'+p.BRANCH,VIRTUAL_TOUCH_FRESH_AVD='true',GITHUB_SHA=HEAD,
                      GITHUB_RUN_ID='12345',GITHUB_RUN_ATTEMPT='1',ANDROID_AVD_HOME=str(Path('avds').resolve()))
        self.calls=[]; self.overrides={}

    def execute(self,argv,seconds,cap):
        self.calls.append(list(argv))
        self.assertGreater(seconds,0); self.assertLessEqual(seconds,25)
        if argv==['git','rev-parse','HEAD']: return result(HEAD+'\n')
        if argv[:2]==['git','show']:
            self.assertTrue(argv[2].startswith(HEAD+':'))
            return result(self.sources[argv[2][41:]])
        self.assertEqual(argv[:3],['adb','-s','emulator-5554'])
        matches=[alias for alias,args in p.COMMANDS.items() if list(args)==argv[3:]]
        self.assertEqual(len(matches),1,'unexpected or mutating command')
        alias=matches[0]
        r=dict(self.overrides.get(alias,result(RESPONSES[alias])))
        r['capBytes']=cap
        self.assertLessEqual(len(r['stdout'])+len(r['stderr']),cap)
        return r

    def run_collect(self):
        code=p.collect(self.env,self.execute)
        raw=p.RECEIPT.read_bytes(); self.assertLessEqual(len(raw),p.JSON_CAP)
        receipt=json.loads(raw)
        self.assertIs(receipt['hardwareInventoryOnly'],True)
        for key in FALSE_CLAIMS: self.assertIs(receipt[key],False)
        for command in receipt.get('commands',{}).values():
            for key in ('stdout','stderr'):
                item=command[key]; data=Path(item['file']).read_bytes()
                self.assertEqual((len(data),p.digest(data)),(item['bytes'],item['sha256']))
        return code,receipt

    def test_complete_inventory_is_not_mapping_or_gesture_acceptance(self):
        code,r=self.run_collect(); self.assertEqual(code,0); self.assertEqual(r['status'],'complete')
        self.assertEqual((r['sourceHead'],r['runId'],r['runAttempt'],r['serial']),(HEAD,'12345','1',p.SERIAL))
        self.assertEqual(r['scriptSHA256'],p.digest(self.sources[p.FILES[0]]))
        self.assertEqual(r['sourceHashes'],{f:p.digest(v) for f,v in self.sources.items()})
        self.assertEqual(r['inventory']['getevent-lp']['directTouchCandidates'],1)
        self.assertEqual([c[3:] for c in self.calls if c[0]=='adb'],[list(v) for v in p.COMMANDS.values()])
        self.assertNotIn('passed',r); self.assertNotIn('completeSuccess',r)

    def test_environment_rejections_before_any_command(self):
        for key,value in [('GITHUB_ACTIONS','false'),('RUNNER_OS','macOS'),('GITHUB_EVENT_NAME','push'),
                          ('GITHUB_REF','refs/heads/main'),('VIRTUAL_TOUCH_FRESH_AVD','false'),
                          ('GITHUB_SHA','bad'),('GITHUB_RUN_ID','0'),('GITHUB_RUN_ATTEMPT','true')]:
            with self.subTest(key=key),patch.dict(self.env,{key:value}):
                self.calls.clear(); code,r=self.run_collect()
                self.assertEqual(code,1); self.assertEqual(self.calls,[]); self.assertEqual(r['status'],'admission_failed')

    def test_dirty_source_rejected_before_adb(self):
        Path(p.FILES[0]).write_bytes(self.sources[p.FILES[0]]+b'\n')
        code,r=self.run_collect(); self.assertEqual(code,1); self.assertEqual(r['errorCode'],'DirtySource')
        self.assertFalse(any(c[0]=='adb' for c in self.calls))

    def test_wrong_checkout_rejected_before_adb(self):
        original=self.execute
        def wrong(argv,seconds,cap):
            return result('b'*40+'\n') if argv==['git','rev-parse','HEAD'] else original(argv,seconds,cap)
        with patch.object(self,'execute',wrong):
            code,r=self.run_collect()
        self.assertEqual(code,1); self.assertEqual(r['errorCode'],'CheckoutMismatch')

    def test_typical_config_with_and_without_whitespace(self):
        first=p.avd_config(self.env)
        self.config.write_text(CONFIG.replace(' = ','='))
        second=p.avd_config(self.env)
        self.assertEqual(first['target'],second['target']); self.assertNotEqual(first['sha256'],second['sha256'])

    def test_config_mismatch_duplicate_or_oversize_rejected(self):
        for value in [CONFIG.replace('android-35','android-36'),CONFIG.replace('google_apis_playstore','google_apis'),
                      CONFIG.replace('PlayStore.enabled = true','PlayStore.enabled = false'),
                      CONFIG+' tag.id=google_apis_playstore\n',CONFIG+'bad line\n','x'*65537]:
            with self.subTest(size=len(value)):
                self.config.write_text(value)
                with self.assertRaises(ValueError): p.avd_config(self.env)
        self.config.write_text(CONFIG)

    def test_wrong_device_context_cannot_reach_inventory(self):
        for alias,value in [('sdk','36'),('qemu','0'),('hardware','physical'),('abi','arm64-v8a'),('boot','0'),
                            ('fingerprint','not a known fresh Play image'),('avd-name','other\nOK')]:
            with self.subTest(alias=alias):
                self.calls.clear(); self.overrides={alias:result(value)}
                code,r=self.run_collect(); self.assertEqual(code,1)
                self.assertNotIn('inventory',r)
                self.assertFalse(any('event' in c or 'getevent' in c for c in self.calls))

    def test_missing_device_is_explicit(self):
        self.overrides['state']=result(stderr='error: device not found',status='command_failed',code=1)
        code,r=self.run_collect(); self.assertEqual(code,1)
        self.assertTrue(r['commands']['state']['deviceUnavailable'])

    def test_permission_failure_preserves_raw_and_unknown(self):
        self.overrides['getevent-lp']=result(stderr='/dev/input/event0: Permission denied\n',status='command_failed',code=1)
        code,r=self.run_collect(); self.assertEqual(code,1)
        self.assertTrue(r['inventory']['getevent-lp']['permissionDenied'])
        self.assertEqual(r['inventory']['getevent-lp']['status'],'unknown')
        self.assertIn('dumpsys-input',r['commands'])

    def test_partial_getevent_warning_not_complete(self):
        self.overrides['getevent-lp']=result(GETEVENT+'could not open /dev/input/event6: Permission denied\n')
        code,r=self.run_collect(); self.assertEqual(code,1)
        self.assertEqual(r['inventory']['getevent-lp']['status'],'partial')
        self.assertTrue(r['commands']['getevent-lp']['permissionDenied'])

    def test_stderr_or_malformed_console_not_complete(self):
        for item in [result(RESPONSES['event-types'],stderr='unclassified warning'),result('EV_ABS\nKO: unavailable\n'),result('OK\n')]:
            with self.subTest(item=item):
                self.overrides['event-types']=item
                code,r=self.run_collect(); self.assertEqual(code,1); self.assertFalse(r['inventoryComplete'])

    def test_command_timeout_limit_and_nonzero_not_complete(self):
        for status in ('timeout','output_limit','command_failed'):
            with self.subTest(status=status):
                self.overrides['dumpsys-input']=result(DUMP,status=status,code=1)
                code,r=self.run_collect(); self.assertEqual(code,1)
                self.assertEqual(r['commands']['dumpsys-input']['status'],status)
                self.assertEqual(r['inventory']['dumpsys-input']['status'],'unknown')

    def test_unknown_dump_not_complete(self):
        self.overrides['dumpsys-input']=result('not supported\n')
        code,r=self.run_collect(); self.assertEqual(code,1); self.assertEqual(r['inventory']['dumpsys-input']['status'],'unknown')

    def test_receipt_cap_fails_without_publishing_oversized_json(self):
        with patch.object(p,'input_summary',return_value={'status':'observed','oversize':'x'*p.JSON_CAP}):
            code,r=self.run_collect()
        self.assertEqual(code,1); self.assertEqual(r['status'],'receipt_limit'); self.assertTrue(r['truncated'])
        self.assertTrue((p.OUT/'dumpsys-input.txt').is_file())

    def test_deadline_expiry_no_adb_no_retry(self):
        with patch.object(p,'TOTAL_SECONDS',0): code,r=self.run_collect()
        self.assertEqual(code,1); self.assertEqual(self.calls,[]); self.assertEqual(r['errorCode'],'TotalDeadline')


class Parsers(unittest.TestCase):
    def test_exact_console_symbols_not_near_or_unlisted_claims(self):
        r=p.console_symbols('EV_ABS_NEAR 3\nXEV_KEY 1\nEV_SYN 0\nOK\n','types')
        self.assertEqual(r['knownSymbols'],['EV_SYN']); self.assertFalse(r['mappingVerified'])

    def test_console_duplicate_missing_status_error_and_bound_reject(self):
        for value in ('EV_KEY\nEV_KEY\nOK','EV_KEY','OK','EV_KEY\npermission denied\nOK',
                      '\n'.join('KEY_TEST_'+str(i) for i in range(769))+'\nOK'):
            with self.subTest(size=len(value)):
                with self.assertRaises(ValueError): p.console_symbols(value,'key' if 'KEY_TEST_' in value else 'types')

    def test_direct_mt_inventory_is_capability_only(self):
        d=p.getevent_inventory(GETEVENT)['devices'][0]
        self.assertEqual(d['nameClass'],'virtio_multitouch'); self.assertTrue(d['directTouchCandidate'])
        self.assertEqual(d['absoluteAxes']['ABS_MT_POSITION_X'],{'min':0,'max':32767})
        self.assertEqual(d['buttons'],['BTN_TOUCH','BTN_TOOL_FINGER'])
        self.assertFalse(p.getevent_inventory(GETEVENT)['mappingVerified'])

    def test_non_direct_and_near_property_cannot_be_touch_candidate(self):
        for prop in ('INPUT_PROP_POINTER','INPUT_PROP_DIRECT_NEAR','none'):
            d=p.getevent_inventory(GETEVENT.replace('INPUT_PROP_DIRECT',prop))['devices'][0]
            self.assertFalse(d['directProperty']); self.assertFalse(d['directTouchCandidate'])

    def test_name_does_not_supply_capabilities_or_leak(self):
        name='private fixture BTN_LEFT INPUT_PROP_DIRECT ABS_X'
        value=GETEVENT.replace('virtio_input_multi_touch_1',name).replace('INPUT_PROP_DIRECT\n','INPUT_PROP_POINTER\n')
        r=p.getevent_inventory(value); d=r['devices'][0]
        self.assertEqual(d['nameClass'],'other'); self.assertFalse(d['directProperty']); self.assertNotIn('BTN_LEFT',d['buttons'])
        self.assertNotIn(name,json.dumps(r)); self.assertNotIn('/dev/input',json.dumps(r))

    def test_exact_virtio_name_range(self):
        for name,known in [('virtio_input_multi_touch_11',True),('virtio_input_multi_touch_12',False),('virtio_input_multi_touch_1x',False)]:
            d=p.getevent_inventory(GETEVENT.replace('virtio_input_multi_touch_1',name))['devices'][0]
            self.assertEqual(d['nameClass']=='virtio_multitouch',known)

    def test_malformed_device_range_duplicate_or_overflow_reject(self):
        variants=[GETEVENT.replace('min 0, max 9','min 10, max 9'),GETEVENT.replace('min 0, max 9','min 0, max 2147483648'),
                  GETEVENT.replace('min 0, max 9','unknown'),GETEVENT.replace('name:', 'missing:'),
                  GETEVENT.replace('virtio_input_multi_touch_1','x'*257),GETEVENT+GETEVENT,
                  GETEVENT.replace('  input props:','    ABS (0003): ABS_X\n  input props:'),
                  GETEVENT+'add device unknown: /dev/input/event5\n']
        for value in variants:
            with self.subTest(size=len(value)):
                with self.assertRaises(ValueError): p.getevent_inventory(value)

    def test_missing_device_and_too_many_reject(self):
        for value in ('permission denied\n',''.join(GETEVENT.replace('device 1:','device '+str(i)+':').replace('event4','event'+str(i)) for i in range(33))):
            with self.assertRaises(ValueError): p.getevent_inventory(value)

    def test_button_and_axis_near_names_do_not_match(self):
        d=p.getevent_inventory(GETEVENT.replace('BTN_TOUCH','BTN_TOUCH_NEAR').replace('ABS_MT_TRACKING_ID','ABS_MT_TRACKING_ID_NEAR'))['devices'][0]
        self.assertNotIn('BTN_TOUCH',d['buttons']); self.assertFalse(d['multitouchPositionAndTracking'])

    def test_dump_normal_failed_counter_is_conservatively_unknown(self):
        self.assertEqual(p.input_summary(DUMP+'failed: 0\n')['status'],'unknown')
        self.assertFalse(p.input_summary('name Input Reader State:\nInput Dispatcher State:\n')['readerSectionPresent'])

    def test_utf8_nul_and_long_line_rejected(self):
        for data in (b'\xff',b'a\x00b',b'x'*4097):
            with self.assertRaises((ValueError,UnicodeError)): p.text(data)


class ProcessBounds(unittest.TestCase):
    def run_child(self,code,seconds=2,cap=128):
        return p.bounded([sys.executable,'-c',code],seconds,cap)

    def test_exact_cap_accepted(self):
        r=self.run_child("import os; os.write(1,b'x'*128)")
        self.assertEqual(r['status'],'observed'); self.assertEqual(len(r['stdout']),128)

    def test_stdout_and_combined_stderr_overflow_bounded(self):
        for code in ("import os; os.write(1,b'x'*8192)","import os; os.write(1,b'x'*100); os.write(2,b'y'*100)"):
            r=self.run_child(code); self.assertEqual(r['status'],'output_limit')
            self.assertEqual(len(r['stdout'])+len(r['stderr']),128)

    def test_timeout_preserves_partial_output(self):
        r=self.run_child("import os,time; os.write(1,b'partial'); time.sleep(10)",seconds=.2)
        self.assertEqual(r['status'],'timeout'); self.assertEqual(r['stdout'],b'partial'); self.assertLess(r['elapsedMs'],3000)

    def test_nonzero_and_stderr_preserved(self):
        r=self.run_child("import os; os.write(2,b'failure'); raise SystemExit(7)")
        self.assertEqual(r['status'],'command_failed'); self.assertEqual(r['exitCode'],7); self.assertEqual(r['stderr'],b'failure')


class WorkflowContract(unittest.TestCase):
    def test_dispatch_only_single_job_and_fixed_artifact(self):
        w=(REPO/p.WORKFLOW).read_text()
        self.assertIn('on:\n  workflow_dispatch:\n',w); self.assertNotIn('  push:',w); self.assertNotIn('matrix:',w)
        self.assertIn('jobs:\n  preflight:\n',w)
        self.assertIn('play-virtual-touch-preflight-${{ github.sha }}-attempt${{ github.run_attempt }}',w)
        self.assertIn('virtual-touch-preflight.json',w); self.assertIn('virtual-touch-preflight/',w)
        # runner is unavailable in jobs.<job>.env; resolve RUNNER_TEMP in a step.
        self.assertNotIn('${{ runner.temp }}',w)
        self.assertIn('echo "ANDROID_AVD_HOME=$RUNNER_TEMP/virtual-touch-avd" >> "$GITHUB_ENV"',w)
        for value in ('system-images;android-35;google_apis_playstore;x86_64','--name play-virtual-touch-api35',
                      '-port 5554','-no-snapshot -wipe-data','-accel on','< /dev/null &'):
            self.assertIn(value,w)
        for forbidden in ('gradlew','pm install','adb install','event send','shell input','settings put','adb root','grpc','-PdevInstall','android-emulator-runner','keyevent'):
            self.assertNotIn(forbidden,w)

    def test_script_only_fixed_read_commands_and_cli(self):
        expected={('get-state',),('emu','avd','name'),('emu','event','types'),('emu','event','codes','EV_ABS'),
                  ('emu','event','codes','EV_KEY'),('shell','getevent','-lp'),('shell','dumpsys','input')}
        expected.update(('shell','getprop',key) for key in ('ro.build.version.sdk','ro.kernel.qemu','ro.hardware',
                        'ro.product.cpu.abi','sys.boot_completed','ro.build.fingerprint'))
        self.assertEqual(set(p.COMMANDS.values()),expected); self.assertEqual(len(p.COMMANDS),13)
        ast.parse((REPO/p.FILES[0]).read_text())


if __name__=='__main__': unittest.main()
