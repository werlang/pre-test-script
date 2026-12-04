'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { defaultValues, behaviorSignature } = require('./lib/settings');
const {
  buildLaunchPlan,
  buildChildEnvironment,
  previewFor,
  verifyPendingSettings
} = require('./lib/workflow');
const { resolveSystemPowerShell } = require('./lib/windows-powershell');

function tempRoot() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'sessao-de-prova-workflow-'));
}

test('launch plan is fixed, Windows-only, and contains no settings values', () => {
  const root = tempRoot();
  try {
    const script = path.join(root, 'setup_session.bat');
    fs.writeFileSync(script, '@echo off\n');
    fs.writeFileSync(path.join(root, 'finish_session.bat'), '@echo off\n');
    const plan = buildLaunchPlan({ projectRoot: root, mode: 'setup', platform: 'win32', systemRoot: 'D:\\Windows' });
    assert.equal(plan.ok, true);
    assert.equal(plan.scriptName, 'setup_session.bat');
    assert.equal(plan.fileName, 'D:\\Windows\\System32\\cmd.exe');
    assert.deepEqual(plan.args, ['/d', '/c', '.\\setup_session.bat']);
    assert.equal(plan.cwd, root);
    assert.ok(!plan.args.join(' ').includes(root));

    const finish = buildLaunchPlan({ projectRoot: root, mode: 'finish', platform: 'win32' });
    assert.equal(finish.ok, true);
    assert.deepEqual(finish.args, ['/d', '/c', '.\\finish_session.bat']);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('non-Windows and missing scripts are blocked without starting anything', () => {
  const root = tempRoot();
  try {
    const mac = buildLaunchPlan({ projectRoot: root, mode: 'setup', platform: 'darwin' });
    assert.equal(mac.ok, false);
    assert.equal(mac.code, 'WINDOWS_ONLY');

    const missing = buildLaunchPlan({ projectRoot: root, mode: 'setup', platform: 'win32' });
    assert.equal(missing.ok, false);
    assert.equal(missing.code, 'SCRIPT_MISSING');

    const badMode = buildLaunchPlan({ projectRoot: root, mode: 'other', platform: 'win32' });
    assert.equal(badMode.ok, false);
    assert.equal(badMode.code, 'INVALID_MODE');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('child environment strips ambient switches, preseed confirmed values, and fixes PATH', () => {
  const base = {
    Path: 'C:\\Windows',
    CFG_CLEANUP: '0',
    cfg_copy_project: '0',
    WAMP_AUTOSTART: '0',
    wamp_www: 'X:\\ambient',
    Source_Folder: 'ambient',
    DB_FILE: 'stale.sql',
    SETUP_WAMP_SKIP_MONITOR: '1',
    CLEANUP_WAMP_NO_PAUSE: '1',
    MYSQL_PASS: 'keep',
    WAMP_ADMIN_USER: 'Administrador'
  };
  const values = {
    ...defaultValues(),
    wampFolder: 'E:\\wamp\\www',
    sourceFolder: 'prova-01',
    dbFile: 'banco.sql',
    llmProcesses: 'ollama,LM Studio',
    destinationFolder: 'resultados',
    cleanup: false,
    copyProject: false,
    copyProjectBack: false
  };
  const environment = buildChildEnvironment(values, base, {
    powershellDirectory: 'C:\\Windows\\System32\\WindowsPowerShell\\v1.0'
  });

  assert.equal(environment.WAMP_WWW, 'E:\\wamp\\www');
  assert.equal(environment.SOURCE_FOLDER, 'prova-01');
  assert.equal(environment.DB_FILE, 'banco.sql');
  assert.equal(environment.CFG_LLM_PROCESSES, 'ollama,LM Studio');
  assert.equal(environment.CFG_DESTINATION_FOLDER, 'resultados');
  assert.equal(environment.CFG_CLEANUP, '0');
  assert.equal(environment.CFG_COPY_PROJECT, '0');
  assert.equal(environment.CFG_COPY_BACK, '0');
  assert.equal(environment.WAMP_AUTOSTART, '1');
  assert.ok(!Object.keys(environment).some((key) => key.toUpperCase().startsWith('CFG_') && key !== key.toUpperCase()));
  assert.ok(!Object.keys(environment).some((key) => key.toUpperCase() === 'WAMP_WWW' && key !== 'WAMP_WWW'));
  assert.ok(!Object.keys(environment).some((key) => key.toUpperCase() === 'SOURCE_FOLDER' && key !== 'SOURCE_FOLDER'));
  assert.ok(!Object.keys(environment).some((key) => key.toUpperCase() === 'PATH' && key !== 'PATH'));
  assert.ok(environment.PATH.startsWith('C:\\Windows\\System32\\WindowsPowerShell\\v1.0;'));
  assert.ok(environment.PATH.includes('C:\\Windows'));
  assert.equal(environment.SETUP_WAMP_SKIP_MONITOR, undefined);
  assert.equal(environment.CLEANUP_WAMP_NO_PAUSE, undefined);
  assert.equal(environment.MYSQL_PASS, 'keep');
  assert.equal(environment.WAMP_ADMIN_USER, 'Administrador');

  const blank = buildChildEnvironment({ ...defaultValues(), sourceFolder: '' }, base, {
    powershellDirectory: 'C:\\Windows\\System32\\WindowsPowerShell\\v1.0'
  });
  assert.equal(blank.WAMP_WWW, 'C:\\wamp64\\www');
  assert.equal(blank.SOURCE_FOLDER, undefined);
  assert.equal(blank.DB_FILE, undefined);
  assert.equal(blank.CFG_DESTINATION_FOLDER, undefined);
  assert.equal(blank.CFG_CLEANUP, '1');
  assert.equal(blank.WAMP_AUTOSTART, '1');
});

test('preview issues are mode-specific and include unsafe batch text', () => {
  const source = { ...defaultValues(), sourceFolder: 'api/prova' };
  assert.ok(previewFor('setup', source).issues.some((issue) => issue.key === 'sourceFolder'));
  assert.ok(!previewFor('finish', source).issues.some((issue) => issue.key === 'sourceFolder'));

  const destination = { ...defaultValues(), destinationFolder: 'a:b' };
  assert.ok(previewFor('finish', destination).issues.some((issue) => issue.key === 'destinationFolder'));
  assert.ok(!previewFor('setup', destination).issues.some((issue) => issue.key === 'destinationFolder'));
  const noCopy = { ...destination, copyProjectBack: false };
  assert.ok(!previewFor('finish', noCopy).issues.some((issue) => issue.key === 'destinationFolder'));

  const unsafe = previewFor('setup', { ...defaultValues(), sourceFolder: 'a&b' });
  assert.ok(unsafe.issues.some((issue) => issue.key === 'sourceFolder' && issue.message.includes('inseguro')));
});

test('no-copy acknowledgement is required only for finish with cleanup and copy off', () => {
  const dangerous = previewFor('finish', { ...defaultValues(), copyProjectBack: false, cleanup: true });
  assert.equal(dangerous.requiresNoCopyAcknowledgment, true);
  const safe = previewFor('finish', { ...defaultValues(), copyProjectBack: true, cleanup: true });
  assert.equal(safe.requiresNoCopyAcknowledgment, false);
});

test('pending settings verification never falls back to destructive defaults', () => {
  const values = { ...defaultValues(), cleanup: false };
  const pending = {
    revision: 'rev-a',
    behaviorSignature: behaviorSignature(values),
    settingsWillBeCreated: false
  };

  const matching = verifyPendingSettings(pending, { valid: true, exists: true, revision: 'rev-a', values });
  assert.equal(matching.ok, true);

  const unreadable = verifyPendingSettings(pending, { valid: false, exists: true, revision: 'rev-b', values: defaultValues() });
  assert.equal(unreadable.ok, false);
  assert.equal(unreadable.code, 'SETTINGS_UNREADABLE');

  const destructive = verifyPendingSettings(pending, {
    valid: true,
    exists: true,
    revision: 'rev-a',
    values: { ...defaultValues(), cleanup: true }
  });
  assert.equal(destructive.ok, false);
  assert.equal(destructive.code, 'SETTINGS_CHANGED');

  const changedFormat = verifyPendingSettings(pending, {
    valid: true,
    exists: true,
    revision: 'rev-b',
    values
  });
  assert.equal(changedFormat.ok, false);

  const created = verifyPendingSettings(
    { ...pending, settingsWillBeCreated: true },
    { valid: true, exists: true, revision: 'created-rev', values },
    { allowCreated: true }
  );
  assert.equal(created.ok, true);
});

test('system PowerShell is resolved by SystemRoot location, not PATH', () => {
  const seen = [];
  const path = resolveSystemPowerShell({
    systemRoot: 'D:\\Windows',
    exists: (candidate) => {
      seen.push(candidate);
      return candidate === 'D:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
    }
  });
  assert.equal(path, 'D:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe');
  assert.ok(seen[0].startsWith('D:\\Windows\\System32\\'));
  assert.equal(resolveSystemPowerShell({ systemRoot: 'D:\\Windows', exists: () => false }), null);
});
