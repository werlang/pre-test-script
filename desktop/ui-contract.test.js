'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');
const packageJson = JSON.parse(read('package.json'));
const html = read('desktop/index.html');
const css = read('desktop/styles.css');
const main = read('desktop/main.js');
const renderer = read('desktop/renderer.js');
const preload = read('desktop/preload.js');
const powershellResolver = read('desktop/lib/windows-powershell.js');
const launchHelper = read('desktop/lib/launch-helper-script.js');
const packageScript = read('desktop/scripts/package-portable.js');
const windowsReplace = read('desktop/lib/windows-replace.js');

function mediaBlock(startMarker, endMarker) {
  const start = css.indexOf(startMarker);
  assert.ok(start >= 0, startMarker);
  const end = endMarker ? css.indexOf(endMarker, start) : css.length;
  assert.ok(end > start, endMarker);
  return css.slice(start, end);
}

test('package uses the requested exact versions and a Windows portable script', () => {
  assert.equal(packageJson.dependencies['jsonc-parser'], '3.3.1');
  assert.equal(packageJson.devDependencies.electron, '45.6.1');
  assert.equal(packageJson.devDependencies['@electron/packager'], '20.3.1');
  assert.equal(packageJson.main, 'desktop/main.js');
  assert.equal(packageJson.scripts['package:win'], 'node desktop/scripts/package-portable.js');
  assert.equal(packageJson.engines.node, '>=22.12.0');
  assert.ok(fs.existsSync(path.join(root, 'package-lock.json')));
  for (const wpfFile of ['SessionApp.ps1', 'SessionApp.xaml', 'SessionApp.Core.ps1', 'Open-Session.bat']) {
    assert.equal(fs.existsSync(path.join(root, wpfFile)), false, wpfFile);
  }
});

test('renderer CSP disables network and inline script', () => {
  assert.ok(html.includes("default-src 'none'"));
  assert.ok(html.includes("script-src 'self'"));
  assert.ok(html.includes("connect-src 'none'"));
  assert.ok(html.includes("object-src 'none'"));
  assert.equal(/<script(?![^>]*\bsrc=)/i.test(html), false);
});

test('all 14 settings have a renderer input and the confirmation is reachable', () => {
  const keys = [...html.matchAll(/data-key="([^"]+)"/g)].map((match) => match[1]);
  assert.equal(keys.length, 14);
  assert.deepEqual(new Set(keys).size, 14);
  assert.ok(html.includes('id="confirm-dialog"'));
  assert.ok(html.includes('id="confirm-start"'));
  assert.ok(html.includes('id="no-copy-ack"'));
  assert.ok(html.includes('id="no-copy-checkbox"'));
  assert.ok(html.includes('autofocus'));
  assert.ok(html.includes('id="impact-details"'));
  assert.ok(html.includes('id="impact-toggle"'));
});

test('760px keeps both mode choices side by side and the window minimum is compact', () => {
  const compact = mediaBlock('@media (max-width: 780px)', '@media (max-width: 700px)');
  assert.equal(compact.includes('.mode-switch'), false);
  const narrow = mediaBlock('@media (max-width: 600px)', '@media (max-width: 520px)');
  assert.ok(narrow.includes('.mode-switch'));
  assert.ok(main.includes('minWidth: 640'));
  assert.ok(main.includes('minHeight: 500'));
  assert.ok(renderer.includes('copyProject === true'));
  assert.ok(renderer.includes('copyProjectBack === true'));
  assert.ok(renderer.includes('while (saveInFlight)'));
  assert.ok(!renderer.includes('limpeza e cópia'));
  assert.ok(renderer.includes("parts.push('cópia para o WAMP')"));
});

test('Electron window uses isolation, sandbox, narrow IPC, and no remote navigation', () => {
  for (const fragment of [
    'contextIsolation: true',
    'nodeIntegration: false',
    'sandbox: true',
    'webSecurity: true',
    "webContents.on('will-navigate'",
    "setWindowOpenHandler(() => ({ action: 'deny' }))",
    'senderIsTrusted',
    "handle('settings:save'",
    "handle('workflow:launch'"
  ]) {
    assert.ok(main.includes(fragment), fragment);
  }
  assert.ok(preload.includes('contextBridge.exposeInMainWorld'));
  assert.ok(!renderer.includes('require('));
  assert.ok(!renderer.includes('innerHTML'));
});

test('launch helper uses system PowerShell, Start-Process PassThru, and WaitForExit', () => {
  assert.ok(powershellResolver.includes('WindowsPowerShell'));
  assert.ok(launchHelper.includes('Start-Process'));
  assert.ok(launchHelper.includes('-PassThru'));
  assert.ok(launchHelper.includes('WaitForExit()'));
  assert.ok(!launchHelper.includes('-WindowStyle Normal -Wait'));
  assert.ok(launchHelper.includes('FileShare]::Read'));
  assert.ok(launchHelper.includes('SessaoDeProva.Workflow'));
  assert.ok(main.includes('dialog.showMessageBox'));
  const startProcess = launchHelper.indexOf('Start-Process -FilePath $cmdPath');
  const startingMarker = launchHelper.indexOf('STARTING:" + $process.Id');
  assert.ok(startProcess > 0 && startingMarker > startProcess);
  assert.ok(launchHelper.includes('$process.ExitCode'));
  assert.ok(launchHelper.includes('exit $code'));
});

test('close is blocked during launch/run and timeout never closes without explicit discard', () => {
  assert.ok(main.includes('function isWorkflowBusy()'));
  assert.ok(main.includes('if (isWorkflowBusy())'));
  assert.ok(main.includes('closeRequested || allowClose'));
  assert.ok(main.includes('Descartar e fechar'));
  assert.ok(main.includes('Continuar no aplicativo'));
  assert.ok(main.includes('app:close-cancelled'));
  assert.ok(renderer.includes('api.closeCancelled()'));
  assert.ok(renderer.includes('withTimeout(flush(), 10000)'));
});

test('packaging always stages a positive allowlist and preserves upstream licenses', () => {
  assert.ok(packageScript.includes('function stageApplication()'));
  assert.ok(!packageScript.includes('return projectRoot;'));
  assert.ok(packageScript.includes('desktopRuntimeFiles'));
  assert.ok(packageScript.includes('windows-replace.js'));
  assert.ok(packageScript.includes("'MONITOR.md'"));
  assert.ok(packageScript.includes("'LICENSE.project'"));
  assert.ok(windowsReplace.includes('[System.IO.File]::Replace'));
  assert.ok(windowsReplace.includes('[System.IO.File]::Move'));
  assert.ok(windowsReplace.includes('SESSIONAPP_REPLACE_BACKUP'));
  assert.ok(windowsReplace.includes('GetBaseException()'));
  assert.ok(windowsReplace.includes('$base.HResult'));
});

test('launch path never kills the helper after GO on an unknown five-second startup', () => {
  const goIndex = main.indexOf("helper.protocol.send('GO')");
  const waitIndex = main.indexOf('const started = await helper.protocol.waitFor', goIndex);
  const activeIndex = main.indexOf('workflow.startConfirmed = true', waitIndex);
  assert.ok(goIndex > 0 && waitIndex > goIndex && activeIndex > waitIndex);
  assert.ok(launchHelper.includes('try { [Console]::Out.WriteLine("STARTING:" + $process.Id)'));
  assert.ok(launchHelper.includes('$process.WaitForExit()'));
});
