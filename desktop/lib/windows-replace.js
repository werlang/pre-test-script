'use strict';

const fs = require('node:fs');
const { spawn } = require('node:child_process');
const { resolveSystemPowerShell } = require('./windows-powershell');

const MOVE_SCRIPT = [
  '$ErrorActionPreference = "Stop"',
  'try {',
  '  [System.IO.File]::Move($env:SESSIONAPP_MOVE_SOURCE, $env:SESSIONAPP_MOVE_TARGET)',
  '  [Console]::Out.WriteLine("OK")',
  '  [Console]::Out.Flush()',
  '} catch {',
  '  $base = $_.Exception.GetBaseException()',
  '  $message = $base.Message.Replace("`r", " ").Replace("`n", " ")',
  '  try { [Console]::Out.WriteLine("ERROR:" + $base.HResult + ":" + $message); [Console]::Out.Flush() } catch { }',
  '  exit 1',
  '}'
].join('\n');

const REPLACE_SCRIPT = [
  '$ErrorActionPreference = "Stop"',
  'try {',
  '  [System.IO.File]::Replace($env:SESSIONAPP_REPLACE_SOURCE, $env:SESSIONAPP_REPLACE_TARGET, $env:SESSIONAPP_REPLACE_BACKUP, $true)',
  '  [Console]::Out.WriteLine("OK")',
  '  [Console]::Out.Flush()',
  '} catch {',
  '  $message = $_.Exception.Message.Replace("`r", " ").Replace("`n", " ")',
  '  try { [Console]::Out.WriteLine("ERROR:" + $message); [Console]::Out.Flush() } catch { }',
  '  exit 1',
  '}'
].join('\n');

/**
 * Windows-only replacement through the system PowerShell/.NET File.Replace
 * primitive. File.Replace atomically moves the current destination bytes to a
 * same-directory backup, which lets the caller compare the actual displaced
 * content rather than a pre-rename copy.
 */
function replaceFileWithBackup({ source, target, backup }) {
  return new Promise((resolve) => {
    const powershell = resolveSystemPowerShell({ systemRoot: process.env.SystemRoot });
    if (!powershell) {
      resolve({
        ok: false,
        code: 'POWERSHELL_MISSING',
        message: 'O Windows PowerShell 5.1 não foi encontrado para substituir o settings.json com segurança.'
      });
      return;
    }

    const child = spawn(
      powershell,
      ['-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', REPLACE_SCRIPT],
      {
        env: {
          ...process.env,
          SESSIONAPP_REPLACE_SOURCE: source,
          SESSIONAPP_REPLACE_TARGET: target,
          SESSIONAPP_REPLACE_BACKUP: backup
        },
        windowsHide: true,
        stdio: ['ignore', 'pipe', 'pipe']
      }
    );

    let stdout = '';
    let stderr = '';
    let settled = false;
    const timer = setTimeout(() => finish({
      ok: false,
      code: 'REPLACE_TIMEOUT',
      message: 'A substituição segura do settings.json demorou demais. Verifique o arquivo e a cópia de recuperação antes de tentar novamente.'
    }), 15000);

    const finish = (result) => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timer);
      if (!result.ok) {
        try {
          child.kill();
        } catch {
          // Best effort.
        }
      }
      resolve(result);
    };

    child.stdout.on('data', (chunk) => {
      stdout += chunk.toString('utf8');
    });
    child.stderr.on('data', (chunk) => {
      stderr += chunk.toString('utf8');
    });
    child.on('error', (error) => {
      finish({
        ok: false,
        code: 'REPLACE_FAILED',
        message: `Não foi possível iniciar a substituição segura: ${error.message}`
      });
    });
    child.on('close', (code) => {
      if (code === 0 && fs.existsSync(backup)) {
        finish({ ok: true });
        return;
      }
      const output = `${stdout}\n${stderr}`;
      const errorLine = output.split(/\r?\n/).find((line) => line.startsWith('ERROR:'));
      finish({
        ok: false,
        code: 'REPLACE_FAILED',
        message: errorLine
          ? errorLine.slice(6)
          : 'A substituição segura do settings.json falhou. Verifique o arquivo e a cópia de recuperação antes de tentar novamente.'
      });
    });
  });
}

function runFixedPowerShell(script, environment, successCheck) {
  return new Promise((resolve) => {
    const powershell = resolveSystemPowerShell({ systemRoot: process.env.SystemRoot });
    if (!powershell) {
      resolve({
        ok: false,
        code: 'POWERSHELL_MISSING',
        message: 'O Windows PowerShell 5.1 não foi encontrado para concluir a operação atômica.'
      });
      return;
    }

    const child = spawn(
      powershell,
      ['-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script],
      {
        env: { ...process.env, ...environment },
        windowsHide: true,
        stdio: ['ignore', 'pipe', 'pipe']
      }
    );

    let stdout = '';
    let stderr = '';
    let settled = false;
    const timer = setTimeout(() => finish({
      ok: false,
      code: 'POWERSHELL_TIMEOUT',
      message: 'A operação atômica demorou demais. Verifique o arquivo antes de tentar novamente.'
    }), 15000);

    const finish = (result) => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timer);
      if (!result.ok) {
        try {
          child.kill();
        } catch {
          // Best effort.
        }
      }
      resolve(result);
    };

    child.stdout.on('data', (chunk) => {
      stdout += chunk.toString('utf8');
    });
    child.stderr.on('data', (chunk) => {
      stderr += chunk.toString('utf8');
    });
    child.on('error', (error) => {
      finish({ ok: false, code: 'POWERSHELL_FAILED', message: `Não foi possível iniciar o Windows PowerShell: ${error.message}` });
    });
    child.on('close', (code) => {
      if (code === 0 && successCheck()) {
        finish({ ok: true });
        return;
      }
      const line = `${stdout}\n${stderr}`.split(/\r?\n/).find((entry) => entry.startsWith('ERROR:'));
      if (line) {
        const [hresult, ...messageParts] = line.slice(6).split(':');
        finish({
          ok: false,
          code: 'POWERSHELL_FAILED',
          hresult: Number(hresult),
          message: messageParts.join(':').trim() || 'A operação atômica falhou.'
        });
        return;
      }
      finish({
        ok: false,
        code: 'POWERSHELL_FAILED',
        message: 'A operação atômica falhou. Verifique o arquivo antes de tentar novamente.'
      });
    });
  });
}

function moveFileNoReplace({ source, target }) {
  return runFixedPowerShell(MOVE_SCRIPT, {
    SESSIONAPP_MOVE_SOURCE: source,
    SESSIONAPP_MOVE_TARGET: target
  }, () => !fs.existsSync(source)).then((result) => {
    if (result.ok) {
      return result;
    }
    const hresult = Number(result.hresult);
    const unsigned = Number.isFinite(hresult) ? (hresult >>> 0).toString(16) : '';
    if (unsigned === '800700b7' || unsigned === '80070050') {
      return { ok: false, code: 'EXISTS', message: 'O arquivo de destino já existe.' };
    }
    return result;
  });
}

module.exports = {
  replaceFileWithBackup,
  moveFileNoReplace,
  REPLACE_SCRIPT,
  MOVE_SCRIPT
};
