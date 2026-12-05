#!/usr/bin/env python3
"""Read-only inventory on one attested fresh GHA Play-image AVD. Never inject input.
Console vocabulary and Linux device capabilities do NOT establish a mapping to
InputReader, accessibility filtering, TalkBack gestures, or a functional pass.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import selectors
import signal
import subprocess
import sys
import time

SERIAL = 'emulator-5554'
AVD = 'play-virtual-touch-api35'
BRANCH = 'codex/play-virtual-touch-preflight-1205'
WORKFLOW = '.github/workflows/play-virtual-touch-preflight.yml'
FILES = ('.github/scripts/play-virtual-touch-preflight.py',
         '.github/scripts/test-play-virtual-touch-preflight.py', WORKFLOW)
OUT = Path('virtual-touch-preflight')
RECEIPT = Path('virtual-touch-preflight.json')
JSON_CAP = 64 * 1024
TOTAL_SECONDS = 240
# Fixed argv only. In particular no event send, shell input, device write or settings command.
COMMANDS = {
    'state': ('get-state',), 'avd-name': ('emu', 'avd', 'name'),
    'sdk': ('shell', 'getprop', 'ro.build.version.sdk'),
    'qemu': ('shell', 'getprop', 'ro.kernel.qemu'),
    'hardware': ('shell', 'getprop', 'ro.hardware'),
    'abi': ('shell', 'getprop', 'ro.product.cpu.abi'),
    'boot': ('shell', 'getprop', 'sys.boot_completed'),
    'fingerprint': ('shell', 'getprop', 'ro.build.fingerprint'),
    'event-types': ('emu', 'event', 'types'),
    'event-codes-abs': ('emu', 'event', 'codes', 'EV_ABS'),
    'event-codes-key': ('emu', 'event', 'codes', 'EV_KEY'),
    'getevent-lp': ('shell', 'getevent', '-lp'),
    'dumpsys-input': ('shell', 'dumpsys', 'input'),
}
AXES = ('ABS_X', 'ABS_Y', 'ABS_PRESSURE', 'ABS_MT_SLOT', 'ABS_MT_TRACKING_ID',
        'ABS_MT_POSITION_X', 'ABS_MT_POSITION_Y', 'ABS_MT_PRESSURE', 'ABS_MT_TOUCH_MAJOR')
BUTTONS = ('BTN_TOUCH', 'BTN_TOOL_FINGER', 'BTN_LEFT')
WARN = re.compile(r'permission denied|operation not permitted|could not|cannot |failed|error:', re.I)


def digest(data): return hashlib.sha256(data).hexdigest()


def bounded(argv, seconds, cap):
    """Bound BOTH output streams while the child runs; never print command stderr.
    Killing this local command does not kill/restart the emulator or retry the operation.
    """
    started = time.monotonic(); data = [bytearray(), bytearray()]; reason = None
    process = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
    sel = selectors.DefaultSelector()
    def kill_local_command():
        try: os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError: pass  # Child may exit between deadline and kill.
    try:
        for i, stream in enumerate((process.stdout, process.stderr)):
            os.set_blocking(stream.fileno(), False); sel.register(stream, selectors.EVENT_READ, i)
        while sel.get_map():
            remaining = seconds - (time.monotonic() - started)
            if remaining <= 0: reason = 'timeout'; break
            for key, _ in sel.select(min(remaining, .1)):
                chunk = os.read(key.fileobj.fileno(), 65536)
                if not chunk: sel.unregister(key.fileobj); continue
                room = cap - sum(map(len, data))
                data[key.data].extend(chunk[:room])
                if len(chunk) > room: reason = 'output_limit'; break
            if reason: break
        if reason:
            kill_local_command()
        try: code = process.wait(timeout=max(.01, min(2, seconds - (time.monotonic()-started))))
        except subprocess.TimeoutExpired:
            reason = reason or 'timeout'; kill_local_command(); code = process.wait(timeout=2)
    finally:
        sel.close()
        if process.poll() is None:
            kill_local_command(); process.wait(timeout=2)
        process.stdout.close(); process.stderr.close()
    return dict(stdout=bytes(data[0]), stderr=bytes(data[1]), exitCode=code,
                status=reason or ('observed' if code == 0 else 'command_failed'),
                elapsedMs=round((time.monotonic()-started)*1000), capBytes=cap)


def text(data):
    value = data.decode('utf-8', errors='strict')
    if '\x00' in value or any(len(line) > 4096 for line in value.splitlines()): raise ValueError('TextShape')
    return value


def console_symbols(value, kind):
    lines = [s.strip() for s in value.splitlines() if s.strip()]
    if not lines or lines[-1] != 'OK' or any(s.startswith('KO') for s in lines) or WARN.search(value): raise ValueError('ConsoleStatus')
    prefix = {'types': 'EV_', 'abs': 'ABS_', 'key': '(?:KEY_|BTN_)'}[kind]
    symbols = re.findall(r'(?<![A-Za-z0-9_])(' + prefix + r'[A-Z0-9_]+)(?![A-Za-z0-9_])', '\n'.join(lines[:-1]))
    if not symbols or len(symbols) > 768 or len(set(symbols)) != len(symbols): raise ValueError('ConsoleVocabulary')
    allowed = ('EV_SYN', 'EV_KEY', 'EV_REL', 'EV_ABS', 'EV_MSC', 'EV_SW', 'EV_LED', 'EV_SND', 'EV_REP', 'EV_FF', 'EV_PWR', 'EV_FF_STATUS') if kind == 'types' else AXES if kind == 'abs' else BUTTONS
    return dict(status='observed', symbolCount=len(symbols), knownSymbols=[s for s in allowed if s in symbols],
                otherSymbolCount=sum(s not in allowed for s in symbols), mappingVerified=False)


def getevent_inventory(value):
    # Preserve raw names/paths only in capped fresh-AVD artifact, never in JSON claims.
    headers = list(re.finditer(r'^add device [0-9]+: /dev/input/event[0-9]+\s*$', value, re.M))
    if (not headers or len(headers) > 32 or len(headers) != len(re.findall(r'^add device\b',value,re.M)) or
        len({h.group().strip().split(': ',1)[1] for h in headers}) != len(headers)): raise ValueError('DeviceCountUnknown')
    devices = []
    for i, header in enumerate(headers):
        block = value[header.end():headers[i+1].start() if i+1 < len(headers) else len(value)]
        names = re.findall(r'^\s*name:\s*"([^"\n]*)"\s*$', block, re.M)
        if len(names) != 1 or len(names[0]) > 256 or 'events:' not in block or 'input props:' not in block:
            raise ValueError('DeviceShape')
        events, props = block.split('events:', 1)[1].split('input props:', 1)
        sections = re.split(r'^\s*(KEY|ABS|REL|SYN|MSC|SW|LED|SND|REP|FF|PWR|FF_STATUS) \([0-9a-fA-F]{4}\):', events, flags=re.M)
        if len(set(sections[1::2])) != len(sections[1::2]): raise ValueError('DuplicateEventSection')
        bodies = dict(zip(sections[1::2], sections[2::2]))
        def has(body, token): return re.search(r'(?<![A-Za-z0-9_])'+token+r'(?![A-Za-z0-9_])', body) is not None
        axes = {}
        for axis in AXES:
            if not has(bodies.get('ABS',''), axis): continue
            matches = re.findall(r'(?<![A-Za-z0-9_])'+axis+r'\s*:\s*value\s+-?\d+,\s*min\s+(-?\d+),\s*max\s+(-?\d+)', bodies['ABS'])
            if len(matches)!=1: raise ValueError('AxisRangeUnknown')
            low, high = map(int, matches[0])
            if not -2**31 <= low <= high < 2**31: raise ValueError('AxisRangeInvalid')
            axes[axis] = dict(min=low, max=high)
        direct = has(props, 'INPUT_PROP_DIRECT')
        mt = all(a in axes for a in ('ABS_MT_POSITION_X','ABS_MT_POSITION_Y','ABS_MT_TRACKING_ID'))
        devices.append(dict(ordinal=i, nameClass='virtio_multitouch' if re.fullmatch(r'virtio_input_multi_touch_(?:[1-9]|1[01])', names[0]) else 'other',
                            directProperty=direct, absoluteAxes=axes,
                            buttons=[b for b in BUTTONS if has(bodies.get('KEY',''),b)],
                            multitouchPositionAndTracking=mt,
                            directTouchCandidate=direct and (mt or all(a in axes for a in ('ABS_X','ABS_Y')))))
    warnings = len(WARN.findall(value))
    return dict(status='partial' if warnings else 'observed', warningCount=warnings, devices=devices,
                directTouchCandidates=sum(d['directTouchCandidate'] for d in devices), mappingVerified=False)


def input_summary(value):
    reader = bool(re.search(r'^\s*Input Reader State:\s*$',value,re.M))
    dispatcher = bool(re.search(r'^\s*Input Dispatcher State:\s*$',value,re.M))
    return dict(status='observed' if reader and dispatcher and not WARN.search(value) else 'unknown',
                readerSectionPresent=reader, dispatcherSectionPresent=dispatcher,
                eventHubSectionPresent=bool(re.search(r'^\s*Event Hub State:\s*$',value,re.M)),
                deviceSectionCount=len(re.findall(r'^\s*Device [0-9]+:', value, re.M)), mappingVerified=False)


def admission_env(env):
    if env.get('GITHUB_ACTIONS') != 'true' or env.get('RUNNER_OS') != 'Linux' or env.get('GITHUB_EVENT_NAME') != 'workflow_dispatch': raise ValueError('GithubDispatchRequired')
    if env.get('GITHUB_REF') != 'refs/heads/'+BRANCH or env.get('VIRTUAL_TOUCH_FRESH_AVD') != 'true': raise ValueError('FreshBranchAttestation')
    if not re.fullmatch('[0-9a-f]{40}',env.get('GITHUB_SHA','')): raise ValueError('SourceHead')
    if any(not re.fullmatch('[1-9][0-9]{0,19}',env.get(k,'')) for k in ('GITHUB_RUN_ID','GITHUB_RUN_ATTEMPT')): raise ValueError('RunIdentity')


def avd_config(env):
    path = Path(env.get('ANDROID_AVD_HOME') or Path.home()/'.android/avd')/(AVD+'.avd/config.ini')
    if path.stat().st_size > 64*1024: raise ValueError('AvdConfigLimit')
    data=path.read_bytes(); pairs={}
    if len(data)>64*1024: raise ValueError('AvdConfigLimit')
    for line in text(data).splitlines():
        line=line.strip()
        if not line or line.startswith('#'): continue
        if '=' not in line: raise ValueError('AvdConfigShape')
        k,v=line.split('=',1)
        k,v=k.strip(),v.strip()
        if not k: raise ValueError('AvdConfigShape')
        if k in pairs: raise ValueError('DuplicateAvdProperty')
        pairs[k]=v
    image=pairs.get('image.sysdir.1','').rstrip('/')
    if (pairs.get('tag.id')!='google_apis_playstore' or pairs.get('abi.type')!='x86_64' or
        pairs.get('PlayStore.enabled')!='true' or not image.endswith('system-images/android-35/google_apis_playstore/x86_64')):
        raise ValueError('AvdImageMismatch')
    return dict(sha256=digest(data),apiLevel=35,target='google_apis_playstore',abi='x86_64',freshnessAttested=True)


def collect(env=None, execute=bounded):
    env=dict(os.environ if env is None else env); start=time.monotonic()
    receipt=dict(schema=1,hardwareInventoryOnly=True,inputReaderMappingVerified=False,talkBackGesturesVerified=False,
                 inputEventsInjected=False,settingsChanged=False,apkInstalled=False,status='admission_failed',
                 inventoryComplete=False,commands={},scope='fresh emulator hardware inventory; no gesture or app acceptance',workflowPath=WORKFLOW)
    OUT.mkdir(exist_ok=True)
    def command(alias,argv,cap=16384,seconds=15):
        remaining=TOTAL_SECONDS-(time.monotonic()-start)
        if remaining<=0: raise ValueError('TotalDeadline')
        r=execute(argv,min(seconds,remaining),cap)
        meta={k:v for k,v in r.items() if k not in ('stdout','stderr')}
        diagnostic=(r['stdout']+b'\n'+r['stderr']).decode('utf-8',errors='replace')
        meta['permissionDenied']=bool(re.search(r'permission denied|operation not permitted',diagnostic,re.I))
        meta['deviceUnavailable']=bool(re.search(r'device .*not found|device offline|no devices/emulators found',diagnostic,re.I))
        for stream in ('stdout','stderr'):
            data=r[stream]; name=alias+('.stderr' if stream=='stderr' else '')+'.txt'
            (OUT/name).write_bytes(data)
            meta[stream]=dict(file=str(OUT/name),bytes=len(data),sha256=digest(data))
        receipt['commands'][alias]=meta
        if r['status']!='observed': raise ValueError('Command_'+r['status'])
        return text(r['stdout']),text(r['stderr'])
    def adb(alias): return command(alias,['adb','-s',SERIAL,*COMMANDS[alias]],
                                  cap=2*1024*1024 if alias=='dumpsys-input' else 256*1024 if alias=='getevent-lp' else 64*1024,
                                  seconds=25 if alias in ('dumpsys-input','getevent-lp') else 15)
    try:
        admission_env(env)
        head,_=command('checkout',['git','rev-parse','HEAD']);head=head.strip()
        if head!=env['GITHUB_SHA']:raise ValueError('CheckoutMismatch')
        receipt.update(sourceHead=head,runId=env['GITHUB_RUN_ID'],runAttempt=env['GITHUB_RUN_ATTEMPT'],branch=BRANCH,sourceHashes={})
        for i,file in enumerate(FILES):
            source,_=command('source-'+str(i),['git','show',head+':'+file],cap=128*1024)
            data=Path(file).read_bytes()
            if source.encode()!=data:raise ValueError('DirtySource')
            receipt['sourceHashes'][file]=digest(data)
        receipt['scriptSHA256']=receipt['sourceHashes'][FILES[0]]
        receipt['avd']=avd_config(env)
        state,_=adb('state');name,_=adb('avd-name')
        if state.strip()!='device' or [s.strip() for s in name.splitlines() if s.strip()]!=[AVD,'OK']:raise ValueError('FixedEmulatorMissing')
        context={}
        for alias in ('sdk','qemu','hardware','abi','boot','fingerprint'):
            value,_=adb(alias);context[alias]=value.strip()
        if (context['sdk']!='35' or context['qemu']!='1' or context['hardware'] not in ('ranchu','goldfish') or
            context['abi']!='x86_64' or context['boot']!='1' or
            not re.fullmatch(r'google/sdk_gphone64_x86_64/emu64xa:15/[A-Za-z0-9._-]+/[0-9]+:user/release-keys',context['fingerprint'])):
            raise ValueError('EmulatorContextMismatch')
        receipt.update(context=context,serial=SERIAL,status='incomplete',inventory={})
        for alias,parser in [('event-types',lambda s:console_symbols(s,'types')),('event-codes-abs',lambda s:console_symbols(s,'abs')),
                             ('event-codes-key',lambda s:console_symbols(s,'key')),('getevent-lp',getevent_inventory),('dumpsys-input',input_summary)]:
            try:
                value,err=adb(alias); item=parser(value)
                if err.strip(): item.update(status='partial',stderrPresent=True,permissionDenied=bool(re.search(r'permission denied|operation not permitted',err,re.I)))
                receipt['inventory'][alias]=item
            except (ValueError,UnicodeError,OSError) as failure:
                receipt['inventory'][alias]=dict(status='unknown',errorType=type(failure).__name__,
                    permissionDenied=receipt['commands'].get(alias,{}).get('permissionDenied',False),
                    deviceUnavailable=receipt['commands'].get(alias,{}).get('deviceUnavailable',False))
        receipt['inventoryComplete']=all(x.get('status')=='observed' for x in receipt['inventory'].values())
        receipt['status']='complete' if receipt['inventoryComplete'] else 'incomplete'
    except (ValueError,UnicodeError,OSError) as failure:
        receipt.update(errorType=type(failure).__name__,errorCode=str(failure) if isinstance(failure,ValueError) and re.fullmatch('[A-Za-z_]+',str(failure)) else 'AdmissionUnavailable')
    receipt['elapsedMs']=round((time.monotonic()-start)*1000)
    data=(json.dumps(receipt,ensure_ascii=True,indent=2)+'\n').encode()
    if len(data)>JSON_CAP:
        receipt={k:v for k,v in receipt.items() if k not in ('inventory','commands')}
        receipt.update(status='receipt_limit',inventoryComplete=False,truncated=True)
        data=(json.dumps(receipt,indent=2)+'\n').encode()
    RECEIPT.write_bytes(data)
    return 0 if receipt['inventoryComplete'] else 1


if __name__=='__main__':
    argparse.ArgumentParser(description=__doc__).parse_args()
    raise SystemExit(collect())
