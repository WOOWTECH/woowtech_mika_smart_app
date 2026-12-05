#!/usr/bin/env python3
"""Fixed63fd APK, two fresh providers, original48 classes/order. GitHub only; no build/retry."""
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent


def load(name):
    spec = importlib.util.spec_from_file_location(name, HERE / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


io = load('web-ax-provider-sequence-io')
audit = load('web-ax-provider-sequence-results')
require = io.require
MANIFEST = audit.MANIFEST
SETTINGS = [('secure', key) for key in (*io.SETTINGS, 'show_ime_with_hard_keyboard', 'default_input_method',
             'enabled_input_methods','selected_input_method_subtype')] + [('system','font_scale')] + [
             ('global',key) for key in ('window_animation_scale','transition_animation_scale','animator_duration_scale')]


def source_guard():
    head = subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip()
    require(head == os.environ.get('GITHUB_SHA') and re.fullmatch('[a-f0-9]{40}',head), 'Workflow source differs')
    paths = ['app', *MANIFEST['sourceFiles']]
    subprocess.run(['git','diff','--exit-code',audit.SOURCE,'--',*paths],check=True,stdout=subprocess.DEVNULL)
    for path, pin in MANIFEST['sourceFiles'].items():
        require(io.digest(ROOT/path) == pin, 'Original parser/runner/cases changed')
    for item in MANIFEST['classes']:
        require(io.digest(ROOT/item['sourceFile']) == item['sourceSHA256'], 'Original class changed')
    cases = json.loads((HERE/'web-share-focus-cases.json').read_text())
    require(list(cases) == [c['className'] for c in MANIFEST['classes']] and sum(map(len,cases.values())) == 48 and
            all(set(cases[c['className']]) == set(c['methods']) for c in MANIFEST['classes']), 'Manifest/source case set differs')
    return head


def provider(run):
    text = run('shell','dumpsys','webviewupdate',capture_output=True,timeout=15).stdout
    matches = re.findall(r'Current WebView package \(name, version\): \(([^,]+), ([^)]+)\)',text)
    require(len(matches) == 1 and matches[0][0] == 'com.android.webview', 'Provider identity unknown')
    return matches[0][1]


def reboot(run):
    def boot():
        return run('shell','cat','/proc/sys/kernel/random/boot_id',capture_output=True,timeout=8).stdout.strip()
    before = boot()
    require(re.fullmatch('[a-f0-9-]{36}',before), 'Boot identity absent')
    run('reboot',capture_output=True,timeout=10)
    deadline = time.monotonic()+210
    while time.monotonic() < deadline:
        try:
            after = boot()
            if re.fullmatch('[a-f0-9-]{36}',after) and before != after and run('shell','getprop','sys.boot_completed',capture_output=True,timeout=8).stdout.strip() == '1':
                return {'before':before,'after':after,'verified':True}
        except (subprocess.CalledProcessError,subprocess.TimeoutExpired):
            pass
        time.sleep(2)
    raise ValueError('Bounded reboot admission expired')


def invocation(component, item):
    # One class invocation preserves JUnit ordering and @BeforeClass/@AfterClass reader lifetime.
    return ['shell','am','instrument','-w','-r','-e','class','com.wangzan101.mika.woowbot.'+item['className'],
            '-e','enableReaderLikeService','true','-e','expectedProductWebView','preserving',component]


def execute(arm, output, head):
    adb = ['adb','-s','emulator-5554']
    def run(*args, **kwargs):
        return subprocess.run([*adb,*args],check=True,text=True,timeout=kwargs.pop('timeout',180),**kwargs)
    get = lambda key: run('shell','getprop',key,capture_output=True,timeout=10).stdout.strip()
    require(get('ro.kernel.qemu') == '1' and get('ro.build.version.sdk') == '35' and
            get('ro.hardware') in ('ranchu','goldfish'), 'Fresh API35 emulator required')
    receipt = {'schema':1,'workflowSource':head,'apkSource':audit.SOURCE,'arm':arm,
               'runId':int(os.environ['GITHUB_RUN_ID']),'runAttempt':int(os.environ['GITHUB_RUN_ATTEMPT']),
               'jobId':json.loads((output/'job.json').read_text())['id'],
               'manifestSHA256':io.digest(HERE/'web-ax-provider-sequence-order.json'),
               'classOrder':[],'classes':{},'runnerErrors':[],'priorSettingsCaptured':False,
               'scope':'Fixed48 original tests; no mutation opt-in; failures are not converted to pass'}
    saved = {}
    phase = 'provider-admission'
    try:
        require(provider(run) == audit.VERSIONS['stock124'], 'Initial provider is not stock124')
        receipt['acquisition'] = json.loads((output/'acquisition.json').read_text())
        require(receipt['acquisition']['verified'] is True and receipt['acquisition']['build'] == MANIFEST['build'], 'Acquisition provenance differs')
        for package, entry in receipt['acquisition']['apks'].items():
            path = output/'apks'/entry['file']
            require(package in (io.PACKAGE,io.PACKAGE+'.test') and path.parent == output/'apks' and
                    path.stat().st_size == entry['bytes'] and io.digest(path) == entry['sha256'], 'APK changed after verification')
        if arm == 'snapshot161':
            phase = 'provider-install'
            receipt['providerPackaging'] = io.install_provider(run,output)
        phase = 'matched-reboot'
        receipt['reboot'] = reboot(run)
        receipt['environment'] = {'fingerprint':get('ro.build.fingerprint'),'sdk':get('ro.build.version.sdk'),
                                  'qemu':get('ro.kernel.qemu'),'hardware':get('ro.hardware'),'providerVersion':provider(run)}
        require(receipt['environment']['providerVersion'] == audit.VERSIONS[arm], 'Provider after reboot differs')
        phase = 'save-settings'
        receipt['settingsBefore'] = {ns+'/'+key:run('shell','settings','get',ns,key,capture_output=True,timeout=10).stdout.strip() for ns,key in SETTINGS}
        saved = {key:receipt['settingsBefore']['secure/'+key] for key in io.SETTINGS}
        receipt['priorSettingsCaptured'] = True
        require(receipt['settingsBefore']['secure/show_ime_with_hard_keyboard'] == '1' and
                receipt['settingsBefore']['secure/default_input_method'] == 'com.android.inputmethod.latin/.LatinIME', 'Keyboard admission differs')
        phase = 'install-fixed-apks'
        for package in (io.PACKAGE,io.PACKAGE+'.test'):
            run('install','-r','-t',str(output/'apks'/receipt['acquisition']['apks'][package]['file']),capture_output=True)
        listed = run('shell','pm','list','instrumentation',capture_output=True).stdout
        matches = re.findall(r'instrumentation:('+re.escape(io.PACKAGE+'.test')+r')/(\S+) \(target='+re.escape(io.PACKAGE)+r'\)',listed)
        require(len(matches) == 1, 'Exact isolated instrumentation missing')
        component = '/'.join(matches[0])
        for item in MANIFEST['classes']:
            phase = item['className']
            receipt['classOrder'].append(phase)
            entry = {'exitCode':None,'timedOut':False,'truncated':False}
            # Disk capture preserves partial logs on timeout; bounded retained receipt/raw size.
            with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
                try:
                    proc = subprocess.run([*adb,*invocation(component,item)],stdout=stdout,stderr=stderr,timeout=900)
                    entry['exitCode'] = proc.returncode
                except subprocess.TimeoutExpired:
                    entry['timedOut'] = True
                chunks = []
                for f in (stdout,stderr):
                    size = f.seek(0,2)
                    f.seek(0)
                    chunks.append(f.read(audit.LIMIT+1))
                    entry['truncated'] |= size > audit.LIMIT
                raw = b''.join(chunks).decode('utf-8', errors='replace')
                entry['truncated'] |= len(raw.encode()) > audit.LIMIT
            (output/item['rawFile']).write_text(raw)
            entry['rawSHA256'] = __import__('hashlib').sha256(raw.encode()).hexdigest()
            entry['audit'] = audit.audit_class(raw,item)
            receipt['classes'][phase] = entry
            (output/'receipt.json').write_text(json.dumps(receipt,indent=2))
            # Preserve assertion failures and continue original classes. Infrastructure/cleanup
            # uncertainty stops this arm; never start a new class over unknown active work.
            require(entry['exitCode'] == 0 and not entry['timedOut'] and not entry['truncated'] and entry['audit']['complete'], 'Incomplete class or unknown cleanup')
    except Exception as error:
        receipt['runnerErrors'].append({'phase':phase,'errorType':type(error).__name__})
    finally:
        receipt['cleanup'] = io.cleanup(run,saved)
        try:
            receipt['settingsAfter'] = {ns+'/'+key:run('shell','settings','get',ns,key,capture_output=True,timeout=8).stdout.strip() for ns,key in SETTINGS}
            receipt['settingsUnchanged'] = receipt.get('settingsBefore') == receipt['settingsAfter']
            receipt['providerAfter'] = provider(run)
        except Exception as error:
            receipt['runnerErrors'].append({'phase':'verify-environment-after','errorType':type(error).__name__})
        (output/'receipt.json').write_text(json.dumps(receipt,indent=2))
    verified = audit.audit_directory(output,receipt)
    (output/'verified.json').write_text(json.dumps(verified,indent=2))
    print(json.dumps({k:verified[k] for k in ('comparisonEligible','allPassed','passed','failed','errors')}))
    require(verified['comparisonEligible'] and verified['allPassed'], 'Original failure retained or arm incomplete')


def main():
    require(os.environ.get('GITHUB_ACTIONS') == 'true' and os.environ.get('GITHUB_REPOSITORY') == io.REPO,
            'Exact disposable GitHub repository required')
    require(len(sys.argv) == 4 and sys.argv[1] in ('prepare','run') and sys.argv[2] in audit.VERSIONS,
            'Usage: web-ax-provider-sequence.py prepare|run stock124|snapshot161 OUTPUT')
    mode,arm,output = sys.argv[1],sys.argv[2],Path(sys.argv[3]).resolve()
    head = source_guard()
    if mode == 'prepare':
        output.mkdir(parents=True,exist_ok=False)
        jobs = json.loads(subprocess.check_output(['gh','api',f'repos/{io.REPO}/actions/runs/{os.environ["GITHUB_RUN_ID"]}/attempts/{os.environ["GITHUB_RUN_ATTEMPT"]}/jobs?per_page=100'],timeout=60,stderr=subprocess.DEVNULL))
        selected = [j for j in jobs['jobs'] if j['name'] == 'provider-sequence-'+arm]
        require(jobs['total_count'] == len(jobs['jobs']) < 100 and len(selected) == 1 and
                selected[0]['head_sha'] == head and selected[0]['run_attempt'] == int(os.environ['GITHUB_RUN_ATTEMPT']), 'Current job identity differs')
        (output/'job.json').write_text(json.dumps(selected[0],indent=2))
        io.acquire(MANIFEST,output)
        if arm == 'snapshot161':
            io.download_provider(output)
    else:
        execute(arm,output,head)


if __name__ == '__main__':
    main()
