'use strict';
// Test-only fixture: imports HA's already verified public reference source.
// Its Ed25519 signing key exists only in this process, and is never exported.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const [source, staged, vectors, output] = process.argv.slice(2);
if (!source || !staged || !vectors || !output) throw Error('source staged vectors output required');
const {createFixture} = require(path.join(source, 'frontend/native/release/joint-fixture.cjs'));
const hash = b => crypto.createHash('sha256').update(b).digest('hex');
const manifestBytes = fs.readFileSync(path.join(staged, 'candidate.json'));
const vectorBytes = fs.readFileSync(vectors);
if (hash(manifestBytes) !== '86d3bc8f80c0be1ee5c0cf46f9c51e480804b0fcc80b3b72e6d3a8b737fef30f' ||
    hash(vectorBytes) !== '8ecbf65a3737080ee0eced62497624237a9911bafbcd6950841f44fab0fb5268') throw Error('unexpected input');
const defaults = JSON.parse(vectorBytes).defaults;
const manifest = JSON.parse(manifestBytes);
const assets = Object.fromEntries(Object.keys(manifest.files).map(n => {
  if (!/^[A-Za-z0-9._/-]+$/.test(n) || n.split('/').some(p => !p || p === '.' || p === '..')) throw Error('path');
  const bytes = fs.readFileSync(path.join(staged, n)), spec = manifest.files[n];
  if (bytes.length !== spec.bytes || hash(bytes) !== spec.sha256) throw Error('asset mismatch');
  return [n, bytes];
}));
if (Object.keys(assets).length !== 284) throw Error('asset count');
const sourceBytes = Object.fromEntries(Object.entries(defaults.assetsBase64).map(([n,b]) => [n, Buffer.from(b,'base64')]));
const bootstrapBytes = Buffer.from(defaults.bootstrapBase64, 'base64');
const fixture = createFixture({assets, manifestBytes, sourceBytes, bootstrapBytes});
const origin = 'https://ha-revision2-fixture.invalid';
const joint = fixture.signPayload({...fixture.jointPayload(), deployment:{origin,environmentId:fixture.binding.environmentId}});
const {filesBase64, ...portable} = fixture.portable;
portable.jointEnvelopeBase64 = joint.toString('base64');
portable.binding.origin = origin;
fs.writeFileSync(output, JSON.stringify({revision:'20261201-revision2-joint-test-1',
  keyId:fixture.keyId, publicKeySPKIBase64:fixture.publicKeySPKIBase64, ...portable}));
