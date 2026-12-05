#!/usr/bin/env python3
"""One preselected host per fresh AVD; no action retry and no native-control product claim."""
import argparse
import importlib.util
import json
from pathlib import Path
import time

HERE=Path(__file__).resolve().parent

def load(name,file):
    spec=importlib.util.spec_from_file_location(name,HERE/file)
    m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m

base=load('_clipboard_runner','play-clipboard-onboarding-emulator.py')
audit=load('_clipboard_host_audit','gboard-clipboard-host-results.py')
refresh_audit=load('_clipboard_refresh_audit','gboard-clipboard-refresh-results.py')
RESULTS=load('_junit','web-share-results.py')
original_stop=base.stop_qa

def stop_both():
    qa=original_stop();errors=list(qa['errors']);test=base.QA+'.test'
    stopped=False
    try:base.adb('shell','am','force-stop',test)
    except Exception as e:errors.append(type(e).__name__+': stop test APK')
    for _ in range(5):
        try:
            lines=base.adb('shell','ps','-A','-o','NAME').splitlines()
            if not lines or lines[0].strip()!='NAME':raise ValueError('Invalid ps header')
            dump=base.adb('shell','dumpsys','activity','processes',test)
            if not dump.startswith('ACTIVITY MANAGER RUNNING PROCESSES (dumpsys activity processes)'):raise ValueError('Invalid process dump')
            if not any(p==test or p.startswith(test+':') for p in lines) and '  Active instrumentation:' not in dump:
                stopped=True;break
        except Exception as e:errors.append(type(e).__name__+': verify test stop')
        time.sleep(1)
    return {'stopped':qa['stopped'] and stopped,'qaStopped':qa['stopped'],'testStopped':stopped,'errors':errors}

def selection(host,refresh_arm=None):
    if host not in audit.METHODS:raise ValueError('Unknown preselected host')
    if refresh_arm is None:return audit.METHODS[host]
    refresh_audit.contract(refresh_arm)
    if host!='platform':raise ValueError('Refresh comparison is platform-only')
    return refresh_audit.METHODS[refresh_arm]


def parse(raw,host,refresh_arm=None):
    expected={audit.CLASS+'#'+selection(host,refresh_arm)}
    observed,problems=RESULTS.parse_results(raw,expected)
    diagnostic=(audit.audit(raw,host,expected_schema=2 if host in audit.WEB_CLASSES else 1) if refresh_arm is None else
                refresh_audit.audit(raw,refresh_arm))
    problems.extend(diagnostic['errors'])
    # Complete negative diagnostic retains its failed JUnit terminal/runner exit.
    if not diagnostic['methodPassed']:problems.append('Original method did not pass')
    return {'expected':sorted(expected),'observed':observed,'missingMethods':sorted(expected-set(observed)),
            'problems':problems,'enableDiagnostic':diagnostic}

def instrumentation_command(args,host,refresh_arm=None):
    method=selection(host,refresh_arm)
    if isinstance(args,list) and args[:len(base.ADB)]==base.ADB and 'instrument' in args:
        positions=[i for i in range(len(args)-2) if args[i:i+2]==['-e','expectedProductWebView']]
        if len(positions)!=1 or args[positions[0]+2]!='preserving':
            raise ValueError('Unexpected original WebView admission')
        args=list(args)
        args[positions[0]+2]='platform' if host=='platform' else 'preserving'
        extra=['-e','observeClipboardEnable','true','-e','clipboardHost',host]
        if refresh_arm is not None:
            selectors=[args[i+2] for i in range(len(args)-2) if args[i:i+2]==['-e','class']]
            if selectors!=[audit.CLASS+'#'+method] or any(x in args for x in ('observeClipboardRefresh','clipboardEnableRefreshArm')):
                raise ValueError('Refresh comparison selector/argument collision')
            extra+=['-e','observeClipboardRefresh','true','-e','clipboardEnableRefreshArm',refresh_arm]
        return args[:-1]+extra+args[-1:]
    return args

def main(apk_dir,host,refresh_arm=None):
    method=selection(host,refresh_arm)  # Reject before any adb/settings side effect.
    base.CLASS=audit.CLASS;base.METHOD=method
    base.parse_output=lambda raw,*_:parse(raw,host,refresh_arm)
    base.stop_qa=stop_both
    # Reuse the fixed emulator/service/version/restore protocol, adding two explicit instrumentation args.
    original_run=base.subprocess.run
    def instrument_args(args,*a,**kw):
        return original_run(instrumentation_command(args,host,refresh_arm),*a,**kw)
    base.subprocess.run=instrument_args
    identity={'host':host,'diagnosticOnly':True,'productAcceptance':False,'diagnosticSchema':2 if host in audit.WEB_CLASSES else 1}
    if refresh_arm is not None:identity['refreshComparison']=refresh_audit.contract(refresh_arm)
    try:
        code=base.main(apk_dir,receipt_scope='Preselected '+host+' host Gboard body onboarding diagnostic; no toolbar repair, action retry, speech/gesture or POCO claim',
            receipt_identity=identity)
    finally:base.subprocess.run=original_run
    path=Path('talkback-receipt.json');receipt=json.loads(path.read_text())
    receipt['observationEligible']=bool(receipt.get('enableDiagnostic',{}).get('observationEligible') is True and
        receipt.get('qaCleanup',{}).get('stopped') is True and not receipt.get('qaCleanup',{}).get('errors') and
        receipt.get('settingsRestored') is True and not receipt.get('restorationErrors'))
    path.write_text(json.dumps(receipt,ensure_ascii=False,indent=2)+'\n')
    return code

if __name__=='__main__':
    cli=argparse.ArgumentParser(description=__doc__);cli.add_argument('apk_dir');cli.add_argument('host',choices=tuple(audit.METHODS))
    cli.add_argument('--refresh-arm',choices=tuple(refresh_audit.METHODS))
    args=cli.parse_args();raise SystemExit(main(args.apk_dir,args.host,args.refresh_arm))
