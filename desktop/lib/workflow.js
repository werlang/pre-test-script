'use strict';

const fs = require('node:fs');
const path = require('node:path');
const {
  SETTINGS_DEFINITIONS,
  impactFor,
  validateValues,
  workflowIssues,
  trimDotNet,
  behaviorSignature
} = require('./settings');

const SETTING_ENV_BY_KEY = new Map(SETTINGS_DEFINITIONS.map((definition) => [definition.key, definition.env]));

const WORKFLOW_SCRIPTS = Object.freeze({
  setup: 'setup_session.bat',
  finish: 'finish_session.bat'
});

function isMode(mode) {
  return mode === 'setup' || mode === 'finish';
}

function workflowScriptFor(mode) {
  if (!isMode(mode)) {
    throw new Error('Modo de sessão inválido.');
  }
  return WORKFLOW_SCRIPTS[mode];
}

/**
 * Build the only command the app is allowed to start. The mode is a closed
 * enum, the script name is fixed, and the command string contains no settings
 * or other user-provided values. The interactive console is left visible.
 */
function buildLaunchPlan(options) {
  const {
    projectRoot,
    mode,
    platform = process.platform,
    systemRoot = process.env.SystemRoot || 'C:\\Windows',
    fileExists = (candidate) => {
      try {
        return fs.statSync(candidate).isFile();
      } catch {
        return false;
      }
    }
  } = options || {};

  if (!isMode(mode)) {
    return { ok: false, code: 'INVALID_MODE', message: 'Modo de sessão inválido.' };
  }
  if (platform !== 'win32') {
    return {
      ok: false,
      code: 'WINDOWS_ONLY',
      message: 'A execução do workflow está disponível apenas no Windows.'
    };
  }

  let scriptName;
  try {
    scriptName = workflowScriptFor(mode);
  } catch (error) {
    return { ok: false, code: 'INVALID_MODE', message: error.message };
  }

  const scriptPath = path.join(projectRoot, scriptName);
  if (!fileExists(scriptPath)) {
    return {
      ok: false,
      code: 'SCRIPT_MISSING',
      message: `O arquivo ${scriptName} não foi encontrado na pasta do projeto.`,
      scriptPath
    };
  }

  return {
    ok: true,
    mode,
    scriptName,
    scriptPath,
    fileName: path.win32.join(systemRoot, 'System32', 'cmd.exe'),
    args: ['/d', '/c', `.\\${scriptName}`],
    cwd: projectRoot
  };
}

function dedupeIssues(issues) {
  const seen = new Set();
  const result = [];
  for (const issue of issues) {
    const id = `${issue.key || ''}\u0000${issue.message}`;
    if (!seen.has(id)) {
      seen.add(id);
      result.push(issue);
    }
  }
  return result;
}

function verifyPendingSettings(pending, state, options = {}) {
  if (!state || state.valid !== true) {
    return {
      ok: false,
      code: 'SETTINGS_UNREADABLE',
      message: 'O settings.json não pôde ser lido como uma configuração válida. Nada foi iniciado e os padrões não serão usados no lugar da confirmação.'
    };
  }
  if (!state.exists) {
    return {
      ok: false,
      code: 'SETTINGS_CHANGED',
      message: 'O settings.json não existe mais. Recarregue e confirme novamente.'
    };
  }
  if (behaviorSignature(state.values) !== pending.behaviorSignature) {
    return {
      ok: false,
      code: 'SETTINGS_CHANGED',
      message: 'O settings.json mudou depois da confirmação. Recarregue e confirme novamente.'
    };
  }
  if (options.allowCreated !== true && state.revision !== pending.revision) {
    return {
      ok: false,
      code: 'SETTINGS_CHANGED',
      message: 'O settings.json mudou depois da confirmação. Recarregue e confirme novamente.'
    };
  }
  return { ok: true };
}

function previewFor(mode, values) {
  if (!isMode(mode)) {
    return { ok: false, code: 'INVALID_MODE', message: 'Modo de sessão inválido.' };
  }
  const impact = impactFor(mode, values);
  const issues = dedupeIssues([...validateValues(values), ...workflowIssues(mode, values)]);
  return {
    ok: true,
    mode,
    impact,
    issues,
    requiresNoCopyAcknowledgment: mode === 'finish' && values.copyProjectBack !== true && values.cleanup === true
  };
}

const STRIPPED_ENVIRONMENT = new Set([
  'WAMP_AUTOSTART',
  'DB_FILE',
  'SETUP_WAMP_SKIP_MONITOR',
  'SETUP_WAMP_SKIP_CODE_LAUNCH',
  'SETUP_WAMP_SKIP_RECYCLE_BIN',
  'CLEANUP_WAMP_NO_PAUSE',
  'IMPORT_DATABASE_NO_PAUSE',
  'START_WAMP_NO_PAUSE'
]);

/**
 * Build a deterministic child environment. Ambient internal switches are
 * stripped, then every confirmed setting is preseeded with its reader env name.
 * If Read-Settings.ps1 fails silently, the child cannot fall back to a
 * destructive default that was not shown in the confirmation.
 */
function buildChildEnvironment(values, baseEnvironment = process.env, options = {}) {
  const environment = { ...baseEnvironment };
  const basePathKey = Object.keys(baseEnvironment).find((key) => key.toUpperCase() === 'PATH');
  const basePathValue = basePathKey ? baseEnvironment[basePathKey] : '';
  for (const key of Object.keys(environment)) {
    const upper = key.toUpperCase();
    if (
      upper.startsWith('CFG_')
      || upper.startsWith('SESSIONAPP_')
      || upper === 'WAMP_WWW'
      || upper === 'SOURCE_FOLDER'
      || upper === 'PATH'
      || STRIPPED_ENVIRONMENT.has(upper)
    ) {
      delete environment[key];
    }
  }

  for (const definition of SETTINGS_DEFINITIONS) {
    const envName = SETTING_ENV_BY_KEY.get(definition.key);
    if (definition.type === 'boolean') {
      environment[envName] = values[definition.key] === true ? '1' : '0';
      continue;
    }
    const text = trimDotNet(values[definition.key] || '');
    if (definition.key === 'wampFolder') {
      environment[envName] = text || 'C:\\wamp64\\www';
    } else if (text) {
      environment[envName] = text;
    } else {
      delete environment[envName];
    }
  }

  // Keep the inbox PowerShell reachable even when PATH is empty or lacks
  // System32\WindowsPowerShell\v1.0.
  const pathParts = String(basePathValue || '').split(';').map((part) => part.trim()).filter(Boolean);
  if (options.powershellDirectory) {
    const exists = pathParts.some((part) => part.toLowerCase() === options.powershellDirectory.toLowerCase());
    if (!exists) {
      pathParts.unshift(options.powershellDirectory);
    }
  }
  if (pathParts.length > 0) {
    environment.PATH = pathParts.join(';');
  } else {
    delete environment.PATH;
  }

  return environment;
}

module.exports = {
  WORKFLOW_SCRIPTS,
  isMode,
  workflowScriptFor,
  buildLaunchPlan,
  previewFor,
  buildChildEnvironment,
  verifyPendingSettings
};
