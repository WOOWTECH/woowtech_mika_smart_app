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
import stat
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
CONFIG_CAP = 64 * 1024
CONFIG_VALUE_CAP = 1024
CONFIG_KEYS = ('tag.id', 'abi.type', 'PlayStore.enabled', 'image.sysdir.1',
               'hw.device.name', 'hw.device.manufacturer')
EMULATOR_BINARY_CAP = 128 * 1024 * 1024
# Fixed argv only. In particular no event send, shell input, device write or settings command.
COMMANDS = {
    'state': ('get-state',), 'avd-name': ('emu', 'avd', 'name'),
    'sdk': ('shell', 'getprop', 'ro.build.version.sdk'),
    'qemu': ('shell', 'getprop', 'ro.kernel.qemu'),
    'hardware': ('shell', 'getprop', 'ro.hardware'),
    'abi': ('shell', 'getprop', 'ro.product.cpu.abi'),
    'boot': ('shell', 'getprop', 'sys.boot_completed'),
    'fingerprint': ('shell', 'getprop', 'ro.build.fingerprint'),
    'play-store-path': ('shell', 'pm', 'path', 'com.android.vending'),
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
    # Recognize only the two observed whole-line headings; the bounded count is
    # format metadata, not device mapping or event-delivery evidence.
    reader = bool(re.search(r'^[ \t]*Input Reader State(?: \(Nums of device: (?:0|[1-9][0-9]{0,2})\))?:[ \t]*$',value,re.M))
    dispatcher = bool(re.search(r'^\s*Input Dispatcher State:\s*$',value,re.M))
    return dict(status='observed' if reader and dispatcher and not WARN.search(value) else 'unknown',
                readerSectionPresent=reader, dispatcherSectionPresent=dispatcher,
                eventHubSectionPresent=bool(re.search(r'^\s*Event Hub State:\s*$',value,re.M)),
                deviceSectionCount=len(re.findall(r'^\s*Device [0-9]+:', value, re.M)), mappingVerified=False)


def play_store_package(value, stderr):
    # Independent read-only package-manager evidence, not proof of APK contents,
    # account setup, sign-in, or Play Store functionality.
    lines=value.splitlines()
    if (stderr.strip() or not 1<=len(lines)<=16 or len(set(lines))!=len(lines) or
        any(not re.fullmatch(r'package:/(?:system|product|system_ext|data/app)/[A-Za-z0-9_./~+=-]+\.apk',line)
            or any(part in ('.','..','') for part in line[len('package:/'):].split('/')) for line in lines)):
        raise ValueError('PlayStorePackageUnknown')
    return dict(package='com.android.vending',present=True,apkPathCount=len(lines),
                verificationSource='adb_pm_path',apkContentsVerified=False)


def admission_env(env):
    if env.get('GITHUB_ACTIONS') != 'true' or env.get('RUNNER_OS') != 'Linux' or env.get('GITHUB_EVENT_NAME') != 'workflow_dispatch': raise ValueError('GithubDispatchRequired')
    if env.get('GITHUB_REF') != 'refs/heads/'+BRANCH or env.get('VIRTUAL_TOUCH_FRESH_AVD') != 'true': raise ValueError('FreshBranchAttestation')
    if not re.fullmatch('[0-9a-f]{40}',env.get('GITHUB_SHA','')): raise ValueError('SourceHead')
    if any(not re.fullmatch('[1-9][0-9]{0,19}',env.get(k,'')) for k in ('GITHUB_RUN_ID','GITHUB_RUN_ATTEMPT')): raise ValueError('RunIdentity')


def avd_config(env, observation=None):
    # AvdManager writes deviceHasPlayStore && systemImage.hasPlayStore(), while
    # emulator hardware-properties declares this compatibility boolean's default
    # as "no". Preserve it as known metadata, NOT the system-image identity gate.
    # Never edit ini. Exact image/ABI/tag + runtime fingerprint/pm path stay required.
    # Primary: tools/base b4d8133d8c0e3caca07e5e24dd91d0cd863afc8c
    # sdklib/.../internal/avd/AvdManager.kt:440; tool/AvdManagerCli.java:900.
    observation = {} if observation is None else observation
    observation.update(status='unavailable', sha256=None, bytes=None, truncated=False,
                       rawValues={k:None for k in CONFIG_KEYS}, checks=None, playStoreFlag=None)
    path = Path(env.get('ANDROID_AVD_HOME') or Path.home()/'.android/avd')/(AVD+'.avd/config.ini')
    size=path.stat().st_size; observation['bytes']=size
    if size>CONFIG_CAP:
        observation.update(status='output_limit',truncated=True)
        raise ValueError('AvdConfigLimit')
    with path.open('rb') as stream: data=stream.read(CONFIG_CAP+1)
    if len(data)>CONFIG_CAP:
        observation.update(status='output_limit',truncated=True)
        raise ValueError('AvdConfigLimit')
    observation.update(sha256=digest(data),bytes=len(data),status='malformed')
    pairs={}
    for line in text(data).splitlines():
        if not line.strip() or line.lstrip().startswith('#'): continue
        if '=' not in line: raise ValueError('AvdConfigShape')
        k,v=line.split('=',1)
        k=k.strip()
        if not k: raise ValueError('AvdConfigShape')
        if k in pairs: raise ValueError('DuplicateAvdProperty')
        if k in CONFIG_KEYS:
            if len(v)>CONFIG_VALUE_CAP:
                observation.update(status='value_limit',truncated=True)
                raise ValueError('AvdConfigValueLimit')
            observation['rawValues'][k]=v  # Exact RHS, including surrounding spaces.
        pairs[k]=v.strip()
    image=pairs.get('image.sysdir.1','').rstrip('/')
    observation['checks']={
        'tag.id':pairs.get('tag.id')=='google_apis_playstore',
        'abi.type':pairs.get('abi.type')=='x86_64',
        'image.sysdir.1':image.endswith('system-images/android-35/google_apis_playstore/x86_64')}
    flag=pairs.get('PlayStore.enabled')
    known=flag in ('true','false','yes','no')
    observation['playStoreFlag']=dict(known=known,enabled=flag in ('true','yes') if known else None,
                                     requiredForImageIdentity=False,role='device_compatibility_metadata')
    observation['status']='mismatch'
    if not all(observation['checks'].values()):
        raise ValueError('AvdImageMismatch')
    if not known: raise ValueError('AvdPlayStoreFlagUnknown')
    observation.update(status='observed',apiLevel=35,target='google_apis_playstore',abi='x86_64',freshnessAttested=True)
    return observation


def host_emulator(env, command, observation, deadline):
    # Hash the SDK launcher actually used by this workflow. This is NOT a
    # claim that its dynamically loaded libraries/QEMU engine match a source tag.
    observation.update(status='unavailable',binaryHashScope='sdk_launcher_only',sourceRevisionVerified=False)
    sdk_value=env.get('ANDROID_HOME','')
    if not sdk_value or not Path(sdk_value).is_absolute(): raise ValueError('SdkRootMissing')
    sdk=Path(sdk_value).resolve(strict=True)
    binary=(sdk/'emulator/emulator').resolve(strict=True)
    if not binary.is_relative_to(sdk): raise ValueError('EmulatorPathOutsideSdk')
    initial=binary.stat()
    if not stat.S_ISREG(initial.st_mode) or not 0<initial.st_size<=EMULATOR_BINARY_CAP:
        raise ValueError('EmulatorBinaryLimit')
    with binary.open('rb') as stream:
        before=os.fstat(stream.fileno())
        if not stat.S_ISREG(before.st_mode) or not 0<before.st_size<=EMULATOR_BINARY_CAP:
            raise ValueError('EmulatorBinaryLimit')
        h=hashlib.sha256(); count=0
        while True:
            if time.monotonic()>=deadline: raise ValueError('TotalDeadline')
            block=stream.read(1024*1024)
            if not block: break
            if count==0 and not block.startswith(b'\x7fELF'): raise ValueError('EmulatorBinaryFormat')
            count+=len(block)
            if count>EMULATOR_BINARY_CAP: raise ValueError('EmulatorBinaryLimit')
            h.update(block)
        stamp=lambda s:(s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns)
        if count!=before.st_size or stamp(before)!=stamp(os.fstat(stream.fileno())):
            raise ValueError('EmulatorBinaryChanged')
    observation['binary']={'sdkRelativePath':'emulator/emulator','bytes':count,'sha256':h.hexdigest()}
    # main-emulator.cpp ae9d18d2:656/1300 selects qemu-system-*-headless for
    # -no-window. A plain -version can load GUI libraries before reporting.
    observation['versionArguments']=['-no-window','-version']
    stdout,stderr=command('emulator-version',[str(binary),*observation['versionArguments']],cap=16384,seconds=10)
    if stamp(before)!=stamp(binary.stat()): raise ValueError('EmulatorBinaryChanged')
    matches=re.findall(r'^Android emulator version ([0-9]+(?:\.[0-9]+){1,3}) \(build_id ([0-9]+)\)[^\r\n]*$',
                       stdout+'\n'+stderr,re.M)
    if len(matches)!=1 or len(matches[0][0])>64 or len(matches[0][1])>32: raise ValueError('EmulatorVersionShape')
    observation.update(status='observed',version=matches[0][0],buildId=matches[0][1])


def collect(env=None, execute=bounded, *, admission_only=False):
    env=dict(os.environ if env is None else env); start=time.monotonic()
    receipt=dict(schema=1,hardwareInventoryOnly=True,inputReaderMappingVerified=False,talkBackGesturesVerified=False,
                 inputEventsInjected=False,settingsChanged=False,apkInstalled=False,status='admission_failed',
                 inventoryComplete=False,admissionOnly=admission_only,commands={},scope='fresh emulator hardware inventory; no gesture or app acceptance',workflowPath=WORKFLOW)
    OUT.mkdir(exist_ok=True)
    command_out=OUT/'admission-preboot' if admission_only else OUT
    command_out.mkdir(exist_ok=True)
    def command(alias,argv,cap=16384,seconds=15):
        remaining=TOTAL_SECONDS-(time.monotonic()-start)
        if remaining<=0: raise ValueError('TotalDeadline')
        r=execute(argv,min(seconds,remaining),cap)
        meta={k:v for k,v in r.items() if k not in ('stdout','stderr')}
        is_adb=argv[:3]==['adb','-s',SERIAL]
        meta['diagnosticScope']='adb' if is_adb else 'not_applicable'
        if is_adb:
            diagnostic=(r['stdout']+b'\n'+r['stderr']).decode('utf-8',errors='replace')
            meta['permissionDenied']=bool(re.search(r'permission denied|operation not permitted',diagnostic,re.I))
            meta['deviceUnavailable']=bool(re.search(r'device .*not found|device offline|no devices/emulators found',diagnostic,re.I))
        for stream in ('stdout','stderr'):
            data=r[stream]; name=alias+('.stderr' if stream=='stderr' else '')+'.txt'
            (command_out/name).write_bytes(data)
            meta[stream]=dict(file=str(command_out/name),bytes=len(data),sha256=digest(data))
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
        # Both metadata records survive a config rejection; neither is an adb
        # inventory command. Preserve the first admission error, never accept unknown.
        receipt.update(admissionMetadataRevision=2,avd={},hostEmulator={})
        admission_errors=[]
        for key,read in [('avd',lambda:avd_config(env,receipt['avd'])),
                         ('hostEmulator',lambda:host_emulator(env,command,receipt['hostEmulator'],start+TOTAL_SECONDS))]:
            try: read()
            except (ValueError,UnicodeError,OSError) as failure:
                receipt[key]['errorType']=type(failure).__name__
                receipt[key]['errorCode']=str(failure) if isinstance(failure,ValueError) and re.fullmatch('[A-Za-z_]+',str(failure)) else 'MetadataUnavailable'
                admission_errors.append(failure)
        if admission_errors: raise admission_errors[0]
        if admission_only:
            receipt['status']='admission_ready'
        else:
            state,_=adb('state');name,_=adb('avd-name')
            if state.strip()!='device' or [s.strip() for s in name.splitlines() if s.strip()]!=[AVD,'OK']:raise ValueError('FixedEmulatorMissing')
            context={}
            for alias in ('sdk','qemu','hardware','abi','boot','fingerprint'):
                value,_=adb(alias);context[alias]=value.strip()
            if (context['sdk']!='35' or context['qemu']!='1' or context['hardware'] not in ('ranchu','goldfish') or
                context['abi']!='x86_64' or context['boot']!='1' or
                not re.fullmatch(r'google/sdk_gphone64_x86_64/emu64xa:15/[A-Za-z0-9._-]+/[0-9]+:user/release-keys',context['fingerprint'])):
                raise ValueError('EmulatorContextMismatch')
            receipt.update(context=context,serial=SERIAL)
            value,err=adb('play-store-path')
            receipt['playStorePackage']=play_store_package(value,err)
            receipt.update(status='incomplete',inventory={})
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
    (OUT/'admission-preboot.json' if admission_only else RECEIPT).write_bytes(data)
    return 0 if receipt['inventoryComplete'] or (admission_only and receipt['status']=='admission_ready') else 1


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--admission-only',action='store_true',help='Save metadata and validate before boot; never execute adb')
    args=parser.parse_args()
    raise SystemExit(collect(admission_only=args.admission_only))
