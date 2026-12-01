'use strict';
// Independent, default-disabled candidate package contract. Does not extend the
// existing mobile profile-v3 wire or authorize any workspace operation.
const fs = require('node:fs');
const {createHash, sign, verify} = require('node:crypto');
const {parseProfileJSON} = require('../profile-json.cjs');
const MAX_MANIFEST = 256 * 1024, MAX_ASSET = 16 * 1024 * 1024, MAX_TOTAL = 64 * 1024 * 1024;
const DOMAIN = 'woow.native-workspace.release-package.v1';
const digest = data => createHash('sha256').update(data).digest('hex');
const fail = () => { throw Object.assign(new Error('RELEASE_UNVERIFIED'), {code: 'RELEASE_UNVERIFIED'}); };
const exact = (v, keys) => v && Object.getPrototypeOf(v) === Object.prototype &&
  JSON.stringify(Object.keys(v).sort()) === JSON.stringify([...keys].sort());
const hash = v => typeof v === 'string' && /^[a-f0-9]{64}$/.test(v);
const integer = (v, min, max) => Number.isSafeInteger(v) && v >= min && v <= max;
function assetPath(name) {
  if (typeof name !== 'string' || !/^[A-Za-z0-9._/-]{1,240}$/.test(name) ||
      name.split('/').some(p => ['', '.', '..'].includes(p))) fail();
  return name.split('/');
}
function owned(data, maximum) {
  if (!Buffer.isBuffer(data) || data.length > maximum || data.buffer instanceof SharedArrayBuffer) fail();
  return Buffer.from(data);
}
function json(data, maximum) {
  try { return parseProfileJSON(data, maximum); } catch { fail(); }
}
function validateManifest(bytes) {
  const m = json(bytes, MAX_MANIFEST);
  if (!exact(m, ['buildEvidenceSha256','buildRevision','dependencyInventorySource','document','entry',
    'fullWorkspace','limitations','messageInvokeRevision','productEnabled','purpose','revision','routePolicy',
    'signedProfile','sourceHead','sourceOverlays','webArtifactCount','files','outputDependencies']) ||
    m.revision !== '20261201-workspace-test-input-2' || m.buildRevision !== '20261201-native-entry-build-2' ||
    m.fullWorkspace !== false || m.productEnabled !== false || m.signedProfile !== null ||
    typeof m.sourceHead !== 'string' || !/^[a-f0-9]{40}$/.test(m.sourceHead) || !hash(m.buildEvidenceSha256) ||
    m.messageInvokeRevision !== '20261201-message-invoke-2' ||
    !exact(m.routePolicy, ['id','sha256']) || m.routePolicy.id !== 'woow.native-workspace.core.v1.2' ||
    !hash(m.routePolicy.sha256) || !m.files || Object.getPrototypeOf(m.files) !== Object.prototype ||
    !integer(Object.keys(m.files).length, 1, 512) || m.webArtifactCount !== Object.keys(m.files).length - 1 ||
    !Object.hasOwn(m.files, m.document) || m.document !== 'web/index.html' ||
    typeof m.entry !== 'string' || !Object.hasOwn(m.files, m.entry) || !m.entry.startsWith('web/assets/') ||
    !Object.hasOwn(m.files, 'native/message-invoke.js') || !Array.isArray(m.limitations) ||
    !m.limitations.length || m.limitations.some(v => typeof v !== 'string')) fail();
  let total = 0;
  for (const [name, d] of Object.entries(m.files)) {
    assetPath(name);
    if ((!name.startsWith('web/') && name !== 'native/message-invoke.js') ||
        !exact(d, ['bytes','sha256']) || !integer(d.bytes, 0, MAX_ASSET) || !hash(d.sha256)) fail();
    total += d.bytes;
    if (total > MAX_TOTAL) fail();
  }
  const graph = m.outputDependencies;
  if (!graph || Object.getPrototypeOf(graph) !== Object.prototype || !Object.hasOwn(graph, m.entry.slice(4))) fail();
  for (const [name, edges] of Object.entries(graph)) {
    assetPath(name);
    if (!Object.hasOwn(m.files, 'web/' + name) || !exact(edges, ['imports','dynamicImports','css','assets'])) fail();
    for (const refs of Object.values(edges)) {
      if (!Array.isArray(refs) || refs.length > 512 || new Set(refs).size !== refs.length) fail();
      for (const ref of refs) {
        assetPath(ref);
        if (!Object.hasOwn(m.files, 'web/' + ref)) fail();
      }
    }
  }
  return m;
}
// Linux deployment reader: hold each directory descriptor; refuse symlinks at
// every component and reject a FIFO/device/oversized file before reading it.
function directoryReader(directory) {
  if (process.platform !== 'linux') fail();
  const C = fs.constants;
  const root = fs.openSync(directory, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW);
  let closed = false;
  return {
    read(name, maximum) {
      if (closed) fail();
      const parts = assetPath(name), held = [];
      let parent = root;
      try {
        for (const part of parts.slice(0, -1)) {
          parent = fs.openSync(`/proc/self/fd/${parent}/${part}`, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW);
          held.push(parent);
        }
        const fd = fs.openSync(`/proc/self/fd/${parent}/${parts.at(-1)}`, C.O_RDONLY | C.O_NOFOLLOW | C.O_NONBLOCK);
        held.push(fd);
        const stat = fs.fstatSync(fd);
        if (!stat.isFile() || !integer(stat.size, 0, maximum)) fail();
        const out = Buffer.alloc(stat.size);
        let at = 0;
        while (at < out.length) {
          const n = fs.readSync(fd, out, at, out.length - at, null);
          if (!n) fail();
          at += n;
        }
        if (fs.readSync(fd, Buffer.alloc(1), 0, 1, null) !== 0) fail();
        return out;
      } finally { for (const fd of held.reverse()) fs.closeSync(fd); }
    },
    close() { if (!closed) { closed = true; fs.closeSync(root); } },
  };
}
function snapshot(manifestBytes, readAsset) {
  const bytes = owned(manifestBytes, MAX_MANIFEST), manifest = validateManifest(bytes), files = new Map();
  for (const [name, d] of Object.entries(manifest.files)) {
    const data = owned(readAsset(name, d.bytes), d.bytes);
    if (data.length !== d.bytes || digest(data) !== d.sha256) fail();
    files.set(name, data);
  }
  return {bytes, manifest, files};
}
function validatePayload(p, now, minimumReleaseCounter, serverBundleSHA256) {
  if (!exact(p, ['domain','manifestVersion','releaseCounter','expiresAtMs','serverBundleSHA256','manifest',
    'fullWorkspace','operations']) || p.domain !== DOMAIN || p.manifestVersion !== 1 ||
    !integer(now, 0, Number.MAX_SAFE_INTEGER) || !integer(minimumReleaseCounter, 1, Number.MAX_SAFE_INTEGER) ||
    !integer(p.releaseCounter, minimumReleaseCounter, Number.MAX_SAFE_INTEGER) ||
    !integer(p.expiresAtMs, now + 1, Number.MAX_SAFE_INTEGER) || !hash(serverBundleSHA256) ||
    p.serverBundleSHA256 !== serverBundleSHA256 || !exact(p.manifest, ['name','bytes','sha256']) ||
    p.manifest.name !== 'candidate.json' || !integer(p.manifest.bytes, 1, MAX_MANIFEST) ||
    !hash(p.manifest.sha256) || p.fullWorkspace !== false || !Array.isArray(p.operations) || p.operations.length) fail();
}
// Offline/CI only. The service reader never calls this or receives a private key.
function signCandidate({manifestBytes, readAsset, keyId, privateKey, releaseCounter, expiresAtMs,
  serverBundleSHA256, now = Date.now()}) {
  if (typeof keyId !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(keyId) ||
      privateKey?.type !== 'private' || privateKey.asymmetricKeyType !== 'ed25519') fail();
  const s = snapshot(manifestBytes, readAsset);
  const payload = {domain: DOMAIN, manifestVersion: 1, releaseCounter, expiresAtMs, serverBundleSHA256,
    manifest: {name: 'candidate.json', bytes: s.bytes.length, sha256: digest(s.bytes)}, fullWorkspace: false, operations: []};
  validatePayload(payload, now, 1, serverBundleSHA256);
  const raw = Buffer.from(JSON.stringify(payload));
  return Buffer.from(JSON.stringify({v: 1, algorithm: 'Ed25519', keyId, payloadBase64: raw.toString('base64'),
    signatureBase64: sign(null, raw, privateKey).toString('base64')}));
}
function decode(text, max) {
  if (typeof text !== 'string' || text.length > 4 * Math.ceil(max / 3) ||
      !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(text)) fail();
  const b = Buffer.from(text, 'base64');
  if (b.length > max || b.toString('base64') !== text) fail();
  return b;
}
const releases = new WeakSet();
function isVerifiedRelease(value) { return releases.has(value); }
function loadCandidate({envelopeBytes, manifestBytes, readAsset, trustedKeys, minimumReleaseCounter,
  serverBundleSHA256, now = Date.now()}) {
  const envelope = owned(envelopeBytes, 8192), e = json(envelope, 8192);
  if (!exact(e, ['v','algorithm','keyId','payloadBase64','signatureBase64']) || e.v !== 1 || e.algorithm !== 'Ed25519' ||
      typeof e.keyId !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(e.keyId) || !(trustedKeys instanceof Map)) fail();
  const key = trustedKeys.get(e.keyId), raw = decode(e.payloadBase64, 4096), signature = decode(e.signatureBase64, 64);
  if (key?.type !== 'public' || key.asymmetricKeyType !== 'ed25519' || signature.length !== 64 ||
      !verify(null, raw, key, signature)) fail();
  const payload = json(raw, 4096);
  validatePayload(payload, now, minimumReleaseCounter, serverBundleSHA256);
  const manifestCopy = owned(manifestBytes, MAX_MANIFEST);
  if (manifestCopy.length !== payload.manifest.bytes || digest(manifestCopy) !== payload.manifest.sha256) fail();
  const s = snapshot(manifestCopy, readAsset);
  // Owned bytes never escape. Disk changes after verification cannot change a
  // served asset. No arbitrary path lookup, content rewrite or lazy disk fetch.
  const release = Object.freeze({id: digest(envelope), releaseCounter: payload.releaseCounter,
    expiresAtMs: payload.expiresAtMs, serverBundleSHA256, sourceHead: s.manifest.sourceHead,
    fileCount: s.files.size, fullWorkspace: false, operations: Object.freeze([]),
    envelope: () => Buffer.from(envelope), manifest: () => Buffer.from(s.bytes),
    asset: name => s.files.has(name) ? Buffer.from(s.files.get(name)) : null});
  releases.add(release);
  return release;
}
module.exports = {DOMAIN, digest, directoryReader, signCandidate, loadCandidate, isVerifiedRelease};
