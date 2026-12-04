'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {
  SETTINGS_DEFINITIONS,
  defaultValues,
  trimDotNet,
  parseSettingsText,
  validateValues,
  workflowIssues,
  buildUpdatedText,
  behaviorSignature,
  impactFor
} = require('./lib/settings');

const projectRoot = path.resolve(__dirname, '..');

test('definitions match Read-Settings.ps1 exactly', () => {
  const reader = fs.readFileSync(path.join(projectRoot, 'Read-Settings.ps1'), 'utf8');
  const definitions = new Map();
  const pattern = /\b(\w+)\s*=\s*@\{\s*Env\s*=\s*'([^']+)';\s*Type\s*=\s*'(bool|string)'\s*\}/g;
  let match;
  while ((match = pattern.exec(reader)) !== null) {
    definitions.set(match[1], { env: match[2], type: match[3] === 'bool' ? 'boolean' : 'string' });
  }
  assert.equal(definitions.size, 14);
  assert.equal(SETTINGS_DEFINITIONS.length, 14);
  for (const definition of SETTINGS_DEFINITIONS) {
    assert.deepEqual(definitions.get(definition.key), { env: definition.env, type: definition.type }, definition.key);
  }
});

test('the documented example covers all 14 keys and parses without errors', () => {
  const example = fs.readFileSync(path.join(projectRoot, 'settings.example.json'), 'utf8');
  const parsed = parseSettingsText(example);
  assert.equal(parsed.valid, true);
  assert.deepEqual(parsed.errors, []);
  assert.equal(Object.keys(parsed.values).length, 14);
  assert.equal(parsed.values.cleanup, true);
  assert.equal(parsed.values.wampFolder, 'C:\\wamp64\\www');
  assert.equal(parsed.values.llmProcesses, 'ollama,ollama app,LM Studio,llama-server');
});

test('missing, null, and .NET-whitespace strings mean defaults', () => {
  const defaults = defaultValues();
  assert.equal(defaults.cleanup, true);
  assert.equal(defaults.sourceFolder, '');
  assert.equal(trimDotNet('\u0085\t '), '');

  const parsed = parseSettingsText('{"sourceFolder":"\\u0085","dbFile":null,"importDb":null}');
  assert.equal(parsed.valid, true);
  assert.equal(parsed.values.sourceFolder, '');
  assert.equal(parsed.values.dbFile, '');
  assert.equal(parsed.values.importDb, true);
});

test('malformed JSON, non-objects, comments, and trailing commas fail closed', () => {
  for (const text of [
    '{ "cleanup": ',
    '[ true ]',
    '"cleanup"',
    '',
    '{ /* comment */ "cleanup": true }',
    '{ "cleanup": true, }'
  ]) {
    const parsed = parseSettingsText(text);
    assert.equal(parsed.valid, false, text);
    assert.ok(parsed.errors.length > 0, text);
  }
});

test('wrong known types fail closed', () => {
  for (const text of [
    '{ "cleanup": "yes" }',
    '{ "copyProject": 1 }',
    '{ "sourceFolder": true }',
    '{ "dbFile": 2 }'
  ]) {
    assert.equal(parseSettingsText(text).valid, false, text);
  }
});

test('case-insensitive duplicates are rejected recursively, including empty keys', () => {
  assert.equal(parseSettingsText('{ "cleanup": true, "Cleanup": false }').valid, false);
  assert.equal(parseSettingsText('{ "future": 1, "Future": 2 }').valid, false);
  assert.equal(parseSettingsText('{ "extra": { "A": 1, "a": 2 } }').valid, false);
  assert.equal(parseSettingsText('{ "extra": { "": 1 } }').valid, false);
  assert.equal(parseSettingsText('{ "extra": [{ "A": 1, "a": 2 }] }').valid, false);
});

test('compatible unknown values remain valid and are reported as preserved', () => {
  const parsed = parseSettingsText('{ "future": { "mode": "x", "items": [1, true, null] } }');
  assert.equal(parsed.valid, true);
  assert.deepEqual(parsed.unknownKeys, ['future']);
  assert.equal(parsed.warnings.length, 1);
});

test('unknown keys and untouched known values survive minimal edits', () => {
  const original = [
    '{',
    '  "cleanup": true,',
    '  "sourceFolder": "prova-01",',
    '  "future": { "A": 1, "path": "C:\\\\x", "arr": [1, 2, 3] },',
    '  "destinationFolder": "resultados"',
    '}',
    ''
  ].join('\n');
  const values = defaultValues();
  values.cleanup = false;
  values.sourceFolder = 'prova-02';
  values.destinationFolder = '';

  const built = buildUpdatedText(original, values);
  assert.equal(built.ok, true);
  assert.deepEqual(built.changedKeys.sort(), ['cleanup', 'destinationFolder', 'sourceFolder']);
  assert.ok(built.text.includes('"future": { "A": 1, "path": "C:\\\\x", "arr": [1, 2, 3] }'));
  assert.ok(!built.text.includes('"destinationFolder"'));
  assert.equal(JSON.parse(built.text).future.path, 'C:\\x');
  const reparsed = parseSettingsText(built.text);
  assert.equal(reparsed.valid, true);
  assert.equal(reparsed.values.cleanup, false);
  assert.equal(reparsed.values.sourceFolder, 'prova-02');
  assert.equal(reparsed.values.destinationFolder, '');
  assert.equal(reparsed.values.removeMacosJunk, true);
});

test('a single known case variant is edited without adding a canonical duplicate', () => {
  const built = buildUpdatedText('{ "Cleanup": false, "wampFolder": "D:\\\\www" }', {
    ...defaultValues(),
    cleanup: true
  });
  assert.equal(built.ok, true);
  assert.equal((built.text.match(/"Cleanup"/g) || []).length, 1);
  assert.ok(!built.text.includes('"cleanup"'));
  assert.equal(parseSettingsText(built.text).values.cleanup, true);
});

test('blank text removes a present key and restores its default', () => {
  const built = buildUpdatedText('{"sourceFolder": "prova", "agent": "keep"}', {
    ...defaultValues(),
    sourceFolder: ''
  });
  assert.equal(built.ok, true);
  assert.ok(!built.text.includes('"sourceFolder"'));
  assert.ok(built.text.includes('"agent": "keep"'));
  assert.equal(parseSettingsText(built.text).values.sourceFolder, '');
});

test('unsafe legacy batch expansions are rejected with a field error', () => {
  for (const value of ['prova&x', 'prova|x', 'prova%x', 'prova!x', 'prova(x)', 'linha\nquebrada']) {
    const values = { ...defaultValues(), sourceFolder: value };
    const errors = validateValues(values);
    assert.ok(errors.some((error) => error.key === 'sourceFolder'), value);
    const built = buildUpdatedText('{}', values);
    assert.equal(built.ok, false);
  }
});

test('source and destination legacy restrictions apply only to their operation', () => {
  const source = { ...defaultValues(), sourceFolder: 'api/prova' };
  assert.ok(workflowIssues('setup', source).some((issue) => issue.key === 'sourceFolder'));
  assert.ok(!workflowIssues('finish', source).some((issue) => issue.key === 'sourceFolder'));

  const destination = { ...defaultValues(), destinationFolder: 'a:b' };
  assert.ok(workflowIssues('finish', destination).some((issue) => issue.key === 'destinationFolder'));
  assert.ok(!workflowIssues('setup', destination).some((issue) => issue.key === 'destinationFolder'));
});

test('cleanup preview names all www projects, the effective path, personal folders, databases, extensions and bin', () => {
  const impact = impactFor('setup', { ...defaultValues(), wampFolder: 'E:\\wamp\\www' });
  const warning = impact.items.find((entry) => entry.severity === 'warning' && entry.text.includes('TODOS os projetos'));
  assert.ok(warning);
  for (const fragment of [
    'E:\\wamp\\www',
    'inclusive os que não serão copiados',
    'bancos',
    'Documentos',
    'Área de Trabalho',
    'Downloads',
    'Imagens',
    'Vídeos',
    'Músicas',
    'perfil ALUNO',
    'extensões',
    'lixeira'
  ]) {
    assert.ok(warning.text.includes(fragment), fragment);
  }
  const copy = impact.items.find((entry) => entry.text.includes('Apenas a pasta da prova escolhida'));
  assert.ok(copy);
});

test('prepare copy off does not claim a copy; finish summaries cover no-copy and monitor-off cases', () => {
  const noCopy = impactFor('setup', { ...defaultValues(), copyProject: false });
  assert.ok(noCopy.items.some((entry) => entry.text.includes('não será copiada')));
  assert.ok(!noCopy.items.some((entry) => entry.text.includes('Apenas a pasta da prova escolhida')));

  const noCopyFinish = impactFor('finish', {
    ...defaultValues(),
    copyProjectBack: false,
    cleanup: true,
    monitorLocalLlm: false,
    monitorExternalDrive: false
  });
  assert.equal(noCopyFinish.noCopyAndCleanup, true);
  assert.ok(noCopyFinish.items.some((entry) => entry.severity === 'danger' && entry.text.includes('sem cópia')));
  assert.ok(noCopyFinish.items.some((entry) => entry.text.includes('Monitoramento desativado: o encerramento do monitor será ignorado.')));

  const logAtRoot = impactFor('finish', {
    ...defaultValues(),
    copyProjectBack: false,
    cleanup: false
  });
  assert.ok(logAtRoot.items.some((entry) => entry.text.includes('Se houver monitor ativo e a exportação for concluída')));
  assert.ok(logAtRoot.items.some((entry) => entry.text.includes('pasta do executável/scripts')));
  assert.ok(logAtRoot.items.some((entry) => entry.text.includes('não necessariamente na raiz do pendrive')));

  const logInCopy = impactFor('finish', { ...defaultValues(), copyProjectBack: true });
  assert.ok(logInCopy.items.some((entry) => entry.text.includes('Se houver monitor ativo e a exportação for concluída')));
  assert.ok(logInCopy.items.some((entry) => entry.text.includes('dentro da cópia do projeto no pendrive')));
});

test('behavior signature changes when an undisclosed destructive flag changes', () => {
  const first = behaviorSignature({ ...defaultValues(), cleanup: false });
  const second = behaviorSignature({ ...defaultValues(), cleanup: true });
  assert.notEqual(first, second);
});
