'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {
  readSettingsFile,
  saveSettingsFile,
  ensureSettingsFile,
  settingsPathFor
} = require('./lib/settings-file');
const { defaultValues } = require('./lib/settings');

function tempRoot() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'sessao-de-prova-test-'));
}

function removeRoot(root) {
  fs.rmSync(root, { recursive: true, force: true });
}

function tempResidue(root) {
  return fs.readdirSync(root).filter((name) => name.includes('.tmp') || name.startsWith('.settings.json.'));
}

test('missing settings is valid and means defaults', () => {
  const root = tempRoot();
  try {
    const state = readSettingsFile(root);
    assert.equal(state.exists, false);
    assert.equal(state.valid, true);
    assert.equal(state.revision, 'ABSENT');
    assert.deepEqual(state.values, defaultValues());
  } finally {
    removeRoot(root);
  }
});

test('save creates only changed keys, atomically, and leaves no temp residue', async () => {
  const root = tempRoot();
  try {
    const before = readSettingsFile(root);
    const values = { ...defaultValues(), cleanup: false };
    const result = await saveSettingsFile(root, values, before.revision);
    assert.equal(result.ok, true);
    assert.deepEqual(result.changedKeys, ['cleanup']);
    const text = fs.readFileSync(settingsPathFor(root), 'utf8');
    assert.ok(text.includes('"cleanup": false'));
    assert.ok(!text.includes('"sourceFolder"'));
    assert.deepEqual(tempResidue(root), []);
    const after = readSettingsFile(root);
    assert.equal(after.valid, true);
    assert.equal(after.values.cleanup, false);
  } finally {
    removeRoot(root);
  }
});

test('UTF-8 BOM and unknown raw values survive a save', async () => {
  const root = tempRoot();
  const settingsPath = settingsPathFor(root);
  try {
    const original = '{ "cleanup": true, "future": { "A": 1, "raw": "C:\\\\x" } }\n';
    fs.writeFileSync(settingsPath, Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from(original, 'utf8')]));
    const before = readSettingsFile(root);
    assert.equal(before.hasBom, true);
    const values = { ...defaultValues(), cleanup: false };
    const result = await saveSettingsFile(root, values, before.revision);
    assert.equal(result.ok, true);
    const bytes = fs.readFileSync(settingsPath);
    assert.deepEqual([...bytes.subarray(0, 3)], [0xef, 0xbb, 0xbf]);
    const text = bytes.subarray(3).toString('utf8');
    assert.ok(text.includes('"future": { "A": 1, "raw": "C:\\\\x" }'));
    assert.ok(text.includes('"cleanup": false'));
  } finally {
    removeRoot(root);
  }
});

test('UTF-16 is refused instead of being rewritten', async () => {
  const root = tempRoot();
  const settingsPath = settingsPathFor(root);
  try {
    fs.writeFileSync(settingsPath, Buffer.from([0xff, 0xfe, 0x7b, 0x00]));
    const state = readSettingsFile(root);
    assert.equal(state.valid, false);
    assert.ok(state.errors[0].message.includes('UTF-16'));
    const result = await saveSettingsFile(root, { ...defaultValues(), cleanup: false }, state.revision);
    assert.equal(result.ok, false);
    assert.equal(result.code, 'INVALID_SETTINGS');
    assert.deepEqual([...fs.readFileSync(settingsPath).subarray(0, 2)], [0xff, 0xfe]);
  } finally {
    removeRoot(root);
  }
});

test('an external change before save is a conflict and stays untouched', async () => {
  const root = tempRoot();
  const settingsPath = settingsPathFor(root);
  try {
    fs.writeFileSync(settingsPath, '{"cleanup": true}\n');
    const before = readSettingsFile(root);
    fs.writeFileSync(settingsPath, '{"cleanup": false, "external": true}\n');
    const external = fs.readFileSync(settingsPath, 'utf8');
    const result = await saveSettingsFile(root, { ...defaultValues(), cleanup: true }, before.revision);
    assert.equal(result.ok, false);
    assert.equal(result.code, 'CONFLICT');
    assert.equal(fs.readFileSync(settingsPath, 'utf8'), external);
    assert.deepEqual(tempResidue(root), []);
  } finally {
    removeRoot(root);
  }
});

test('an external valid change at the last save seam is preserved', async () => {
  const root = tempRoot();
  const settingsPath = settingsPathFor(root);
  try {
    fs.writeFileSync(settingsPath, '{"cleanup": true}\n');
    const before = readSettingsFile(root);
    const external = '{"cleanup": false, "external": "kept"}\n';
    const result = await saveSettingsFile(root, { ...defaultValues(), cleanup: false }, before.revision, {
      beforeCommit: async () => {
        fs.writeFileSync(settingsPath, external);
      }
    });
    assert.equal(result.ok, false);
    assert.equal(result.code, 'CONFLICT');
    assert.equal(fs.readFileSync(settingsPath, 'utf8'), external);
    assert.deepEqual(tempResidue(root), []);
  } finally {
    removeRoot(root);
  }
});

test('a failed atomic commit keeps the old file and cleans its temp', async () => {
  const root = tempRoot();
  const settingsPath = settingsPathFor(root);
  try {
    const original = '{"cleanup": true}\n';
    fs.writeFileSync(settingsPath, original);
    const before = readSettingsFile(root);
    const result = await saveSettingsFile(root, { ...defaultValues(), cleanup: false }, before.revision, {
      beforeCommit: async () => {
        throw new Error('falha injetada');
      }
    });
    assert.equal(result.ok, false);
    assert.equal(result.code, 'WRITE_FAILED');
    assert.equal(fs.readFileSync(settingsPath, 'utf8'), original);
    assert.deepEqual(tempResidue(root), []);
  } finally {
    removeRoot(root);
  }
});

test('no-change save does not create a missing file', async () => {
  const root = tempRoot();
  try {
    const before = readSettingsFile(root);
    const result = await saveSettingsFile(root, defaultValues(), before.revision);
    assert.equal(result.ok, true);
    assert.deepEqual(result.changedKeys, []);
    assert.equal(fs.existsSync(settingsPathFor(root)), false);
  } finally {
    removeRoot(root);
  }
});

test('first-run creation stages the file and never leaves a partial settings.json', async () => {
  const root = tempRoot();
  try {
    const created = await ensureSettingsFile(root);
    assert.equal(created.ok, true);
    assert.equal(created.created, true);
    assert.equal(fs.readFileSync(settingsPathFor(root), 'utf8'), '{}\n');
    assert.equal(readSettingsFile(root).valid, true);

    const second = await ensureSettingsFile(root);
    assert.equal(second.ok, true);
    assert.equal(second.created, false);
    assert.deepEqual(tempResidue(root), []);
  } finally {
    removeRoot(root);
  }
});

test('injected first-run stage failure leaves no final file and no temp', async () => {
  const root = tempRoot();
  try {
    const result = await ensureSettingsFile(root, {
      beforePublish: async () => {
        throw new Error('falha de stage');
      }
    });
    assert.equal(result.ok, false);
    assert.equal(fs.existsSync(settingsPathFor(root)), false);
    assert.deepEqual(tempResidue(root), []);
  } finally {
    removeRoot(root);
  }
});

test('an external valid write immediately before rename is restored as conflict', async () => {
  const root = tempRoot();
  const settingsPath = settingsPathFor(root);
  try {
    const original = '{"cleanup":true}\n';
    const external = '{"cleanup":false,"source":"external"}\n';
    fs.writeFileSync(settingsPath, original);
    const initial = readSettingsFile(root);
    const originalRename = fs.promises.rename;
    fs.promises.rename = async (from, to) => {
      if (to === settingsPath) {
        fs.writeFileSync(settingsPath, external);
      }
      return originalRename(from, to);
    };
    let result;
    try {
      result = await saveSettingsFile(root, { ...initial.values, startWamp: false }, initial.revision);
    } finally {
      fs.promises.rename = originalRename;
    }
    assert.equal(result.code, 'CONFLICT');
    assert.equal(fs.readFileSync(settingsPath, 'utf8'), external);
    assert.deepEqual(tempResidue(root).filter((name) => name.includes('.tmp')), []);
    assert.deepEqual(fs.readdirSync(root), ['settings.json']);
  } finally {
    removeRoot(root);
  }
});

test('Windows-style recovery keeps a third writer target and the exact displaced backup', async () => {
  const root = tempRoot();
  const settingsPath = settingsPathFor(root);
  try {
    const original = '{"cleanup":true}\n';
    const displaced = '{"cleanup":false,"source":"displaced"}\n';
    const thirdWriter = '{"cleanup":true,"source":"third"}\n';
    fs.writeFileSync(settingsPath, original);
    const initial = readSettingsFile(root);

    const result = await saveSettingsFile(root, { ...initial.values, startWamp: false }, initial.revision, {
      replaceFile: async ({ source, target, backup }) => {
        fs.writeFileSync(backup, displaced);
        fs.copyFileSync(source, target);
        fs.writeFileSync(target, thirdWriter);
        return { ok: true };
      }
    });

    assert.equal(result.code, 'CONFLICT');
    assert.ok(result.recoveryPath);
    assert.equal(fs.readFileSync(settingsPath, 'utf8'), thirdWriter);
    assert.equal(fs.readFileSync(result.recoveryPath, 'utf8'), displaced);
    assert.equal(fs.readdirSync(root).filter((name) => name.includes('.tmp')).length, 0);
  } finally {
    removeRoot(root);
  }
});

test('Windows ReplaceFile failure after moving the original to backup restores it', async () => {
  const root = tempRoot();
  const settingsPath = settingsPathFor(root);
  try {
    const original = '{"cleanup":true}\n';
    fs.writeFileSync(settingsPath, original);
    const initial = readSettingsFile(root);

    const result = await saveSettingsFile(root, { ...initial.values, startWamp: false }, initial.revision, {
      replaceFile: async ({ target, backup }) => {
        fs.renameSync(target, backup);
        return { ok: false, message: 'ReplaceFile falhou depois do backup (1177)' };
      }
    });

    assert.equal(result.ok, false);
    assert.equal(result.code, 'WRITE_FAILED');
    assert.equal(fs.readFileSync(settingsPath, 'utf8'), original);
    assert.deepEqual(fs.readdirSync(root), ['settings.json']);
  } finally {
    removeRoot(root);
  }
});

test('an external write after commit is reported and never adopted as the saved revision', async () => {
  const root = tempRoot();
  const settingsPath = settingsPathFor(root);
  try {
    const original = '{"cleanup":true}\n';
    const external = '{"cleanup":false,"source":"after"}\n';
    fs.writeFileSync(settingsPath, original);
    const initial = readSettingsFile(root);

    const result = await saveSettingsFile(root, { ...initial.values, startWamp: false }, initial.revision, {
      afterCommit: async () => {
        fs.writeFileSync(settingsPath, external);
      }
    });

    assert.equal(result.ok, false);
    assert.ok(['READ_AFTER_WRITE', 'CONFLICT'].includes(result.code));
    assert.equal(fs.readFileSync(settingsPath, 'utf8'), external);
    assert.deepEqual(fs.readdirSync(root), ['settings.json']);
  } finally {
    removeRoot(root);
  }
});
