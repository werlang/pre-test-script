'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createLaunchGate } = require('./lib/launch-gate');

test('launch gate admits only one synchronous launch attempt', () => {
  const gate = createLaunchGate();
  assert.equal(gate.begin(), true);
  assert.equal(gate.begin(), false);
  assert.equal(gate.inFlight, true);
  gate.activate();
  assert.equal(gate.inFlight, false);
  assert.equal(gate.active, true);
  assert.equal(gate.begin(), false);
  gate.finish();
  assert.equal(gate.active, false);
  assert.equal(gate.begin(), true);
});

test('a failed launch attempt can be retried', () => {
  const gate = createLaunchGate();
  assert.equal(gate.begin(), true);
  gate.fail();
  assert.equal(gate.inFlight, false);
  assert.equal(gate.begin(), true);
});
