#!/usr/bin/env python3
"""Disposable-emulator I/O only. Cleanup copied from verified62616a; no action retry."""
import base64
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import time
import urllib.request
import zipfile

PACKAGE = 'io.woowtech.agent.pocomediaqa'
SETTINGS = ('enabled_accessibility_services', 'accessibility_enabled')
PROCESS_HEADER = 'ACTIVITY MANAGER RUNNING PROCESSES (dumpsys activity processes)'
STOP_STDOUT_LIMIT = 64 * 1024
STOP_STDERR_LIMIT = 4 * 1024
STOP_TOTAL_LIMIT = 256 * 1024


def require(value, reason):
    if not value:
        raise ValueError(reason)


def stopped(ps, process_dumps):
    # Android 15 r1 ProcessList:4441/4487, AMS:11239-11262/11501.
    # Both package filters are required; AMS matches instrumentation OR target package.
    lines = [line.strip() for line in ps.splitlines() if line.strip()]
    require(lines and lines[0] == 'NAME' and 'init' in lines[1:] and
            all(re.fullmatch(r'[^\s\x00-\x1f\x7f]+', name) for name in lines[1:]),
            'Unrecognized process list')
    packages = (PACKAGE, PACKAGE + '.test')
    require(set(process_dumps) == set(packages), 'Both package process dumps required')
    active = False
    for dump in process_dumps.values():
        rows = [line.strip() for line in dump.splitlines() if line.strip()]
        require(rows and rows[0] == PROCESS_HEADER and rows.count(PROCESS_HEADER) == 1 and
                re.fullmatch(r'mForceBackgroundCheck=(true|false)', rows[-1]),
                'Unknown or incomplete process dump')
        error_prefixes = ('unknown command', 'bad activity command', 'permission denial',
                          'error:', 'exception occurred while dumping')
        require(not any(row.lower().startswith(error_prefixes) for row in rows) and
                'DUMP TIMEOUT' not in dump.upper(), 'Process dump reported an error')
        active |= bool(re.search(r'Active instrumentation', dump, re.IGNORECASE))
    absent = not any(name == p or name.startswith(p + ':') for name in lines[1:] for p in packages)
    return absent and not active


def cleanup(run, saved):
    """No action retry. Read-only stop polling is bounded; restore keys independently."""
    errors = []
    result = {'processesStopped': False, 'settingsRestored': {}, 'errors': errors, 'verified': False}
    deadline = time.monotonic() + 45
    observations = {'schema': 1, 'stdoutLimitBytes': STOP_STDOUT_LIMIT,
                    'stderrLimitBytes': STOP_STDERR_LIMIT, 'totalLimitBytes': STOP_TOTAL_LIMIT,
                    'retainedBytes': 0, 'records': []}
    result['stopObservations'] = observations
    def timeout():
        remaining = deadline - time.monotonic()
        require(remaining > 0, 'Cleanup deadline')
        return min(8, remaining)
    def call(*args):
        return run(*args, capture_output=True, timeout=timeout()).stdout
    def observe(step, poll, *args):
        # Capture only fixed stop/read commands, never secure-setting values. Files avoid
        # unbounded in-memory pipe capture; receipt bytes have per-stream and total caps.
        entry = {'step': step, 'poll': poll, 'command': list(args), 'exitCode': None,
                 'timedOut': False, 'truncated': False, 'errorType': None}
        observations['records'].append(entry)
        start = time.monotonic()
        with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
            try:
                entry['exitCode'] = run(*args, stdout=stdout, stderr=stderr,
                                        timeout=timeout()).returncode
            except subprocess.CalledProcessError as error:
                entry.update(exitCode=error.returncode, errorType=type(error).__name__)
            except subprocess.TimeoutExpired as error:
                entry.update(timedOut=True, errorType=type(error).__name__)
            except Exception as error:
                entry['errorType'] = type(error).__name__
            finally:
                entry['durationMs'] = round((time.monotonic() - start) * 1000)
                for key, stream, cap in (('stdout', stdout, STOP_STDOUT_LIMIT),
                                         ('stderr', stderr, STOP_STDERR_LIMIT)):
                    size = stream.seek(0, 2)
                    stream.seek(0)
                    data = stream.read(min(cap, STOP_TOTAL_LIMIT - observations['retainedBytes']))
                    observations['retainedBytes'] += len(data)
                    entry[key + 'Bytes'] = size
                    entry['truncated'] |= size > len(data)
                    entry[key] = data.decode('utf-8', errors='replace')
                    if '\ufffd' in entry[key]:
                        entry['errorType'] = 'UnicodeDecodeError'
        require(entry['exitCode'] == 0 and not entry['errorType'] and
                not entry['timedOut'] and not entry['truncated'] and not entry['stderr'].strip(),
                'Stop observation failed or incomplete')
        return entry['stdout']
    for package in (PACKAGE, PACKAGE + '.test'):
        step = 'stop-' + ('test' if package.endswith('.test') else 'qa')
        try:
            observe(step, 0, 'shell', 'am', 'force-stop', package)
        except Exception as error:
            errors.append({'step': step, 'errorType': type(error).__name__})
    for index in range(5):
        result['stopPolls'] = index + 1
        try:
            ps = observe('process-list', index + 1, 'shell', 'ps', '-A', '-o', 'NAME')
            dumps = {package: observe('process-dump', index + 1, 'shell', 'dumpsys',
                                      'activity', 'processes', package)
                     for package in (PACKAGE, PACKAGE + '.test')}
            result['processesStopped'] = stopped(ps, dumps)
            if result['processesStopped']:
                break
        except Exception as error:
            errors.append({'step': 'verify-stop', 'errorType': type(error).__name__})
            break
        if index < 4:
            time.sleep(0.25)
    for key in SETTINGS:
        entry = {'attempted': False, 'verified': False}
        result['settingsRestored'][key] = entry
        if key not in saved or not result['processesStopped']:
            entry['reason'] = 'prior_value_missing' if key not in saved else 'stop_unconfirmed'
            continue
        entry['attempted'] = True
        old = saved[key]
        command = ['settings', 'delete', 'secure', key] if old == 'null' else ['settings', 'put', 'secure', key, old]
        try:
            call('shell', shlex.join(command))
        except Exception as error:
            errors.append({'step': 'restore-' + key, 'errorType': type(error).__name__})
        # A failed write must not suppress its readback or the other key's restore.
        try:
            entry['verified'] = call('shell', 'settings', 'get', 'secure', key).strip() == old
        except Exception as error:
            errors.append({'step': 'verify-' + key, 'errorType': type(error).__name__})
    result['verified'] = result['processesStopped'] and not errors and all(x['verified'] for x in result['settingsRestored'].values())
    return result


REPO = 'WOOWTECH/woowtech_mika_smart_app'
SOURCE = '63fd3356ee1c11a0606628157a6a940da47c9413'
URL = 'https://storage.googleapis.com/chromium-browser-snapshots/AndroidDesktop_x64/1761334/chrome-android-desktop.zip'
ENTRY = 'chrome-android-desktop/apks/SystemWebView.apk'
APK_SHA = '915f94683f1f3fdf9e626bc95615dc98491d7707eeb3e24f3de90a0558033f86'
APK_SIZE = 419024753
CERT_SHA = '32a2fc74d731105859e5a85df16d95f102d85b22099b8064c5d8915c61dad1e0'
AOSP_CERT = 'a40da80a59d170caa950cf15c18c454d47a39b26989d8b640ecd745ba71bf5dc'
PUBLIC_TEST_FILES = {
    'testkey.pk8': '495675d32e89a149d5abe191f4e9c0e218b9068714e9b53a7c91e164a0741a23',
    'testkey.x509.pem': 'a4384ba815b9499a5ce349b4e33c1755278873fe2eac150a068823f526e6dbde',
}


def digest(path):
    h = hashlib.sha256()
    with Path(path).open('rb') as f:
        for chunk in iter(lambda: f.read(1048576), b''):
            h.update(chunk)
    return h.hexdigest()


def validate_build(run, job, artifact, manifest):
    pin = manifest['build']
    require(run['id'] == pin['run'] and run['head_sha'] == SOURCE and run['run_attempt'] == pin['attempt'] and
            run['status'] == 'completed' and run['path'] == '.github/workflows/direct-web-share-focus.yml' and
            run['head_branch'] == 'codex/android-share-focus-integration-1203', 'Original run differs')
    require(job['id'] == pin['job'] and job['run_id'] == pin['run'] and job['run_attempt'] == pin['attempt'] and
            job['head_sha'] == SOURCE and job['name'] == 'build' and job['status'] == 'completed' and
            job['conclusion'] == 'success', 'Original successful build differs')
    require(artifact['id'] == pin['artifact'] and artifact['size_in_bytes'] == pin['bytes'] and
            artifact['digest'] == pin['digest'] and artifact['expired'] is False and
            artifact['name'] == 'web-share-focus-apks-' + SOURCE and
            artifact['workflow_run']['id'] == pin['run'] and artifact['workflow_run']['head_sha'] == SOURCE and
            job['started_at'] <= artifact['created_at'] <= artifact['updated_at'] <= job['completed_at'],
            'Artifact does not bind original build interval')


def extract_apks(archive_path, output, pin):
    require(archive_path.stat().st_size == pin['bytes'] and 'sha256:' + digest(archive_path) == pin['digest'],
            'Original APK ZIP digest/size mismatch')
    output.mkdir()
    with zipfile.ZipFile(archive_path) as archive:
        names = archive.namelist()
        require(len(names) == len(set(names)), 'Duplicate APK ZIP entry')
        apk_names = [n for n in names if n.endswith('.apk')]
        require(len(apk_names) == 2, 'Fixed ZIP must contain exactly two APKs')
        chosen = []
        for suffix in ('-debug.apk', '-androidTest.apk'):
            found = [n for n in apk_names if n.endswith(suffix)]
            require(len(found) == 1, 'APK role ambiguous')
            member = archive.getinfo(found[0])
            require(0 < member.file_size < 200_000_000 and not (member.external_attr >> 16 & 0o170000) == 0o120000,
                    'APK size/symlink invalid')
            # Never extract original paths; no ZIP traversal or unrelated archive contents.
            target = output / Path(found[0]).name
            with archive.open(member) as src, target.open('wb') as dst:
                for chunk in iter(lambda: src.read(1048576), b''):
                    dst.write(chunk)
            chosen.append(target)
    return chosen


def acquire(manifest, output):
    require(os.environ.get('GITHUB_ACTIONS') == 'true', 'Artifact acquisition is GitHub-only')
    def api(suffix):
        return json.loads(subprocess.check_output(['gh','api',f'repos/{REPO}/actions/' + suffix], timeout=60,
                                                  stderr=subprocess.DEVNULL))
    pin = manifest['build']
    run = api(f'runs/{pin["run"]}/attempts/{pin["attempt"]}')
    job = api(f'jobs/{pin["job"]}')
    artifact = api(f'artifacts/{pin["artifact"]}')
    validate_build(run, job, artifact, manifest)
    (output / 'fixed-build.json').write_text(json.dumps({'run':run,'build':job,'artifact':artifact},indent=2))
    zip_path = output / 'source-apks.zip'
    # Signed redirect errors are not printed. One bounded transfer, no retry.
    with zip_path.open('wb') as dst:
        result = subprocess.run(['gh','api','--allow-escape-sequences',f'repos/{REPO}/actions/artifacts/{pin["artifact"]}/zip'],
                                stdout=dst, stderr=subprocess.DEVNULL, timeout=300)
    require(result.returncode == 0, 'Fixed artifact download failed')
    apks = extract_apks(zip_path, output / 'apks', pin)
    aapt = Path(os.environ['ANDROID_HOME']) / 'build-tools/35.0.0/aapt'
    signer = aapt.parent / 'apksigner'
    entries = {}
    for apk, package in zip(apks, (PACKAGE, PACKAGE + '.test')):
        badging = subprocess.check_output([str(aapt),'dump','badging',str(apk)], text=True, timeout=30)
        require(re.findall(r"^package: name='([^']+)'",badging,re.M) == [package], 'APK package differs')
        signature = subprocess.check_output([str(signer),'verify','--print-certs',str(apk)],text=True,timeout=30)
        certs = re.findall(r'^Signer #\d+ certificate SHA-256 digest: ([a-f0-9]{64})$',signature,re.M)
        require(len(certs) == 1, 'APK signature verification incomplete')
        entries[package] = {'file':apk.name,'bytes':apk.stat().st_size,'sha256':digest(apk),'certificate':certs[0]}
    require(len({x['certificate'] for x in entries.values()}) == 1, 'App/test signature mismatch')
    receipt = {'verified':True,'build':pin,'apks':entries}
    (output / 'acquisition.json').write_text(json.dumps(receipt,indent=2))
    zip_path.unlink()  # hash retained; do not re-upload the 95MB APK artifact.
    return receipt


def download_provider(output):
    require(os.environ.get('GITHUB_ACTIONS') == 'true', 'Provider acquisition is GitHub-only')
    archive_path = output / 'provider.zip'
    deadline = time.monotonic() + 600
    with urllib.request.urlopen(URL, timeout=60) as src, archive_path.open('wb') as dst:
        total = 0
        while chunk := src.read(1048576):
            total += len(chunk)
            require(total <= 1_500_000_000 and time.monotonic() < deadline, 'Public archive cap/deadline')
            dst.write(chunk)
    provider = output / 'SystemWebView.apk'
    with zipfile.ZipFile(archive_path) as archive:
        require(archive.namelist().count(ENTRY) == 1 and archive.getinfo(ENTRY).file_size == APK_SIZE, 'Provider entry differs')
        with archive.open(ENTRY) as src, provider.open('wb') as dst:
            for chunk in iter(lambda: src.read(1048576), b''):
                dst.write(chunk)
    archive_path.unlink()
    require(provider.stat().st_size == APK_SIZE and digest(provider) == APK_SHA, 'Provider pin mismatch')


def payload(path):
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(len(names) == len(set(names)), 'Duplicate provider ZIP entry')
        signature = re.compile(r'META-INF/(?:MANIFEST\.MF|[^/]+\.(?:SF|RSA|DSA|EC))', re.I)
        result = {}
        for name in names:
            if not signature.fullmatch(name):
                h = hashlib.sha256()
                with archive.open(name) as src:
                    for chunk in iter(lambda: src.read(1048576), b''):
                        h.update(chunk)
                result[name] = h.hexdigest()
        return result


PROVIDER_DIAGNOSTIC_CAP = 16 * 1024
STOCK_APK_CAP = 512 * 1024 * 1024
STOCK_PATH = re.compile(r'/(?:product/app|system/app|system/product/app)/[A-Za-z0-9_./-]+\.apk')


class ProviderSetupTrace:
    """Fixed fields only; no command text, URLs, public-key bytes, or arbitrary stderr."""
    def __init__(self, output):
        self.path = output / 'provider-install-diagnostic.json'
        self.started = time.monotonic()
        self.data = {'schema':1, 'status':'incomplete', 'phase':'not-started', 'steps':[],
                     'receiptCapBytes':PROVIDER_DIAGNOSTIC_CAP, 'actionRetries':0}

    def save(self):
        encoded = json.dumps(self.data, indent=2) + '\n'
        require(len(encoded.encode()) <= PROVIDER_DIAGNOSTIC_CAP, 'Provider diagnostic cap')
        self.path.write_text(encoded)

    @contextmanager
    def step(self, phase):
        require(len(self.data['steps']) < 16, 'Provider diagnostic step cap')
        entry = {'phase':phase, 'status':'started', 'elapsedMs':round((time.monotonic()-self.started)*1000)}
        self.data['phase'] = phase
        self.data['steps'].append(entry)
        self.save()
        start = time.monotonic()
        try:
            yield entry
        except BaseException as error:
            entry.update(status='failed', errorType=type(error).__name__)
            if isinstance(error, subprocess.CalledProcessError):
                entry['exitCode'] = error.returncode
                for key in ('stdout','stderr'):
                    value = getattr(error,key,None)
                    if value is not None:
                        entry[key+'Bytes'] = len(value.encode() if isinstance(value,str) else value)
            if isinstance(error, subprocess.TimeoutExpired):
                entry['timedOut'] = True
            entry['durationMs'] = round((time.monotonic()-start)*1000)
            self.data['status'] = 'failed'
            try:
                self.save()
            except Exception:
                pass  # Never replace the original transport/signature/install failure.
            raise
        else:
            entry.update(status='completed', durationMs=round((time.monotonic()-start)*1000))
            self.save()


def copy_stock(run, stock_path, output_path, expected_size, entry):
    """One exec-out transfer, same mechanism as e107. No pull fallback or copy retry."""
    require(len(stock_path) <= 512 and STOCK_PATH.fullmatch(stock_path) and '..' not in Path(stock_path).parts,
            'Stock APK path not in system image')
    require(type(expected_size) is int and 0 < expected_size <= STOCK_APK_CAP, 'Stock size outside cap')
    entry.update(expectedBytes=expected_size, transport='adb_exec_out_cat', exitCode=None,
                 stderrBytes=0, stderrTruncated=False, stderrDeviceOffline=False)
    with output_path.open('wb') as dst, tempfile.TemporaryFile() as stderr:
        try:
            result = run('exec-out','cat',stock_path,stdout=dst,stderr=stderr)
            entry['exitCode'] = result.returncode
        except subprocess.CalledProcessError as error:
            entry['exitCode'] = error.returncode
            raise
        finally:
            size = stderr.seek(0,2)
            stderr.seek(0)
            retained = stderr.read(4096)
            entry.update(stderrBytes=size, stderrTruncated=size>4096,
                         stderrDeviceOffline=b'device offline' in retained.lower())
            entry['bytes'] = output_path.stat().st_size
            if entry['bytes'] <= STOCK_APK_CAP:
                entry.update(sha256=digest(output_path), zipEndPresent=zipfile.is_zipfile(output_path))
    require(entry['exitCode'] == 0 and entry['stderrBytes'] == 0 and entry['bytes'] == expected_size,
            'Stock transfer incomplete; no signature/install attempted')


def stock_integrity(path, expected_size, entry):
    size = path.stat().st_size
    entry.update(bytes=size, expectedBytes=expected_size, sizeMatches=size==expected_size,
                 sha256=digest(path), zipEndPresent=zipfile.is_zipfile(path))
    require(0 < size == expected_size <= STOCK_APK_CAP and entry['zipEndPresent'],
            'Stock APK empty/truncated/invalid ZIP')
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        entry['zipEntries'] = len(names)
        require(names and len(names) == len(set(names)) and 'AndroidManifest.xml' in names,
                'Stock APK ZIP structure invalid')


def verify_certificate(signer, path, expected, entry):
    result = subprocess.run([str(signer),'verify','--print-certs',str(path)],
                            capture_output=True,text=True,timeout=60)
    entry.update(exitCode=result.returncode, stdoutBytes=len(result.stdout.encode()),
                 stderrBytes=len(result.stderr.encode()),
                 malformedApk='Malformed APK' in result.stderr,
                 zipEndMissing='ZIP End of Central Directory record not found' in result.stderr)
    result.check_returncode()
    require(entry['stdoutBytes'] <= 16*1024 and entry['stderrBytes'] <= 16*1024, 'Certificate output cap')
    entry['certificateMatched'] = re.findall(r'^Signer #\d+ certificate SHA-256 digest: ([a-f0-9]{64})$', result.stdout, re.M) == [expected]
    require(entry['certificateMatched'], 'Provider certificate differs')


def install_provider(run, output):
    trace = ProviderSetupTrace(output)
    provider = output / 'SystemWebView.apk'
    signer = Path(os.environ['ANDROID_HOME']) / 'build-tools/35.0.0/apksigner'
    with trace.step('upstream-bytes') as entry:
        entry.update(bytes=provider.stat().st_size, sha256=digest(provider))
        require(entry['bytes'] == APK_SIZE and entry['sha256'] == APK_SHA, 'Provider changed since download')
    with trace.step('upstream-certificate') as entry:
        verify_certificate(signer, provider, CERT_SHA, entry)
    with trace.step('stock-path') as entry:
        paths = run('shell','pm','path','com.android.webview',capture_output=True).stdout.strip().splitlines()
        require(len(paths) == 1 and paths[0].startswith('package:'), 'Ambiguous stock provider path')
        stock_path = paths[0][8:]
        require(len(stock_path) <= 512 and STOCK_PATH.fullmatch(stock_path) and '..' not in Path(stock_path).parts, 'Not a fresh system provider')
        entry['systemImagePath'] = stock_path
    with trace.step('stock-size-read') as entry:
        value = run('shell','stat','-c','%s',stock_path,capture_output=True,timeout=15).stdout.strip()
        require(re.fullmatch('[0-9]{1,10}',value), 'Unknown stock file size')
        expected_size = int(value)
        require(0 < expected_size <= STOCK_APK_CAP, 'Stock size outside cap')
        entry['bytes'] = expected_size
    stock = output / 'StockWebView.apk'
    with trace.step('stock-copy') as entry:
        copy_stock(run,stock_path,stock,expected_size,entry)
    with trace.step('stock-integrity') as entry:
        stock_integrity(stock,expected_size,entry)
    with trace.step('stock-certificate') as entry:
        verify_certificate(signer,stock,AOSP_CERT,entry)
    with trace.step('public-test-material') as entry:
        for name, pin in PUBLIC_TEST_FILES.items():
            url = 'https://android.googlesource.com/platform/build/+/refs/tags/android-15.0.0_r1/target/product/security/' + name + '?format=TEXT'
            with urllib.request.urlopen(url,timeout=60) as response:
                data = base64.b64decode(response.read(64*1024),validate=True)
            require(hashlib.sha256(data).hexdigest() == pin, 'Public test key pin mismatch')
            (output / name).write_bytes(data)
        entry['pinsVerified'] = len(PUBLIC_TEST_FILES)
    signed = output / 'EmulatorWebView.apk'
    with trace.step('sign') as entry:
        subprocess.run([str(signer),'sign','--key',str(output/'testkey.pk8'),'--cert',str(output/'testkey.x509.pem'),
                        '--out',str(signed),str(provider)],check=True,timeout=180,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        entry.update(bytes=signed.stat().st_size, sha256=digest(signed))
    with trace.step('payload-equality') as entry:
        before, after = payload(provider), payload(signed)
        entry.update(payloadEntriesCompared=len(before), payloadUnchanged=before==after)
        require(before == after and bool(before), 'Non-signature provider payload changed')
    with trace.step('signed-certificate') as entry:
        verify_certificate(signer,signed,AOSP_CERT,entry)
    with trace.step('install') as entry:
        result = run('install','-r',str(signed),capture_output=True)
        lines = result.stdout.strip().splitlines()
        entry.update(exitCode=result.returncode, stdoutBytes=len(result.stdout.encode()),
                     stderrBytes=len(result.stderr.encode()), success=bool(lines) and lines[-1]=='Success' and lines.count('Success')==1)
        require(entry['success'], 'Provider install failed')
    with trace.step('select-provider') as entry:
        result = run('shell','cmd','webviewupdate','set-webview-implementation','com.android.webview',capture_output=True)
        entry['exitCode'] = result.returncode
    trace.data['status'] = 'completed'
    trace.save()
    return {'originalSha256':APK_SHA,'upstreamCertificate':CERT_SHA,'signedSha256':digest(signed),
            'publicAospTestCertificate':AOSP_CERT,'payloadEntriesCompared':len(before),'payloadUnchanged':True}
