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
    'play-store-path': 'package:/product/priv-app/Phonesky/Phonesky.apk\n',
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
        self.binary=Path('sdk/emulator/emulator').resolve()
        self.binary.parent.mkdir(parents=True); self.binary.write_bytes(b'\x7fELFsynthetic-launcher')
        self.version=result('Android emulator version 36.2.10.0 (build_id 14182447) (CL:N/A)\n')
        self.env=dict(GITHUB_ACTIONS='true',RUNNER_OS='Linux',GITHUB_EVENT_NAME='workflow_dispatch',
                      GITHUB_REF='refs/heads/'+p.BRANCH,VIRTUAL_TOUCH_FRESH_AVD='true',GITHUB_SHA=HEAD,
                      GITHUB_RUN_ID='12345',GITHUB_RUN_ATTEMPT='1',ANDROID_AVD_HOME=str(Path('avds').resolve()),
                      ANDROID_HOME=str(Path('sdk').resolve()))
        self.calls=[]; self.overrides={}

    def execute(self,argv,seconds,cap):
        self.calls.append(list(argv))
        self.assertGreater(seconds,0); self.assertLessEqual(seconds,25)
        if argv==['git','rev-parse','HEAD']: return result(HEAD+'\n')
        if argv[:2]==['git','show']:
            self.assertTrue(argv[2].startswith(HEAD+':'))
            return result(self.sources[argv[2][41:]])
        if argv==[str(self.binary),'-no-window','-version']: return dict(self.version)
        self.assertEqual(argv[:3],['adb','-s','emulator-5554'])
        matches=[alias for alias,args in p.COMMANDS.items() if list(args)==argv[3:]]
        self.assertEqual(len(matches),1,'unexpected or mutating command')
        alias=matches[0]
        r=dict(self.overrides.get(alias,result(RESPONSES[alias])))
        r['capBytes']=cap
        self.assertLessEqual(len(r['stdout'])+len(r['stderr']),cap)
        return r

    def run_collect(self, *, admission_only=False):
        code=p.collect(self.env,self.execute,admission_only=admission_only)
        raw=(p.OUT/'admission-preboot.json' if admission_only else p.RECEIPT).read_bytes()
        self.assertLessEqual(len(raw),p.JSON_CAP)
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

    def test_config_failure_preserves_raw_allowlist_hash_and_host_version(self):
        data=CONFIG.replace('PlayStore.enabled = true','PlayStore.enabled = no').replace('tag.id = google_apis_playstore','tag.id = google_apis')+'secret.other = DO_NOT_SERIALIZE\n'
        self.config.write_text(data)
        code,r=self.run_collect(); self.assertEqual(code,1); self.assertEqual(r['errorCode'],'AvdImageMismatch')
        avd=r['avd']; self.assertEqual(avd['sha256'],p.digest(data.encode()))
        self.assertEqual(avd['rawValues']['PlayStore.enabled'],' no')
        self.assertEqual(avd['rawValues']['hw.device.manufacturer'],None)
        self.assertEqual(avd['checks'],{'tag.id':False,'abi.type':True,'image.sysdir.1':True})
        self.assertNotIn('DO_NOT_SERIALIZE',json.dumps(r)); self.assertNotIn('secret.other',json.dumps(r))
        self.assertEqual(r['hostEmulator']['status'],'observed'); self.assertFalse(any(c[0]=='adb' for c in self.calls))

    def test_known_compatibility_flag_preserved_without_forging_play_identity(self):
        for flag,enabled in [('no',False),('false',False),('yes',True),('true',True)]:
            with self.subTest(flag=flag):
                self.config.write_text(CONFIG.replace('true',flag))
                before=self.config.read_bytes()
                code,r=self.run_collect(); self.assertEqual(code,0)
                self.assertEqual(self.config.read_bytes(),before)
                self.assertEqual(r['avd']['rawValues']['PlayStore.enabled'],' '+flag)
                self.assertEqual(r['avd']['playStoreFlag'],{'known':True,'enabled':enabled,
                                 'requiredForImageIdentity':False,'role':'device_compatibility_metadata'})
                self.assertEqual(set(r['avd']['checks']),{'tag.id','abi.type','image.sysdir.1'})
                self.assertEqual(r['playStorePackage']['verificationSource'],'adb_pm_path')
                self.assertFalse(r['playStorePackage']['apkContentsVerified'])

    def test_unknown_or_missing_compatibility_flag_rejected(self):
        for flag in ('TRUE','1','', 'unknown'):
            with self.subTest(flag=flag):
                self.config.write_text(CONFIG.replace('true',flag))
                code,r=self.run_collect(); self.assertEqual(code,1)
                self.assertFalse(r['avd']['playStoreFlag']['known'])
                self.assertIsNone(r['avd']['playStoreFlag']['enabled'])
        self.config.write_text(CONFIG.replace('PlayStore.enabled = true\n',''))
        code,r=self.run_collect(); self.assertEqual(code,1)
        self.assertIsNone(r['avd']['rawValues']['PlayStore.enabled'])

    def test_config_duplicate_and_invalid_encoding_preserve_hash_not_complete(self):
        for data in (CONFIG.encode()+b'tag.id=other\n',b'\xff'):
            with self.subTest(data=data[:20]):
                self.config.write_bytes(data)
                code,r=self.run_collect(); self.assertEqual(code,1)
                self.assertEqual(r['avd']['sha256'],p.digest(data)); self.assertEqual(r['avd']['status'],'malformed')
                self.assertIsNone(r['avd']['checks'])

    def test_config_file_and_value_caps_never_publish_unbounded_value(self):
        for data in (b'x'*(p.CONFIG_CAP+1),b'tag.id='+b'x'*(p.CONFIG_VALUE_CAP+1)):
            with self.subTest(size=len(data)):
                self.config.write_bytes(data)
                code,r=self.run_collect(); self.assertEqual(code,1); self.assertTrue(r['avd']['truncated'])
                self.assertIsNone(r['avd']['rawValues']['tag.id']); self.assertIsNone(r['avd']['checks'])
                self.assertNotIn('x'*1100,json.dumps(r))

    def test_sdk_launcher_digest_and_version_are_scoped_not_source_proof(self):
        code,r=self.run_collect(); self.assertEqual(code,0)
        sdk=r['hostEmulator']
        self.assertEqual(sdk['binary'],{'sdkRelativePath':'emulator/emulator','bytes':len(self.binary.read_bytes()),'sha256':p.digest(self.binary.read_bytes())})
        self.assertEqual((sdk['version'],sdk['buildId']),('36.2.10.0','14182447'))
        self.assertEqual(sdk['binaryHashScope'],'sdk_launcher_only'); self.assertIs(sdk['sourceRevisionVerified'],False)
        self.assertEqual(sdk['versionArguments'],['-no-window','-version'])
        self.assertEqual(self.calls.count([str(self.binary),'-no-window','-version']),1)
        self.assertNotIn([str(self.binary),'-version'],self.calls)

    def test_sdk_version_missing_duplicate_failed_timeout_or_capped_reject(self):
        original=self.version
        values=[result('unknown'),result(original['stdout']*2),result('Android emulator version 1.0 (build_id '+'1'*33+')\n'),
                result(original['stdout'],status='command_failed',code=1),
                result(original['stdout'],status='timeout'),result(original['stdout'],status='output_limit')]
        for value in values:
            with self.subTest(status=value['status']):
                self.calls.clear(); self.version=value
                code,r=self.run_collect(); self.assertEqual(code,1)
                self.assertNotEqual(r['hostEmulator']['status'],'observed'); self.assertFalse(any(c[0]=='adb' for c in self.calls))

    def test_sdk_version_stderr_supported(self):
        self.version=result(stderr=self.version['stdout'])
        code,r=self.run_collect(); self.assertEqual(code,0); self.assertEqual(r['hostEmulator']['version'],'36.2.10.0')

    def test_sdk_binary_missing_empty_nonelf_size_limit_rejected_without_execute(self):
        for data in (b'',b'not executable',b'\x7fELF' + b'x'*50):
            with self.subTest(data=data[:8]),patch.object(p,'EMULATOR_BINARY_CAP',32):
                self.calls.clear(); self.binary.write_bytes(data)
                code,r=self.run_collect(); self.assertEqual(code,1)
                self.assertFalse(any(c[0] in ('adb',str(self.binary)) for c in self.calls))
        self.binary.unlink(); self.calls.clear()
        code,r=self.run_collect(); self.assertEqual(code,1); self.assertNotEqual(r['hostEmulator']['status'],'observed')

    def test_sdk_binary_escape_rejected(self):
        other=Path('outside-sdk').resolve(); other.write_bytes(self.binary.read_bytes())
        self.binary.unlink(); self.binary.symlink_to(other)
        code,r=self.run_collect(); self.assertEqual(code,1); self.assertEqual(r['errorCode'],'EmulatorPathOutsideSdk')
        self.assertFalse(any(c[0]==str(other) for c in self.calls))

    def test_sdk_fifo_rejected_without_blocking_open(self):
        self.binary.unlink(); os.mkfifo(self.binary)
        code,r=self.run_collect(); self.assertEqual(code,1); self.assertEqual(r['errorCode'],'EmulatorBinaryLimit')
        self.assertFalse(any(c[0] in ('adb',str(self.binary)) for c in self.calls))

    def test_sdk_binary_changed_during_version_rejected(self):
        original=self.execute
        def changed(argv,seconds,cap):
            r=original(argv,seconds,cap)
            if argv==[str(self.binary),'-no-window','-version']: self.binary.write_bytes(b'\x7fELFchanged')
            return r
        with patch.object(self,'execute',changed): code,r=self.run_collect()
        self.assertEqual(code,1); self.assertEqual(r['errorCode'],'EmulatorBinaryChanged')

    def test_nonadb_source_or_version_strings_are_not_device_diagnostics(self):
        # The actual source includes both diagnostic patterns; it must not be scanned.
        self.version=result(self.version['stdout']+b'permission denied; device offline\n')
        code,r=self.run_collect(); self.assertEqual(code,0)
        for name,meta in r['commands'].items():
            if name=='checkout' or name.startswith('source-') or name=='emulator-version':
                self.assertEqual(meta['diagnosticScope'],'not_applicable')
                self.assertNotIn('permissionDenied',meta); self.assertNotIn('deviceUnavailable',meta)
        self.assertEqual(r['commands']['state']['diagnosticScope'],'adb')

    def test_preboot_admission_ready_has_no_adb_or_inventory_claim(self):
        code,r=self.run_collect(admission_only=True); self.assertEqual(code,0)
        self.assertEqual(r['status'],'admission_ready'); self.assertFalse(r['inventoryComplete'])
        self.assertTrue(r['admissionOnly']); self.assertFalse(p.RECEIPT.exists())
        self.assertFalse(any(c[0]=='adb' for c in self.calls)); self.assertNotIn('inventory',r)

    def test_preboot_mismatch_saves_failure_metadata_without_adb(self):
        self.config.write_text(CONFIG.replace('tag.id = google_apis_playstore','tag.id = google_apis'))
        code,r=self.run_collect(admission_only=True); self.assertEqual(code,1)
        self.assertEqual(r['status'],'admission_failed'); self.assertEqual(r['errorCode'],'AvdImageMismatch')
        self.assertEqual(r['hostEmulator']['status'],'observed'); self.assertFalse(any(c[0]=='adb' for c in self.calls))
        self.assertEqual(r['avd']['rawValues']['tag.id'],' google_apis')

    def test_two_phases_preserve_independent_raw_and_receipt_hashes(self):
        self.version['stderr']=b'INFO time=100 preboot\n'
        code,preboot=self.run_collect(admission_only=True); self.assertEqual(code,0)
        json_before=(p.OUT/'admission-preboot.json').read_bytes()
        saved={item['file']:Path(item['file']).read_bytes()
               for command in preboot['commands'].values() for item in (command['stdout'],command['stderr'])}
        self.version['stderr']=b'INFO time=200 after-boot\n'
        code,full=self.run_collect(); self.assertEqual(code,0)
        self.assertEqual((p.OUT/'admission-preboot.json').read_bytes(),json_before)
        for file,data in saved.items(): self.assertEqual(Path(file).read_bytes(),data)
        pre_paths=set(saved)
        full_paths={item['file'] for command in full['commands'].values() for item in (command['stdout'],command['stderr'])}
        self.assertTrue(pre_paths.isdisjoint(full_paths))
        for receipt,parent in ((preboot,p.OUT/'admission-preboot'),(full,p.OUT)):
            for command in receipt['commands'].values():
                for stream in ('stdout','stderr'):
                    item=command[stream]; path=Path(item['file']); data=path.read_bytes()
                    self.assertEqual(path.parent,parent)
                    self.assertEqual((len(data),p.digest(data)),(item['bytes'],item['sha256']))
        self.assertNotEqual(preboot['commands']['emulator-version']['stderr']['sha256'],
                            full['commands']['emulator-version']['stderr']['sha256'])

    def test_config_mismatch_duplicate_or_oversize_rejected(self):
        for value in [CONFIG.replace('android-35','android-36'),CONFIG.replace('google_apis_playstore','google_apis'),
                      CONFIG.replace('PlayStore.enabled = true','PlayStore.enabled = unknown'),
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

    def test_missing_malformed_or_unavailable_play_package_rejects_inventory(self):
        cases=[result(''),result('package:/product/priv-app/Phonesky/Phonesky.apk\nunknown\n'),
               result(RESPONSES['play-store-path']*2),result('package:/product/../private.apk\n'),
               result('package:/unapproved/Phonesky.apk\n'),result('package:/product/Phonesky.apk\n',stderr='Permission denied'),
               result(status='timeout',code=1),result(status='command_failed',code=1)]
        for response in cases:
            with self.subTest(status=response['status'],stdout=response['stdout'][:32]):
                self.calls.clear(); self.overrides['play-store-path']=response
                code,r=self.run_collect(); self.assertEqual(code,1)
                self.assertNotIn('playStorePackage',r); self.assertNotIn('inventory',r)
                self.assertFalse(any('event' in call or 'getevent' in call for call in self.calls))

    def test_false_compatibility_flag_does_not_bypass_image_context_or_package_gate(self):
        self.config.write_text(CONFIG.replace('true','no'))
        for alias,value in [('fingerprint','wrong-image'),('play-store-path','')]:
            with self.subTest(alias=alias):
                self.overrides={alias:result(value)}
                code,r=self.run_collect(); self.assertEqual(code,1)
                self.assertEqual(r['avd']['playStoreFlag']['enabled'],False)
                self.assertFalse(r['inventoryComplete'])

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

    def test_dump_old_and_observed_counted_headings(self):
        headings=['Input Reader State:']+[
            f'Input Reader State (Nums of device: {count}):' for count in (0,1,14,999)]
        for heading in headings:
            with self.subTest(heading=heading):
                summary=p.input_summary(DUMP.replace('Input Reader State:', '\t'+heading+'  '))
                self.assertEqual(summary['status'],'observed')
                self.assertTrue(summary['readerSectionPresent'])
                self.assertTrue(summary['dispatcherSectionPresent'])
                self.assertTrue(summary['eventHubSectionPresent'])
                self.assertFalse(summary['mappingVerified'])

    def test_dump_counted_heading_near_names_and_unbounded_counts_reject(self):
        observed='Input Reader State (Nums of device: 14):'
        headings=[observed.replace('14',count) for count in
                  ('-1','+14','014','1.4','1000','9'*200,'\u0661\u0664','','unknown')]
        headings += ['prefix '+observed,observed+' suffix',observed[:-1],
                     observed.replace('Nums','Num'),observed.replace('device:','devices:'),
                     observed.replace('Reader','reader'),observed.replace('):',':'),
                     observed.replace('device: ','device:\n'),
                     observed.replace(' State ', ' State\n')]
        for heading in headings:
            with self.subTest(heading=heading):
                summary=p.input_summary(DUMP.replace('Input Reader State:',heading))
                self.assertFalse(summary['readerSectionPresent'])
                self.assertEqual(summary['status'],'unknown')
                self.assertFalse(summary['mappingVerified'])

    def test_dump_counted_heading_does_not_override_missing_dispatcher_or_warning(self):
        observed=DUMP.replace('Input Reader State:','Input Reader State (Nums of device: 14):')
        for value in (observed.replace('Input Dispatcher State:','unknown section:'),observed+'failed: 0\n'):
            summary=p.input_summary(value)
            self.assertTrue(summary['readerSectionPresent'])
            self.assertEqual(summary['status'],'unknown')
            self.assertFalse(summary['mappingVerified'])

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
    def test_preboot_gate_precedes_launch_and_uses_same_sdk_launcher(self):
        w=(REPO/p.WORKFLOW).read_text()
        create=w.index("printf 'no\\n' | avdmanager create avd")
        gate=w.index('run: python3 -B .github/scripts/play-virtual-touch-preflight.py --admission-only')
        boot=w.index('nohup "$ANDROID_HOME/emulator/emulator"')
        inventory=w.index('      - name: Read inventory;')
        self.assertLess(create,gate); self.assertLess(gate,boot); self.assertLess(boot,inventory)
        self.assertNotIn('continue-on-error',w)
        self.assertNotIn('if: always()',w[gate:inventory])
        self.assertIn("steps.avd.outcome == 'failure'",w)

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
                  ('emu','event','codes','EV_KEY'),('shell','getevent','-lp'),('shell','dumpsys','input'),('shell','pm','path','com.android.vending')}
        expected.update(('shell','getprop',key) for key in ('ro.build.version.sdk','ro.kernel.qemu','ro.hardware',
                        'ro.product.cpu.abi','sys.boot_completed','ro.build.fingerprint'))
        self.assertEqual(set(p.COMMANDS.values()),expected); self.assertEqual(len(p.COMMANDS),14)
        ast.parse((REPO/p.FILES[0]).read_text())


if __name__=='__main__': unittest.main()
