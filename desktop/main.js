'use strict';

const { app, BrowserWindow, ipcMain, nativeTheme, Menu, dialog } = require('electron');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn } = require('node:child_process');
const { pathToFileURL } = require('node:url');
const {
  readSettingsFile,
  publicSettingsState,
  saveSettingsFile,
  ensureSettingsFile
} = require('./lib/settings-file');
const { behaviorSignature, validateValues } = require('./lib/settings');
const { buildLaunchPlan, previewFor, buildChildEnvironment, verifyPendingSettings, isMode } = require('./lib/workflow');
const { createLaunchGate } = require('./lib/launch-gate');
const { resolveSystemPowerShell } = require('./lib/windows-powershell');
const { LAUNCH_HELPER_SCRIPT } = require('./lib/launch-helper-script');

const INDEX_PATH = path.join(__dirname, 'index.html');
const PRELOAD_PATH = path.join(__dirname, 'preload.js');
const EXPECTED_FRAME_URL = pathToFileURL(INDEX_PATH).href;
const CONFIRMATION_TTL_MS = 2 * 60 * 1000;
const CLOSE_RESPONSE_TIMEOUT_MS = 12 * 1000;
const HELPER_TIMEOUT_MS = 5000;

const pendingConfirmations = new Map();
const launchGate = createLaunchGate();
let mainWindow = null;
let activeWorkflow = null;
let allowClose = false;
let closeRequested = false;
let closeTimer = null;
let closeBlockedPromptOpen = false;

function argumentValue(name) {
  const prefix = `--${name}=`;
  const argument = process.argv.find((candidate) => candidate.startsWith(prefix));
  return argument ? argument.slice(prefix.length) : null;
}

function resolveProjectRoot() {
  if (app.isPackaged) {
    return path.dirname(process.execPath);
  }
  const explicit = argumentValue('fixture-root') || argumentValue('project-root');
  if (explicit) {
    return path.resolve(explicit);
  }
  // Development on this checkout must never read the ignored project settings.
  const safeRoot = path.join(os.tmpdir(), 'sessao-de-prova-safe');
  fs.mkdirSync(safeRoot, { recursive: true });
  return safeRoot;
}

const projectRoot = resolveProjectRoot();
const fixtureUserData = app.isPackaged ? null : argumentValue('fixture-user-data');
if (fixtureUserData) {
  const userDataPath = path.resolve(fixtureUserData);
  fs.mkdirSync(userDataPath, { recursive: true });
  app.setPath('userData', userDataPath);
}

function currentSystemRoot() {
  return process.env.SystemRoot || 'C:\\Windows';
}

function scriptExists(scriptName) {
  try {
    return fs.statSync(path.join(projectRoot, scriptName)).isFile();
  } catch {
    return false;
  }
}

function publicLoadState() {
  const state = readSettingsFile(projectRoot);
  return {
    ok: true,
    state: publicSettingsState(state),
    projectRoot,
    settingsPath: state.settingsPath,
    platform: process.platform,
    workflowAvailable: process.platform === 'win32',
    scripts: {
      setup: scriptExists('setup_session.bat'),
      finish: scriptExists('finish_session.bat')
    }
  };
}

function senderIsTrusted(event) {
  if (!mainWindow || mainWindow.isDestroyed()) {
    return false;
  }
  if (event.sender !== mainWindow.webContents) {
    return false;
  }
  const frame = event.senderFrame;
  return Boolean(frame && frame === mainWindow.webContents.mainFrame && frame.url === EXPECTED_FRAME_URL);
}

function handle(channel, callback) {
  ipcMain.handle(channel, async (event, ...args) => {
    if (!senderIsTrusted(event)) {
      return { ok: false, code: 'FORBIDDEN', message: 'Origem da chamada não autorizada.' };
    }
    try {
      return await callback(...args);
    } catch (error) {
      return { ok: false, code: 'INTERNAL', message: error && error.message ? error.message : 'Falha inesperada.' };
    }
  });
}

function on(channel, callback) {
  ipcMain.on(channel, (event, ...args) => {
    if (!senderIsTrusted(event)) {
      return;
    }
    callback(...args);
  });
}

function pruneConfirmations() {
  const now = Date.now();
  for (const [token, pending] of pendingConfirmations) {
    if (now > pending.expiresAt) {
      pendingConfirmations.delete(token);
    }
  }
}

function sendWorkflowStatus(status) {
  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.webContents.send('workflow:status', status);
  }
}

function workflowStatus() {
  if (!activeWorkflow) {
    return { running: false };
  }
  return {
    running: true,
    pid: activeWorkflow.child.pid,
    mode: activeWorkflow.mode,
    startedAt: activeWorkflow.startedAt
  };
}

function isWorkflowBusy() {
  return launchGate.inFlight || launchGate.active || Boolean(activeWorkflow);
}

function showCloseBlocked() {
  if (closeBlockedPromptOpen || !mainWindow || mainWindow.isDestroyed()) {
    return;
  }
  closeBlockedPromptOpen = true;
  dialog.showMessageBox(mainWindow, {
    type: 'info',
    buttons: ['Continuar acompanhando'],
    defaultId: 0,
    title: 'Workflow em execução',
    message: 'O aplicativo não pode ser fechado enquanto o workflow estiver em execução.',
    detail: 'Aguarde o console terminar. O aplicativo mostrará o código de saída observado.'
  }).finally(() => {
    closeBlockedPromptOpen = false;
  });
}

/**
 * One fixed helper performs the Windows-only confirmation handshake: acquire a
 * named mutex (duplicate guard), open settings.json with FileShare.Read (no
 * external writes while the workflow starts/runs), wait for GO, then start the
 * system cmd through Start-Process -WindowStyle Normal -PassThru, waits only
 * for that cmd process, and propagates its exit code. No settings value is
 * placed in the command string.
 */


function createHelperProtocol(child) {
  let output = '';
  let allOutput = '';
  let exited = null;
  let spawnError = null;

  child.stdout.on('data', (chunk) => {
    const text = chunk.toString('utf8');
    output += text;
    allOutput += text;
  });
  child.stderr.on('data', (chunk) => {
    allOutput += chunk.toString('utf8');
  });
  child.on('exit', (code, signal) => {
    exited = { code, signal: signal || null };
  });
  child.on('error', (error) => {
    spawnError = error;
  });

  return {
    waitFor(pattern, timeoutMs) {
      return new Promise((resolve) => {
        const started = Date.now();
        const tick = () => {
          const match = pattern.exec(output);
          if (match) {
            output = output.slice(match.index + match[0].length);
            cleanup();
            resolve({ ok: true, match, line: match[0] });
            return;
          }
          if (spawnError) {
            cleanup();
            resolve({ ok: false, error: spawnError, output: allOutput });
            return;
          }
          if (exited) {
            cleanup();
            resolve({ ok: false, exited, output: allOutput });
            return;
          }
          if (Date.now() - started > timeoutMs) {
            cleanup();
            resolve({ ok: false, timeout: true, output: allOutput });
          }
        };
        const interval = setInterval(tick, 20);
        const cleanup = () => clearInterval(interval);
        tick();
      });
    },
    send(line) {
      try {
        child.stdin.write(`${line}\n`);
      } catch {
        // The helper will report its own exit.
      }
    },
    get allOutput() {
      return allOutput;
    }
  };
}

function stopHelper(helper) {
  if (!helper) {
    return;
  }
  try {
    helper.protocol.send('CANCEL');
    helper.child.stdin.end();
  } catch {
    // Ignore.
  }
  const timer = setTimeout(() => {
    try {
      helper.child.kill();
    } catch {
      // Best effort.
    }
  }, 2000);
  timer.unref?.();
}

function acquireLaunchHelper(settingsPath, plan, childEnvironment, resolvedPowerShell) {
  return new Promise((resolve) => {
    const powershell = resolvedPowerShell || resolveSystemPowerShell({ systemRoot: currentSystemRoot() });
    if (!powershell) {
      resolve({
        ok: false,
        code: 'POWERSHELL_MISSING',
        message: 'O Windows PowerShell 5.1 não foi encontrado no caminho do sistema.'
      });
      return;
    }
    const environment = {
      ...childEnvironment,
      SESSIONAPP_SETTINGS_PATH: settingsPath,
      SESSIONAPP_WORKDIR: plan.cwd,
      SESSIONAPP_SCRIPT: plan.scriptName,
      SESSIONAPP_CMD: plan.fileName
    };
    const child = spawn(
      powershell,
      ['-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', LAUNCH_HELPER_SCRIPT],
      {
        env: environment,
        windowsHide: true,
        stdio: ['pipe', 'pipe', 'pipe']
      }
    );
    const protocol = createHelperProtocol(child);
    protocol.waitFor(/LOCKED|BUSY|ERROR:([^\r\n]*)/, HELPER_TIMEOUT_MS).then((result) => {
      if (!result.ok) {
        stopHelper({ child, protocol });
        resolve({
          ok: false,
          code: 'LOCK_FAILED',
          message: result.output && result.output.includes('ERROR:')
            ? result.output.split('ERROR:').pop().trim()
            : 'Não foi possível proteger o settings.json. Feche outros editores e tente novamente.'
        });
        return;
      }
      if (result.line === 'BUSY') {
        stopHelper({ child, protocol });
        resolve({ ok: false, code: 'ALREADY_RUNNING', message: 'Já existe um workflow em execução.' });
        return;
      }
      if (result.line.startsWith('ERROR:')) {
        stopHelper({ child, protocol });
        resolve({ ok: false, code: 'LOCK_FAILED', message: result.line.slice(6) });
        return;
      }
      resolve({ ok: true, child, protocol });
    });
  });
}

function helperErrorMessage(output) {
  const marker = output.lastIndexOf('ERROR:');
  if (marker < 0) {
    return null;
  }
  return output.slice(marker + 6).split(/\r?\n/)[0].trim();
}

function finishWorkflow(workflow, code, signal, errorMessageOverride) {
  if (workflow.finished) {
    return;
  }
  workflow.finished = true;
  if (activeWorkflow === workflow) {
    activeWorkflow = null;
  }
  launchGate.finish();
  const errorMessage = errorMessageOverride || helperErrorMessage(workflow.protocol.allOutput);
  sendWorkflowStatus({
    running: false,
    state: errorMessage ? 'failed' : 'exited',
    mode: workflow.mode,
    startedAt: workflow.startedAt,
    endedAt: new Date().toISOString(),
    exitCode: typeof code === 'number' ? code : null,
    signal: signal || null,
    message: errorMessage
      ? `O console do workflow não pôde ser aberto: ${errorMessage}`
      : 'Processo finalizado. Confira o console para o resultado do workflow.'
  });
}

async function startWorkflow(pending, payload) {
  if (activeWorkflow) {
    return { ok: false, code: 'ALREADY_RUNNING', message: 'Já existe um workflow em execução.' };
  }
  if (process.platform !== 'win32') {
    return { ok: false, code: 'WINDOWS_ONLY', message: 'A execução do workflow está disponível apenas no Windows.' };
  }
  if (pending.requiresNoCopyAcknowledgment && payload.noCopyAcknowledged !== true) {
    return {
      ok: false,
      code: 'NO_COPY_NOT_ACKNOWLEDGED',
      message: 'Confirme que entende que o projeto será apagado sem cópia.'
    };
  }

  let state = readSettingsFile(projectRoot);
  if (!state.valid) {
    return { ok: false, code: 'INVALID_SETTINGS', message: 'O settings.json precisa ser corrigido antes de iniciar.', state: publicSettingsState(state) };
  }

  if (pending.settingsWillBeCreated && !state.exists) {
    const created = await ensureSettingsFile(projectRoot);
    if (!created.ok) {
      return { ok: false, code: created.code, message: created.message };
    }
    state = readSettingsFile(projectRoot);
  }

  const beforeHelper = verifyPendingSettings(pending, state, { allowCreated: pending.settingsWillBeCreated });
  if (!beforeHelper.ok) {
    return beforeHelper;
  }

  const plan = buildLaunchPlan({
    projectRoot,
    mode: pending.mode,
    platform: process.platform,
    systemRoot: currentSystemRoot()
  });
  if (!plan.ok) {
    return plan;
  }

  const powershell = resolveSystemPowerShell({ systemRoot: currentSystemRoot() });
  if (!powershell) {
    return {
      ok: false,
      code: 'POWERSHELL_MISSING',
      message: 'O Windows PowerShell 5.1 não foi encontrado no caminho do sistema.'
    };
  }
  const childEnvironment = buildChildEnvironment(state.values, process.env, {
    powershellDirectory: path.win32.dirname(powershell)
  });
  const helper = await acquireLaunchHelper(state.settingsPath, plan, childEnvironment, powershell);
  if (!helper.ok) {
    return helper;
  }

  const lockedState = readSettingsFile(projectRoot);
  const lockedCheck = verifyPendingSettings(pending, lockedState, { allowCreated: pending.settingsWillBeCreated });
  if (!lockedCheck.ok) {
    stopHelper(helper);
    return lockedCheck;
  }
  if (lockedState.revision !== state.revision) {
    stopHelper(helper);
    return { ok: false, code: 'SETTINGS_CHANGED', message: 'O settings.json mudou antes de o console abrir. Nada foi iniciado.' };
  }

  const workflow = {
    child: helper.child,
    protocol: helper.protocol,
    mode: pending.mode,
    startedAt: new Date().toISOString(),
    finished: false,
    startConfirmed: false,
    preStartExit: null
  };

  helper.child.on('exit', (code, signal) => {
    if (!workflow.startConfirmed) {
      workflow.preStartExit = { code, signal };
      return;
    }
    finishWorkflow(workflow, code, signal);
  });
  helper.child.on('error', (error) => {
    if (!workflow.startConfirmed) {
      workflow.preStartExit = { error };
      return;
    }
    finishWorkflow(workflow, 3, null, `O console do workflow não pôde ser iniciado: ${error.message}`);
  });

  helper.protocol.send('GO');
  const started = await helper.protocol.waitFor(/STARTING|ERROR:([^\r\n]*)/, HELPER_TIMEOUT_MS);

  if (started.ok && started.line.startsWith('ERROR:')) {
    // The helper reported a pre-cmd failure. It is safe to release because no
    // cmd process was created.
    stopHelper(helper);
    return {
      ok: false,
      code: 'LAUNCH_FAILED',
      message: started.line.slice(6)
    };
  }

  if (!started.ok && started.error) {
    stopHelper(helper);
    return {
      ok: false,
      code: 'LAUNCH_FAILED',
      message: `O console do workflow não pôde ser iniciado: ${started.error.message}`
    };
  }

  // A timeout or a helper exit before STARTING is not proof that cmd is dead.
  // Never kill the helper or release its lock after GO on unknown startup.
  workflow.startConfirmed = true;
  activeWorkflow = workflow;
  launchGate.activate();

  sendWorkflowStatus({
    running: true,
    state: 'running',
    pid: helper.child.pid,
    mode: workflow.mode,
    startedAt: workflow.startedAt,
    startupUnconfirmed: Boolean(!started.ok || !started.line || !started.line.startsWith('STARTING'))
  });

  if (workflow.preStartExit) {
    finishWorkflow(workflow, workflow.preStartExit.code, workflow.preStartExit.signal);
  } else if (helper.child.exitCode !== null) {
    finishWorkflow(workflow, helper.child.exitCode, null);
  }

  return { ok: true, mode: workflow.mode, startedAt: workflow.startedAt };
}

function registerIpc() {
  handle('settings:load', async () => publicLoadState());

  handle('settings:save', async (values, revision) => {
    if (typeof revision !== 'string' || revision.length > 200) {
      return { ok: false, code: 'INVALID_REQUEST', message: 'Revisão de configuração inválida.' };
    }
    if (!values || typeof values !== 'object' || Array.isArray(values)) {
      return { ok: false, code: 'INVALID_REQUEST', message: 'Configuração inválida.' };
    }
    const valueErrors = validateValues(values);
    if (valueErrors.length > 0) {
      return { ok: false, code: 'INVALID_VALUES', errors: valueErrors };
    }
    return saveSettingsFile(projectRoot, values, revision);
  });

  handle('workflow:preview', async (mode, values) => {
    if (!isMode(mode)) {
      return { ok: false, code: 'INVALID_MODE', message: 'Modo de sessão inválido.' };
    }
    if (!values || typeof values !== 'object' || Array.isArray(values)) {
      return { ok: false, code: 'INVALID_REQUEST', message: 'Configuração inválida.' };
    }
    return previewFor(mode, values);
  });

  handle('workflow:prepare', async (mode) => {
    if (!isMode(mode)) {
      return { ok: false, code: 'INVALID_MODE', message: 'Modo de sessão inválido.' };
    }
    if (closeRequested || allowClose) {
      return { ok: false, code: 'APP_CLOSING', message: 'O aplicativo está sendo fechado.' };
    }
    pruneConfirmations();
    if (isWorkflowBusy()) {
      return { ok: false, code: 'ALREADY_RUNNING', message: 'Já existe um workflow em execução.' };
    }
    const state = readSettingsFile(projectRoot);
    if (!state.valid) {
      return {
        ok: false,
        code: 'INVALID_SETTINGS',
        message: 'O settings.json atual é inválido. Corrija o arquivo e recarregue.',
        errors: state.errors,
        state: publicSettingsState(state)
      };
    }

    const preview = previewFor(mode, state.values);
    if (!preview.ok) {
      return preview;
    }
    if (preview.issues.length > 0) {
      return { ok: false, code: 'INVALID_VALUES', message: 'Corrija os campos destacados antes de iniciar.', errors: preview.issues };
    }

    const token = crypto.randomBytes(24).toString('hex');
    const pending = {
      mode,
      token,
      revision: state.revision,
      behaviorSignature: behaviorSignature(state.values),
      settingsWillBeCreated: !state.exists,
      settingsPath: state.settingsPath,
      requiresNoCopyAcknowledgment: preview.requiresNoCopyAcknowledgment,
      createdAt: Date.now(),
      expiresAt: Date.now() + CONFIRMATION_TTL_MS
    };
    pendingConfirmations.set(token, pending);

    return {
      ok: true,
      token,
      mode,
      impact: preview.impact,
      requiresNoCopyAcknowledgment: preview.requiresNoCopyAcknowledgment,
      settingsWillBeCreated: pending.settingsWillBeCreated,
      settingsPath: state.settingsPath
    };
  });

  handle('workflow:launch', async (payload) => {
    if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
      return { ok: false, code: 'INVALID_REQUEST', message: 'Confirmação inválida.' };
    }
    const { token, mode, noCopyAcknowledged } = payload;
    if (typeof token !== 'string' || !isMode(mode) || typeof noCopyAcknowledged !== 'boolean') {
      return { ok: false, code: 'INVALID_REQUEST', message: 'Confirmação inválida.' };
    }
    if (closeRequested || allowClose) {
      return { ok: false, code: 'APP_CLOSING', message: 'O aplicativo está sendo fechado.' };
    }
    if (!launchGate.begin()) {
      return { ok: false, code: 'ALREADY_RUNNING', message: 'Já existe um workflow em execução.' };
    }

    try {
      const pending = pendingConfirmations.get(token);
      if (!pending) {
        return { ok: false, code: 'CONFIRMATION_EXPIRED', message: 'Esta confirmação expirou. Inicie novamente.' };
      }
      if (pending.mode !== mode) {
        pendingConfirmations.delete(token);
        return { ok: false, code: 'CONFIRMATION_EXPIRED', message: 'Esta confirmação não corresponde ao modo escolhido.' };
      }
      if (Date.now() > pending.expiresAt) {
        pendingConfirmations.delete(token);
        return { ok: false, code: 'CONFIRMATION_EXPIRED', message: 'Esta confirmação expirou. Inicie novamente.' };
      }
      const result = await startWorkflow(pending, { noCopyAcknowledged });
      const staleCodes = new Set(['INVALID_SETTINGS', 'SETTINGS_CHANGED', 'SETTINGS_UNREADABLE']);
      if (result.ok || staleCodes.has(result.code)) {
        pendingConfirmations.delete(token);
      }
      return result;
    } finally {
      if (!launchGate.active) {
        launchGate.fail();
      }
    }
  });

  handle('workflow:cancel', async (token) => {
    if (typeof token === 'string') {
      pendingConfirmations.delete(token);
    }
    return { ok: true };
  });

  handle('workflow:status', async () => workflowStatus());

  on('app:close-ready', () => {
    if (!closeRequested) {
      return;
    }
    if (isWorkflowBusy()) {
      closeRequested = false;
      if (closeTimer) {
        clearTimeout(closeTimer);
        closeTimer = null;
      }
      showCloseBlocked();
      return;
    }
    if (closeTimer) {
      clearTimeout(closeTimer);
      closeTimer = null;
    }
    allowClose = true;
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.close();
    }
  });

  on('app:close-cancelled', () => {
    closeRequested = false;
    if (closeTimer) {
      clearTimeout(closeTimer);
      closeTimer = null;
    }
  });
}

function createWindow() {
  Menu.setApplicationMenu(null);
  mainWindow = new BrowserWindow({
    width: 1120,
    height: 800,
    minWidth: 640,
    minHeight: 500,
    backgroundColor: '#e7e5dc',
    title: 'Sessão de prova',
    show: false,
    autoHideMenuBar: true,
    webPreferences: {
      preload: PRELOAD_PATH,
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      webSecurity: true,
      allowRunningInsecureContent: false,
      spellcheck: false,
      devTools: !app.isPackaged
    }
  });

  mainWindow.once('ready-to-show', () => mainWindow.show());
  mainWindow.webContents.on('will-navigate', (event) => event.preventDefault());
  mainWindow.webContents.on('will-attach-webview', (event) => event.preventDefault());
  mainWindow.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));

  mainWindow.on('close', (event) => {
    if (isWorkflowBusy()) {
      event.preventDefault();
      allowClose = false;
      closeRequested = false;
      if (closeTimer) {
        clearTimeout(closeTimer);
        closeTimer = null;
      }
      showCloseBlocked();
      return;
    }

    if (allowClose) {
      return;
    }
    event.preventDefault();

    if (closeRequested) {
      return;
    }
    closeRequested = true;
    mainWindow.webContents.send('app:request-close');
    closeTimer = setTimeout(() => {
      closeTimer = null;
      closeRequested = false;
      if (!mainWindow || mainWindow.isDestroyed()) {
        return;
      }
      dialog.showMessageBox(mainWindow, {
        type: 'warning',
        buttons: ['Continuar no aplicativo', 'Descartar e fechar'],
        defaultId: 0,
        cancelId: 0,
        title: 'Salvamento não confirmado',
        message: 'Não foi possível confirmar o salvamento das alterações antes de fechar.',
        detail: 'O aplicativo continuará aberto para você tentar novamente. Fechar agora descarta explicitamente as alterações não salvas.'
      }).then(({ response }) => {
        if (response !== 1 || !mainWindow || mainWindow.isDestroyed()) {
          return;
        }
        if (isWorkflowBusy()) {
          showCloseBlocked();
          return;
        }
        allowClose = true;
        mainWindow.close();
      });
    }, CLOSE_RESPONSE_TIMEOUT_MS);
  });

  mainWindow.on('closed', () => {
    mainWindow = null;
  });

  mainWindow.loadFile(INDEX_PATH);
}

const hasSingleInstanceLock = app.requestSingleInstanceLock();
if (!hasSingleInstanceLock) {
  app.quit();
} else {
  app.on('second-instance', () => {
    if (mainWindow) {
      if (mainWindow.isMinimized()) {
        mainWindow.restore();
      }
      mainWindow.focus();
    }
  });

  app.whenReady().then(() => {
    app.setAppUserModelId('br.ifsul.sessao-de-prova');
    nativeTheme.themeSource = 'light';
    registerIpc();
    createWindow();

    app.on('activate', () => {
      if (BrowserWindow.getAllWindows().length === 0) {
        createWindow();
      }
    });
  });

  app.on('window-all-closed', () => {
    app.quit();
  });
}
