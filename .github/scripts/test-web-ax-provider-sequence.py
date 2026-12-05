#!/usr/bin/env python3
"""Offline protocol controls only: no adb, network, APK download, or Gradle."""
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import sys
import unittest
from unittest.mock import patch
import zipfile

HERE = Path(__file__).resolve().parent
BASELINE = None
if '--baseline-dir' in sys.argv:
    index = sys.argv.index('--baseline-dir')
    BASELINE = Path(sys.argv[index + 1])
    del sys.argv[index:index + 2]


def load(name):
    spec = importlib.util.spec_from_file_location(name, HERE/(name+'.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


a = load('web-ax-provider-sequence-results')
io = load('web-ax-provider-sequence-io')
r = load('web-ax-provider-sequence')
SERVICE = {'requiredComponent':a.COMPONENT, 'automationFlags':1,'managerEnabled':True,
           'enabledServicesVisibleToApp':[], 'keyboardEnvironment':{'api':35,'hardware':'ranchu','keyboard':2,
           'keyboardHidden':1,'hardKeyboardHidden':1,'showImeWithHardKeyboard':'1','defaultInputMethod':'com.android.inputmethod.latin/.LatinIME'}}
VISIBLE = {'id':a.COMPONENT,'eventTypes':-1,'feedbackType':1,'flags':66,'capabilities':1}


def block(fields, code):
    return ''.join('INSTRUMENTATION_STATUS: '+k+'='+str(v)+'\n' for k,v in fields.items())+'INSTRUMENTATION_STATUS_CODE: '+str(code)+'\n'


def phase(name):
    data = copy.deepcopy(SERVICE)
    data['phase'] = name
    if name not in ('before','restored'):
        data['enabledServicesVisibleToApp'] = [copy.deepcopy(VISIBLE)]
    return block({'real_service_configuration':json.dumps(data,separators=(',',':'))},2)


def raw_for(item, failed=None):
    prefix = {'BotWebRealServiceProductDeviceTest':'product','BotWebRealServiceVanillaDeviceTest':'vanilla',
              'BotWebAssistSnapshotDeviceTest':'assist-positive-control'}.get(item['className'])
    result = phase('before')+phase('before-WebView') if prefix else ''
    cls = 'com.wangzan101.mika.woowbot.'+item['className']
    for method in item['methods']:
        fields = {'class':cls,'test':method,'numtests':len(item['methods'])}
        result += block(fields,1)
        if prefix:
            result += phase(prefix+'-before-method')
            if prefix != 'assist-positive-control':
                result += phase(prefix+'-ready')
            if prefix == 'vanilla':
                result += block({'vanilla_destroy_acknowledged':'true'},2)
            result += phase(prefix+'-after-method')
        if method == failed:
            fields['stack'] = f'java.lang.AssertionError: synthetic field missing\n\tat {cls}.{method}({item["className"]}.kt:12)'
        result += block(fields,-2 if method == failed else 0)
    if prefix:
        result += phase('after-test-before-restore')+phase('restored')
    return result+'INSTRUMENTATION_RESULT: stream=\n'+('FAILURES!!!\n' if failed else 'OK\n')+'INSTRUMENTATION_CODE: -1\n'


def bundle(root, arm, fail=False):
    receipt = {'schema':1,'workflowSource':'a'*40,'apkSource':a.SOURCE,'arm':arm,'runId':1,'runAttempt':1,
               'jobId':2 if arm == 'stock124' else 3,
               'manifestSHA256':io.digest(HERE/'web-ax-provider-sequence-order.json'),
               'classOrder':[x['className'] for x in a.MANIFEST['classes']], 'classes':{},'runnerErrors':[],
               'priorSettingsCaptured':True,'cleanup':{'verified':True,'processesStopped':True,'errors':[],
               'settingsRestored':{k:{'attempted':True,'verified':True} for k in io.SETTINGS}},
               'settingsUnchanged':True,'settingsBefore':{k:('com.android.inputmethod.latin/.LatinIME' if k=='secure/default_input_method' else '1') for k in a.SETTING_KEYS},
               'settingsAfter':{k:('com.android.inputmethod.latin/.LatinIME' if k=='secure/default_input_method' else '1') for k in a.SETTING_KEYS},
               'environment':{'sdk':'35','qemu':'1','hardware':'ranchu','fingerprint':'synthetic','providerVersion':a.VERSIONS[arm]},
               'providerAfter':a.VERSIONS[arm],'reboot':{'before':'a'*36,'after':'b'*36,'verified':True},
               'acquisition':{'verified':True,'build':a.MANIFEST['build'],'apks':{
                   p:{'bytes':100,'sha256':'c'*64,'certificate':'d'*64,'file':p+'.apk'} for p in (a.PACKAGE,a.PACKAGE+'.test')}},
               'providerPackaging':{'payloadUnchanged':True,'originalSha256':io.APK_SHA,
                                    'publicAospTestCertificate':io.AOSP_CERT,'payloadEntriesCompared':647}}
    for item in a.MANIFEST['classes']:
        raw = raw_for(item,item['methods'][0] if fail and item['className']=='BotWebRealServiceProductDeviceTest' else None)
        (root/item['rawFile']).write_text(raw)
        receipt['classes'][item['className']] = {'exitCode':0,'timedOut':False,'truncated':False,'rawSHA256':hashlib.sha256(raw.encode()).hexdigest()}
    (root/'receipt.json').write_text(json.dumps(receipt))
    (root/'acquisition.json').write_text(json.dumps(receipt['acquisition']))
    (root/'fixed-build.json').write_text(json.dumps(build_provenance()))
    (root/'job.json').write_text(json.dumps({'id':receipt['jobId'],'head_sha':receipt['workflowSource'],
        'run_id':receipt['runId'],'run_attempt':receipt['runAttempt'],'name':'provider-sequence-'+arm}))
    return receipt


def build_provenance():
    pin=a.MANIFEST['build'];stamp='2026-12-05T01:00:00Z'
    return {'run':{'id':pin['run'],'head_sha':a.SOURCE,'run_attempt':1,'status':'completed','path':'.github/workflows/direct-web-share-focus.yml','head_branch':'codex/android-share-focus-integration-1203'},
        'build':{'id':pin['job'],'run_id':pin['run'],'run_attempt':1,'head_sha':a.SOURCE,'name':'build','status':'completed','conclusion':'success','started_at':stamp,'completed_at':stamp},
        'artifact':{'id':pin['artifact'],'size_in_bytes':pin['bytes'],'digest':pin['digest'],'expired':False,'name':'web-share-focus-apks-'+a.SOURCE,'workflow_run':{'id':pin['run'],'head_sha':a.SOURCE},'created_at':stamp,'updated_at':stamp}}


class Protocol(unittest.TestCase):
    def setUp(self):
        self.item = a.MANIFEST['classes'][3]
        self.raw = raw_for(self.item)

    def test_manifest_source_and_exact48(self):
        self.assertEqual(48,sum(len(x['methods']) for x in a.MANIFEST['classes']))
        self.assertEqual(7,len(a.MANIFEST['classes']))
        cases=json.loads((HERE/'web-share-focus-cases.json').read_text())
        self.assertEqual(list(cases),[x['className'] for x in a.MANIFEST['classes']])
        for x in a.MANIFEST['classes']:
            self.assertEqual(set(cases[x['className']]),set(x['methods']))
            self.assertEqual(x['sourceSHA256'],io.digest(HERE.parent.parent/x['sourceFile']))
        for path,pin in a.MANIFEST['sourceFiles'].items():
            self.assertEqual(pin,io.digest(HERE.parent.parent/path))

    def test_all_class_positive(self):
        for item in a.MANIFEST['classes']:
            with self.subTest(name=item['className']):
                self.assertTrue(a.audit_class(raw_for(item),item)['allPassed'])

    def test_failed_method_stays_failed_but_complete(self):
        item = self.item
        result=a.audit_class(raw_for(item,item['methods'][0]),item)
        self.assertTrue(result['complete'],result['errors'])
        self.assertFalse(result['allPassed'])
        self.assertEqual(1,list(result['observed'].values()).count('failed'))

    def test_malformed_method_framing(self):
        method=self.item['methods'][0]
        mutations={
            'missing':self.raw.replace('test='+method,'test=absent'),
            'wrongclass':self.raw.replace('BotWebRealServiceProductDeviceTest','OtherDeviceTest'),
            'duplicate_start':self.raw.replace('INSTRUMENTATION_STATUS_CODE: 1','INSTRUMENTATION_STATUS_CODE: 1\n'+block({'class':'com.wangzan101.mika.woowbot.'+self.item['className'],'test':method,'numtests':19},1),1),
            'missing_terminal':self.raw.replace('INSTRUMENTATION_CODE: -1',''),
            'duplicate_terminal':self.raw+'INSTRUMENTATION_CODE: -1\n',
            'skipped':self.raw.replace('INSTRUMENTATION_STATUS_CODE: 0','INSTRUMENTATION_STATUS_CODE: -3',1),
            'after_terminal':self.raw+block({'probe':'{}'},2),
            'wrongcode':self.raw.replace(phase('product-ready'),phase('product-ready').replace('STATUS_CODE: 2','STATUS_CODE: 0'),1),
            'before_start':block({'probe':'{}'},2)+self.raw,
            'duplicate_json':self.raw.replace('"phase":"product-ready"','"phase":"product-ready","phase":"product-ready"',1),
            'malformed_json':self.raw.replace('"phase":"product-ready"','"phase":',1),
            'unfinished':self.raw.replace('INSTRUMENTATION_CODE: -1','INSTRUMENTATION_STATUS: probe={}'),
            'mutation':self.raw.replace(phase('product-ready'),phase('product-ready')+block({'failed_editable_dom_child_probe':'{}'},2),1),
        }
        for name,raw in mutations.items():
            with self.subTest(name=name):self.assertFalse(a.audit_class(raw,self.item)['complete'])

    def test_same_set_reordered_rejected(self):
        changed=copy.deepcopy(self.item)
        changed['methods'][:2]=reversed(changed['methods'][:2])
        self.assertFalse(a.audit_class(raw_for(changed),self.item)['complete'])

    def test_service_visibility_and_cleanup(self):
        bads=[self.raw.replace(phase('product-after-method'),'',1),
              self.raw.replace(phase('restored'),'',1),
              self.raw.replace('"automationFlags":1','"automationFlags":true',1),
              self.raw.replace('"capabilities":1','"capabilities":0',1),
              self.raw.replace('"eventTypes":-1','"eventTypes":0',1),
              self.raw.replace('"managerEnabled":true','"managerEnabled":false',2),
              self.raw.replace('"showImeWithHardKeyboard":"1"','"showImeWithHardKeyboard":"0"',1),
              self.raw.replace(phase('restored'),phase('restored').replace('"managerEnabled":true','"managerEnabled":false'))]
        for raw in bads:self.assertFalse(a.audit_class(raw,self.item)['complete'])
        # A complete terminal stream can still represent cleanup failure; never eligible.
        raw=raw_for(self.item,self.item['methods'][0]).replace('.'+self.item['methods'][0]+'(','.afterMethod(')
        self.assertFalse(a.audit_class(raw,self.item)['complete'])

    def test_vanilla_ack_required(self):
        item=a.MANIFEST['classes'][4]
        raw=raw_for(item).replace(block({'vanilla_destroy_acknowledged':'true'},2),'',1)
        self.assertFalse(a.audit_class(raw,item)['complete'])

    def test_class_lifetime_not_per_method(self):
        for item in a.MANIFEST['classes']:
            command=r.invocation('test/runner',item)
            self.assertEqual(command.count('class'),1)
            self.assertNotIn('#',' '.join(command))
            self.assertNotIn('enableFailedEditableDomChildProbe',command)
            self.assertIn('preserving',command)

    def test_compare_full_negative_is_eligible(self):
        with tempfile.TemporaryDirectory() as tmp:
            l=Path(tmp)/'stock'; rr=Path(tmp)/'snapshot';l.mkdir();rr.mkdir()
            bundle(l,'stock124',True);bundle(rr,'snapshot161')
            result=a.compare_receipts(l,rr)
            self.assertTrue(result['comparisonEligible'],result['errors'])
            self.assertEqual(1,result['arms']['stock124']['failed'])
            self.assertFalse(result['arms']['stock124']['allPassed'])

    def test_receipt_mutations(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);original=bundle(root,'stock124')
            def change(path,value):
                data=copy.deepcopy(original);target=data
                for key in path[:-1]:target=target[key]
                target[path[-1]]=value
                return data
            changes=[(('arm',),'unknown'),(('apkSource',),'a'*40),(('manifestSHA256',),'a'*64),
                     (('classOrder',),list(reversed(original['classOrder']))),
                     (('schema',),True),(('cleanup','verified'),False),(('cleanup','processesStopped'),False),
                     (('cleanup','settingsRestored','accessibility_enabled','verified'),1),
                     (('cleanup','errors'),[{}]),(('settingsUnchanged',),False),
                     (('settingsAfter',),{}),(('providerAfter',),'other'),(('runnerErrors',),[{}]),
                     (('reboot','verified'),False),(('acquisition','verified'),False),
                     (('classes',),{}), (('classes',self.item['className'],'timedOut'),True),
                     (('classes',self.item['className'],'rawSHA256'),'f'*64)]
            for path,value in changes:
                with self.subTest(path=path):self.assertFalse(a.audit_directory(root,change(path,value))['comparisonEligible'])

    def test_cross_arm_mismatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            l=Path(tmp)/'stock';rr=Path(tmp)/'snapshot';l.mkdir();rr.mkdir()
            bundle(l,'stock124');original=bundle(rr,'snapshot161')
            for key,value in [('workflowSource','b'*40),('runAttempt',2),('runId',2),('jobId',2)]:
                data=copy.deepcopy(original);data[key]=value;(rr/'receipt.json').write_text(json.dumps(data))
                self.assertFalse(a.compare_receipts(l,rr)['comparisonEligible'])

    def test_zip_pin_before_extract(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);p=root/'app.zip'
            with zipfile.ZipFile(p,'w') as z:
                z.writestr('dir/app-debug.apk',b'app');z.writestr('dir/app-androidTest.apk',b'test')
            pin={'bytes':p.stat().st_size,'digest':'sha256:'+io.digest(p)}
            self.assertEqual(2,len(io.extract_apks(p,root/'out',pin)))
            pin['digest']='sha256:'+'0'*64
            with self.assertRaises(ValueError):io.extract_apks(p,root/'bad',pin)
            self.assertFalse((root/'bad').exists())

    def test_payload_only_signature_may_differ(self):
        with tempfile.TemporaryDirectory() as tmp:
            paths=[Path(tmp)/str(i) for i in range(3)]
            for i,p in enumerate(paths):
                with zipfile.ZipFile(p,'w') as z:
                    z.writestr('classes.dex',b'fixed');z.writestr('META-INF/SIGN.RSA',str(i))
                    z.writestr('META-INF/services/entry',b'changed' if i==2 else b'fixed')
            self.assertEqual(io.payload(paths[0]),io.payload(paths[1]))
            self.assertNotEqual(io.payload(paths[0]),io.payload(paths[2]))

    def test_process_absence_strict(self):
        dump=io.PROCESS_HEADER+'\n  mForceBackgroundCheck=false\n'
        dumps={p:dump for p in (io.PACKAGE,io.PACKAGE+'.test')}
        self.assertTrue(io.stopped('NAME\ninit\nsystem_server\n',dumps))
        self.assertFalse(io.stopped('NAME\ninit\n'+io.PACKAGE+':reader\n',dumps))
        for wrong in ('','Unknown command: instrumentation',dump.replace('mForceBackgroundCheck=false','')):
            with self.assertRaises(ValueError):io.stopped('NAME\ninit\n',{p:wrong for p in dumps})
        self.assertFalse(io.stopped('NAME\ninit\n',{p:dump.replace('  mForce','  Active instrumentation:\n  mForce') for p in dumps}))

    def test_failed_stop_never_restores(self):
        commands=[]
        def failed(*args,**kwargs):
            commands.append(args)
            raise subprocess.CalledProcessError(1,args)
        result=io.cleanup(failed,dict.fromkeys(io.SETTINGS,'0'))
        self.assertFalse(result['verified']);self.assertFalse(result['processesStopped'])
        self.assertFalse(any('settings' in command for command in commands))

    @unittest.skipUnless(BASELINE is not None, 'Optional saved original raw replay; never downloads artifacts')
    def test_original63fd_seven_raw_classes(self):
        totals={'passed':0,'failed':0}
        for item in a.MANIFEST['classes']:
            path=BASELINE/item['rawFile']
            self.assertEqual(item['rawSHA256'],io.digest(path))
            result=a.audit_class(path.read_text(),item)
            self.assertTrue(result['complete'],result['errors'])
            for state in result['observed'].values():totals[state]+=1
        self.assertEqual({'passed':44,'failed':4},totals)

    def test_provenance_files_required_and_bound(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);receipt=bundle(root,'stock124')
            self.assertTrue(a.audit_directory(root,receipt)['comparisonEligible'])
            for filename in ('job.json','fixed-build.json','acquisition.json'):
                path=root/filename;original=path.read_text();path.unlink()
                self.assertFalse(a.audit_directory(root,receipt)['comparisonEligible'])
                path.write_text(original)
            job=json.loads((root/'job.json').read_text());job['run_attempt']=2
            (root/'job.json').write_text(json.dumps(job))
            self.assertFalse(a.audit_directory(root,receipt)['comparisonEligible'])

    def test_cleanup_independent_restore_and_readback(self):
        commands=[]
        def fake(*args,**kwargs):
            commands.append(args)
            if 'stdout' in kwargs:
                text=''
                if 'ps' in args:text='NAME\ninit\nsystem_server\n'
                if 'dumpsys' in args:text=io.PROCESS_HEADER+'\n mForceBackgroundCheck=false\n'
                kwargs['stdout'].write(text.encode())
                return subprocess.CompletedProcess(args,0)
            if len(args)==2 and 'settings put secure enabled_accessibility_services' in args[1]:
                raise subprocess.CalledProcessError(1,args)
            return subprocess.CompletedProcess(args,0,stdout='0\n')
        result=io.cleanup(fake,dict.fromkeys(io.SETTINGS,'0'))
        self.assertTrue(result['processesStopped'])
        self.assertFalse(result['verified'])
        self.assertTrue(all(v['attempted'] and v['verified'] for v in result['settingsRestored'].values()))
        self.assertTrue(any(len(c)==2 and 'settings put secure accessibility_enabled' in c[1] for c in commands))

    def test_raw_bytes_and_missing_raw_fail_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);receipt=bundle(root,'stock124')
            path=root/self.item['rawFile']
            path.write_text(path.read_text()+'trailing tamper')
            self.assertFalse(a.audit_directory(root,receipt)['comparisonEligible'])
            path.unlink()
            self.assertFalse(a.audit_directory(root,receipt)['comparisonEligible'])

    def test_provider_payload_receipt_is_mandatory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);receipt=bundle(root,'snapshot161')
            for key,value in [('payloadUnchanged',False),('originalSha256','a'*64),('publicAospTestCertificate','a'*64),('payloadEntriesCompared',True)]:
                changed=copy.deepcopy(receipt);changed['providerPackaging'][key]=value
                self.assertFalse(a.audit_directory(root,changed)['comparisonEligible'])

    def test_binary_download_allows_escape_sequences_only_to_file(self):
        import ast
        tree=ast.parse((HERE/'web-ax-provider-sequence-io.py').read_text())
        calls=[n for n in ast.walk(tree) if isinstance(n,ast.Call) and isinstance(n.func,ast.Attribute) and n.func.attr=='run'
               and n.args and isinstance(n.args[0],ast.List) and any(isinstance(x,ast.Constant) and x.value=='--allow-escape-sequences' for x in n.args[0].elts)]
        self.assertEqual(1,len(calls))
        self.assertEqual({k.arg for k in calls[0].keywords},{'stdout','stderr','timeout'})

    def test_stock_copy_complete_empty_truncated_and_offline(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);fixture=root/'fixture.apk'
            with zipfile.ZipFile(fixture,'w') as z:
                z.writestr('AndroidManifest.xml',b'synthetic-manifest')
                z.writestr('classes.dex',b'synthetic-bytecode')
            data=fixture.read_bytes()
            for kind,body in [('complete',data),('empty',b''),('truncated',data[:-22]),('offline',data[:12])]:
                with self.subTest(kind=kind):
                    calls=[];entry={};out=root/(kind+'.apk')
                    def fake(*args,**kwargs):
                        calls.append(args);kwargs['stdout'].write(body);kwargs['stdout'].flush()
                        if kind=='offline':
                            kwargs['stderr'].write(b'adb: device offline\n')
                            raise subprocess.CalledProcessError(1,args)
                        return subprocess.CompletedProcess(args,0)
                    if kind=='complete':
                        io.copy_stock(fake,'/product/app/webview/webview.apk',out,len(data),entry)
                        proof={};io.stock_integrity(out,len(data),proof)
                        self.assertTrue(proof['sizeMatches'] and proof['zipEndPresent'])
                    else:
                        with self.assertRaises((ValueError,subprocess.CalledProcessError)):
                            io.copy_stock(fake,'/product/app/webview/webview.apk',out,len(data),entry)
                    self.assertEqual(1,len(calls))
                    self.assertEqual(('exec-out','cat','/product/app/webview/webview.apk'),calls[0])
                    self.assertEqual(len(body),entry['bytes'])
                    self.assertEqual(hashlib.sha256(body).hexdigest(),entry['sha256'])
                    self.assertEqual(kind=='offline',entry['stderrDeviceOffline'])

    def test_stock_integrity_cannot_accept_equal_sized_non_zip(self):
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/'stock.apk';path.write_bytes(b'x'*200)
            proof={}
            with self.assertRaises(ValueError):io.stock_integrity(path,200,proof)
            self.assertTrue(proof['sizeMatches']);self.assertFalse(proof['zipEndPresent'])
            self.assertEqual(hashlib.sha256(b'x'*200).hexdigest(),proof['sha256'])

    def test_truncated_stock_never_reaches_sign_or_install(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);provider=root/'SystemWebView.apk';provider.write_bytes(b'fixed-upstream')
            calls=[]
            def fake(*args,**kwargs):
                calls.append(args)
                if args[:3]==('shell','pm','path'):
                    return subprocess.CompletedProcess(args,0,stdout='package:/product/app/webview/webview.apk\n')
                if args[:2]==('shell','stat'):
                    return subprocess.CompletedProcess(args,0,stdout='100\n')
                if args[:2]==('exec-out','cat'):
                    kwargs['stdout'].write(b'truncated');kwargs['stdout'].flush()
                    return subprocess.CompletedProcess(args,0)
                raise AssertionError('Unexpected action after incomplete copy')
            with patch.dict('os.environ',{'ANDROID_HOME':'/synthetic-sdk'}), patch.object(io,'APK_SIZE',provider.stat().st_size), patch.object(io,'APK_SHA',io.digest(provider)), patch.object(io,'verify_certificate') as verify:
                with self.assertRaises(ValueError):io.install_provider(fake,root)
                self.assertEqual(1,verify.call_count)  # Upstream only. No stock/sign/install acceptance.
            proof=json.loads((root/'provider-install-diagnostic.json').read_text())
            self.assertEqual('failed',proof['status']);self.assertEqual('stock-copy',proof['phase'])
            self.assertEqual(0,proof['actionRetries'])
            self.assertLess((root/'provider-install-diagnostic.json').stat().st_size,io.PROVIDER_DIAGNOSTIC_CAP)
            self.assertEqual(1,sum(c[:2]==('exec-out','cat') for c in calls))
            self.assertFalse(any(c[0]=='install' for c in calls))

    def test_provider_certificate_failure_records_subphase_without_message(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);trace=io.ProviderSetupTrace(root)
            result=subprocess.CompletedProcess([],1,stdout='',stderr='Malformed APK: ZIP End of Central Directory record not found https://not-for-receipt.invalid/key')
            with patch.object(io.subprocess,'run',return_value=result):
                with self.assertRaises(subprocess.CalledProcessError):
                    with trace.step('stock-certificate') as entry:
                        io.verify_certificate(Path('/synthetic/apksigner'),root/'stock.apk',io.AOSP_CERT,entry)
            raw=(root/'provider-install-diagnostic.json').read_text();data=json.loads(raw)
            self.assertEqual('stock-certificate',data['phase']);self.assertEqual('CalledProcessError',data['steps'][-1]['errorType'])
            self.assertTrue(data['steps'][-1]['malformedApk'] and data['steps'][-1]['zipEndMissing'])
            self.assertNotIn('https:',raw);self.assertNotIn('not-for-receipt',raw)

    def test_trace_write_failure_does_not_replace_original_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            trace=io.ProviderSetupTrace(Path(tmp))
            with patch.object(trace,'save',side_effect=[None,OSError('unavailable')]) as save:
                with self.assertRaisesRegex(ValueError,'original failure'):
                    with trace.step('stock-copy'):
                        raise ValueError('original failure')
                self.assertEqual(2,save.call_count)

    def test_build_identity_guard(self):
        pin=a.MANIFEST['build'];stamp='2026-12-05T01:00:00Z'
        run={'id':pin['run'],'head_sha':a.SOURCE,'run_attempt':1,'status':'completed','path':'.github/workflows/direct-web-share-focus.yml','head_branch':'codex/android-share-focus-integration-1203'}
        job={'id':pin['job'],'run_id':pin['run'],'run_attempt':1,'head_sha':a.SOURCE,'name':'build','status':'completed','conclusion':'success','started_at':stamp,'completed_at':stamp}
        art={'id':pin['artifact'],'size_in_bytes':pin['bytes'],'digest':pin['digest'],'expired':False,'name':'web-share-focus-apks-'+a.SOURCE,'workflow_run':{'id':pin['run'],'head_sha':a.SOURCE},'created_at':stamp,'updated_at':stamp}
        io.validate_build(run,job,art,a.MANIFEST)
        for obj,key,value in [(run,'head_sha','x'),(job,'run_attempt',2),(job,'conclusion','failure'),(art,'digest','x'),(art,'expired',True)]:
            old=obj[key];obj[key]=value
            with self.assertRaises(ValueError):io.validate_build(run,job,art,a.MANIFEST)
            obj[key]=old


if __name__ == '__main__':
    unittest.main()
