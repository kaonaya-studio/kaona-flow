// The shared local-transfer module is an identical copy in every app: it must match its manifest.
// After a deliberate change: node scripts/sync-lan.mjs --write, then copy it to the other apps.
import test from 'node:test';
import assert from 'node:assert/strict';
import { check } from '../scripts/sync-lan.mjs';

test('shared lan module: every file matches the manifest', () => {
  assert.deepEqual(check(), []);
});
