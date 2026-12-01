'use strict';
// Separately versioned, artifact-only candidate. No endpoint registration,
// capability grant, durable floor commit or product handler admission.
const {verify} = require('node:crypto');
const {parseProfileJSON} = require('../profile-json.cjs');
const {verifyProfileBytes} = require('../profile-verifier.cjs');
const {loadCandidate, digest} = require('./package.cjs');
const DOMAIN = 'woow.native-workspace.joint-release.v1';
const PROFILE_SCHEMA = '20261201-signed-profile-schema-3';
const POLICY = 'woow.native-workspace.core.v1.2';
const SOURCES = ['bootstrap.mjs','file-fetch.mjs','renderer-client.mjs'];
// Artifact provenance only, never a native operation/session authorization.
const artifacts = new WeakSet();
const isJointArtifact = value => artifacts.has(value);
const fail = () => { throw Object.assign(new Error('JOINT_RELEASE_UNVERIFIED'), {code:'JOINT_RELEASE_UNVERIFIED'}); };
const exact = (v, names) => v && Object.getPrototypeOf(v) === Object.prototype &&
  JSON.stringify(Object.keys(v).sort()) === JSON.stringify([...names].sort());
const integer = (v, minimum = 0) => Number.isSafeInteger(v) && v >= minimum;
const hash = v => typeof v === 'string' && /^[a-f0-9]{64}$/.test(v);
function owned(v, limit) {
  if (!Buffer.isBuffer(v) || v.length > limit || v.buffer instanceof SharedArrayBuffer) fail();
  return Buffer.from(v);
}
function decode(text, limit) {
  if (typeof text !== 'string' || text.length > 4 * Math.ceil(limit / 3) ||
      !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(text)) fail();
  const b = Buffer.from(text,'base64');
  if (b.length > limit || b.toString('base64') !== text) fail();
  return b;
}
function identifier(v) {
  return typeof v === 'string' && v.length > 0 && v.isWellFormed() &&
    Buffer.byteLength(v) <= 256 && !/[\x00-\x1f\x7f]/.test(v);
}
function capture(value) {
  if (!value || value.active !== true || value.selected !== true ||
      !integer(value.generation) || !integer(value.revision) || !integer(value.expiresAtMs) ||
      !identifier(value.sessionId) || !identifier(value.environmentId) || value.kind !== 'session' ||
      value.via !== 'bearer' || !Array.isArray(value.scopes) || !value.scopes.includes('client') ||
      value.scopes.some(s => !['client','admin'].includes(s)) || new Set(value.scopes).size !== value.scopes.length) fail();
  const url = new URL(value.origin);
  if (url.protocol !== 'https:' || url.origin !== value.origin) fail();
  return Object.freeze({origin:value.origin,environmentId:value.environmentId,sessionId:value.sessionId,
    generation:value.generation,revision:value.revision,expiresAtMs:value.expiresAtMs,
    kind:value.kind,via:value.via,scopes:Object.freeze([...value.scopes].sort())});
}
function validate(p) {
  if (!exact(p,['domain','manifestVersion','releaseCounter','expiresAtMs','serverBundleSHA256','routePolicy',
    'deployment','package','profile','fullWorkspace','operations']) || p.domain !== DOMAIN || p.manifestVersion !== 1 ||
    !integer(p.releaseCounter,1) || !integer(p.expiresAtMs) || !hash(p.serverBundleSHA256) || p.routePolicy !== POLICY ||
    p.fullWorkspace !== false || !Array.isArray(p.operations) || p.operations.length ||
    !exact(p.deployment,['origin','environmentId']) || !identifier(p.deployment.environmentId) ||
    !exact(p.package,['envelopeBytes','envelopeSHA256','manifestBytes','manifestSHA256']) ||
    !integer(p.package.envelopeBytes,1) || p.package.envelopeBytes > 8192 || !hash(p.package.envelopeSHA256) ||
    !integer(p.package.manifestBytes,1) || p.package.manifestBytes > 262144 || !hash(p.package.manifestSHA256) ||
    !exact(p.profile,['schemaRevision','keyId','payloadBytes','payloadSHA256','bootstrapMode']) ||
    p.profile.schemaRevision !== PROFILE_SCHEMA || typeof p.profile.keyId !== 'string' ||
    !/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(p.profile.keyId) || !integer(p.profile.payloadBytes,1) ||
    p.profile.payloadBytes > 32768 || !hash(p.profile.payloadSHA256) ||
    !['source-modules','classic-iife'].includes(p.profile.bootstrapMode)) fail();
  const url = new URL(p.deployment.origin);
  if (url.protocol !== 'https:' || url.origin !== p.deployment.origin) fail();
}
/** Native-only inputs: keys, binding, clock, floor and selected bundle/mode.
 * Readers are synchronous authoritative callbacks, never renderer functions.
 * Output is a bounded code snapshot, NOT a reusable session authorization.
 */
function verifyJointRelease(input) {
  try { return checked(input); } catch { fail(); }
}
function checked({jointEnvelopeBytes,packageEnvelopeBytes,manifestBytes,profileDocumentBytes,assetBytes,bootstrapBytes,
  readAsset,trustedKeys,expectedServerBundleSHA256,requiredBootstrapMode,readBinding,readMinimumReleaseCounter,clock}) {
  if (!(trustedKeys instanceof Map) || !hash(expectedServerBundleSHA256) ||
      !['source-modules','classic-iife'].includes(requiredBootstrapMode) || typeof readAsset !== 'function' ||
      typeof readBinding !== 'function' || typeof readMinimumReleaseCounter !== 'function' || typeof clock !== 'function') fail();
  const keys = new Map(trustedKeys);
  const joint = owned(jointEnvelopeBytes,8192), e = parseProfileJSON(joint,8192);
  if (!exact(e,['v','algorithm','keyId','payloadBase64','signatureBase64']) || e.v !== 1 || e.algorithm !== 'Ed25519' ||
      typeof e.keyId !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(e.keyId)) fail();
  const key = keys.get(e.keyId), raw = decode(e.payloadBase64,4096), signature = decode(e.signatureBase64,64);
  if (key?.type !== 'public' || key.asymmetricKeyType !== 'ed25519' || signature.length !== 64 ||
      !verify(null,raw,key,signature)) fail();
  const p = parseProfileJSON(raw,4096); validate(p);
  if (p.serverBundleSHA256 !== expectedServerBundleSHA256 || p.profile.bootstrapMode !== requiredBootstrapMode) fail();
  // Floor/binding reads may perform I/O. Always read time after them.
  const floor = readMinimumReleaseCounter(), binding = capture(readBinding()), now = clock();
  if (!integer(floor,1) || !integer(now) || p.releaseCounter < floor || p.expiresAtMs <= now ||
      binding.expiresAtMs <= now || p.deployment.origin !== binding.origin ||
      p.deployment.environmentId !== binding.environmentId) fail();
  const envelope = owned(packageEnvelopeBytes,8192), manifest = owned(manifestBytes,262144);
  if (envelope.length !== p.package.envelopeBytes || digest(envelope) !== p.package.envelopeSHA256 ||
      manifest.length !== p.package.manifestBytes || digest(manifest) !== p.package.manifestSHA256) fail();
  const document = owned(profileDocumentBytes,49152), doc = parseProfileJSON(document,49152);
  // Decode only after parsing raw bytes; the legacy verifier still independently
  // validates its signature, duplicate keys, closed objects and source hashes.
  if (doc?.signed?.keyId !== p.profile.keyId) fail();
  const profileRaw = decode(doc.signed.payloadBase64,32768);
  if (profileRaw.length !== p.profile.payloadBytes || digest(profileRaw) !== p.profile.payloadSHA256) fail();
  const sources = Object.fromEntries(SOURCES.map(n => [n,owned(assetBytes?.[n],2097152)]));
  const classic = requiredBootstrapMode === 'classic-iife' ? owned(bootstrapBytes,65536) : undefined;
  if (requiredBootstrapMode === 'source-modules' && bootstrapBytes !== undefined) fail();
  const verified = verifyProfileBytes({documentBytes:document,trustedKeys:keys,session:binding,origin:binding.origin,
    minimumReleaseCounter:floor,requiredBootstrapMode,assetBytes:sources,bootstrapBytes:classic,now});
  const legacy = parseProfileJSON(profileRaw,32768);
  if (legacy.releaseCounter !== p.releaseCounter || legacy.expiresAtMs !== p.expiresAtMs ||
      legacy.serverBundleSHA256 !== p.serverBundleSHA256 || legacy.routePolicy !== p.routePolicy) fail();
  const release = loadCandidate({envelopeBytes:envelope,manifestBytes:manifest,readAsset,trustedKeys:keys,
    minimumReleaseCounter:floor,serverBundleSHA256:expectedServerBundleSHA256,now});
  if (release.releaseCounter !== p.releaseCounter || release.expiresAtMs !== p.expiresAtMs) fail();
  const candidate = parseProfileJSON(manifest,262144);
  if (candidate.routePolicy.id !== p.routePolicy) fail();
  const lastFloor = readMinimumReleaseCounter(), lastBinding = capture(readBinding()), lastTime = clock();
  if (!integer(lastFloor,1) || lastFloor < floor || p.releaseCounter < lastFloor ||
      JSON.stringify(lastBinding) !== JSON.stringify(binding) || !integer(lastTime) || lastTime < now ||
      lastTime >= p.expiresAtMs || lastTime >= binding.expiresAtMs) fail();
  // Snapshot copies are data only. No proof brand accepted by endpoint.cjs or
  // the profile owner: a native joint owner and durable admission are still due.
  const artifact = Object.freeze({jointId:digest(joint),releaseId:release.id,profilePayloadSHA256:digest(profileRaw),
    releaseCounter:p.releaseCounter,expiresAtMs:p.expiresAtMs,serverBundleSHA256:p.serverBundleSHA256,
    origin:binding.origin,environmentId:binding.environmentId,routePolicy:p.routePolicy,
    bootstrapMode:requiredBootstrapMode,fileCount:release.fileCount,sourceHead:release.sourceHead,
    fullWorkspace:false,operations:Object.freeze([]),productEnabled:false,runtimeAttestation:false,
    reusableSessionAuthorization:false,verifiedAtMs:lastTime,
    jointEnvelope:() => Buffer.from(joint),packageEnvelope:() => Buffer.from(envelope),
    profileDocument:() => Buffer.from(document),manifest:release.manifest,asset:release.asset,
    source:name => Object.hasOwn(sources,name) ? Buffer.from(sources[name]) : null,
    bootstrap:() => classic ? Buffer.from(classic) : null,
    bootstrapGlobalName:verified.bootstrap?.globalName ?? null});
  artifacts.add(artifact);
  return artifact;
}
module.exports = {DOMAIN,PROFILE_SCHEMA,verifyJointRelease,isJointArtifact};
