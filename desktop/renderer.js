'use strict';

const api = window.sessionApp;

const elements = {
  projectPath: document.getElementById('project-path'),
  settingsFile: document.getElementById('settings-file'),
  settingsWarning: document.getElementById('settings-warning'),
  notice: document.getElementById('notice'),
  noticeTitle: document.getElementById('notice-title'),
  noticeText: document.getElementById('notice-text'),
  noticeRetry: document.getElementById('notice-retry'),
  noticeReload: document.getElementById('notice-reload'),
  impactTitle: document.getElementById('impact-heading'),
  impactSummary: document.getElementById('impact-summary'),
  impactLead: document.getElementById('impact-lead'),
  impactDetails: document.getElementById('impact-details'),
  impactToggle: document.getElementById('impact-toggle'),
  impactList: document.getElementById('impact-list'),
  saveState: document.getElementById('save-state'),
  startButton: document.getElementById('start-button'),
  workflowState: document.getElementById('workflow-state'),
  commandHint: document.getElementById('command-hint'),
  modeSetup: document.getElementById('mode-setup'),
  modeFinish: document.getElementById('mode-finish'),
  settingsGroups: document.getElementById('settings-groups'),
  confirmDialog: document.getElementById('confirm-dialog'),
  confirmTitle: document.getElementById('confirm-title'),
  confirmIntro: document.getElementById('confirm-intro'),
  confirmImpact: document.getElementById('confirm-impact'),
  confirmError: document.getElementById('confirm-error'),
  confirmStart: document.getElementById('confirm-start'),
  noCopyAck: document.getElementById('no-copy-ack'),
  noCopyCheckbox: document.getElementById('no-copy-checkbox'),
  reloadDialog: document.getElementById('reload-dialog'),
  reloadConfirm: document.getElementById('reload-confirm')
};

const inputs = Array.from(document.querySelectorAll('[data-key]'));
const modeInputs = [elements.modeSetup, elements.modeFinish];

const state = {
  mode: 'setup',
  values: {},
  revision: null,
  valid: false,
  exists: true,
  dirty: false,
  changeVersion: 0,
  saving: false,
  saveError: null,
  externalConflict: false,
  previewIssues: [],
  impactCount: 0,
  unknownKeys: [],
  warnings: [],
  scripts: { setup: true, finish: true },
  workflowAvailable: true,
  settingsPath: '',
  projectRoot: '',
  running: false,
  preparing: false,
  closing: false,
  confirmation: null,
  confirmationToken: null,
  confirmationBusy: false,
  lastStatusText: 'Pronto para começar.',
  lastStatusKind: '',
  launchStatusReceived: false,
  conflictRecoveryPath: null
};

let saveTimer = null;
let previewTimer = null;
let saveInFlight = null;

function formatTime() {
  return new Date().toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' });
}

function setSaveState(text, kind = '') {
  elements.saveState.textContent = text;
  elements.saveState.className = `save-state${kind ? ` save-state--${kind}` : ''}`;
}

function fieldInput(key) {
  return document.querySelector(`[data-key="${key}"]`);
}

function fieldError(key) {
  const element = document.getElementById(`${key}-error`);
  return element || null;
}

function clearFieldErrors() {
  for (const input of inputs) {
    input.removeAttribute('aria-invalid');
    const error = fieldError(input.dataset.key);
    if (error) {
      error.hidden = true;
      error.textContent = '';
    }
  }
}

function applyFieldErrors(issues) {
  clearFieldErrors();
  const seen = new Set();
  for (const issue of issues || []) {
    if (!issue || !issue.key || seen.has(issue.key)) {
      continue;
    }
    seen.add(issue.key);
    const input = fieldInput(issue.key);
    const error = fieldError(issue.key);
    if (input) {
      input.setAttribute('aria-invalid', 'true');
    }
    if (error) {
      error.textContent = issue.message;
      error.hidden = false;
    }
  }
}

function collectValues() {
  const values = {};
  for (const input of inputs) {
    const key = input.dataset.key;
    values[key] = input.type === 'checkbox' ? input.checked : input.value;
  }
  return values;
}

function setFormValues(values) {
  for (const input of inputs) {
    const key = input.dataset.key;
    if (input.type === 'checkbox') {
      input.checked = values[key] === true;
    } else {
      input.value = typeof values[key] === 'string' ? values[key] : '';
    }
  }
}

function setFormDisabled(disabled) {
  for (const input of inputs) {
    input.disabled = disabled;
  }
  for (const input of modeInputs) {
    input.disabled = disabled;
  }
}

function renderImpact(target, items) {
  target.replaceChildren();
  for (const item of items || []) {
    const li = document.createElement('li');
    const severity = ['info', 'warning', 'danger'].includes(item.severity) ? item.severity : 'info';
    li.className = `impact--${severity}`;
    const text = document.createElement('span');
    text.textContent = item.text;
    li.appendChild(text);
    target.appendChild(li);
  }
}

function currentScriptMissing() {
  return state.scripts && state.scripts[state.mode] === false;
}

function currentBanner() {
  if (!state.valid) {
    return {
      kind: 'error',
      title: 'settings.json inválido',
      text: `${(state.errors || []).map((error) => error.message).join('\n') || 'O arquivo precisa ser corrigido.'}\nO arquivo não será sobrescrito pelo aplicativo. Corrija-o e recarregue.`,
      reload: true
    };
  }
  if (state.externalConflict) {
    const recovery = state.conflictRecoveryPath
      ? `\nUma cópia de recuperação foi preservada em: ${state.conflictRecoveryPath}`
      : '';
    return {
      kind: 'error',
      title: 'Arquivo alterado fora do aplicativo',
      text: `O settings.json mudou desde a última leitura. Recarregue o arquivo e tente novamente. As edições não salvas serão descartadas.${recovery}`,
      reload: true
    };
  }
  if (state.saveError) {
    return {
      kind: 'error',
      title: state.saveError.title,
      text: state.saveError.text,
      retry: true
    };
  }
  if (currentScriptMissing()) {
    const name = state.mode === 'setup' ? 'setup_session.bat' : 'finish_session.bat';
    return {
      kind: 'warning',
      title: 'Script do workflow ausente',
      text: `${name} não foi encontrado na pasta do aplicativo. Coloque o arquivo antes de iniciar.`
    };
  }
  if (!state.exists) {
    return {
      kind: 'info',
      title: 'Sem settings.json',
      text: 'Os padrões serão usados. A primeira alteração cria o arquivo; ao iniciar, ele será criado vazio para proteger a confirmação.'
    };
  }
  return null;
}

function renderBanner() {
  const banner = currentBanner();
  if (!banner) {
    elements.notice.hidden = true;
    return;
  }
  elements.notice.hidden = false;
  elements.notice.className = `notice notice--${banner.kind}`;
  elements.noticeTitle.textContent = banner.title;
  elements.noticeText.textContent = banner.text;
  elements.noticeRetry.hidden = !banner.retry;
  elements.noticeReload.hidden = !banner.reload;
}

function updateAction() {
  const blocked = state.running
    || state.preparing
    || !state.valid
    || state.externalConflict
    || state.previewIssues.length > 0
    || currentScriptMissing();
  elements.startButton.disabled = blocked;
  if (state.running) {
    elements.startButton.textContent = 'Executando…';
  } else {
    elements.startButton.textContent = state.mode === 'setup' ? 'Preparar sessão' : 'Encerrar sessão';
  }
}

function setWorkflowMessage(text, kind = '') {
  state.lastStatusText = text;
  state.lastStatusKind = kind;
  elements.workflowState.textContent = text;
  elements.workflowState.className = `workflow-state${kind ? ` workflow-state--${kind}` : ''}`;
}

async function refreshPreview() {
  const result = await api.previewImpact(state.mode, collectValues());
  if (!result || !result.ok) {
    state.previewIssues = [];
    applyFieldErrors([]);
    updateAction();
    return;
  }
  state.previewIssues = Array.isArray(result.issues) ? result.issues : [];
  applyFieldErrors(state.previewIssues);
  const items = result.impact.items || [];
  renderImpact(elements.impactList, items);
  state.impactCount = items.length;
  const lead = items.find((entry) => entry.severity === 'danger')
    || items.find((entry) => entry.severity === 'warning')
    || items[0];
  elements.impactLead.className = `impact-lead${lead && lead.severity !== 'info' ? ` impact-lead--${lead.severity}` : ''}`;
  const leadText = lead ? lead.text : 'Nenhum efeito calculado.';
  elements.impactLead.textContent = leadText.length > 170 ? `${leadText.slice(0, 167)}…` : leadText;
  elements.impactLead.title = leadText;
  const detailsVisible = !elements.impactDetails.hidden;
  elements.impactToggle.textContent = detailsVisible
    ? 'Ocultar efeitos'
    : `Ver todos os efeitos (${state.impactCount})`;
  elements.impactToggle.setAttribute('aria-expanded', detailsVisible ? 'true' : 'false');

  const noCopy = result.impact.noCopyAndCleanup === true;
  if (noCopy) {
    elements.impactSummary.textContent = 'Atenção: o projeto será apagado sem cópia.';
  } else {
    const parts = [];
    if (result.impact.cleanup === true) {
      parts.push('limpeza');
    }
    if (state.mode === 'setup' && result.impact.copyProject === true) {
      parts.push('cópia para o WAMP');
    }
    if (state.mode === 'finish' && result.impact.copyProjectBack === true) {
      parts.push('cópia do projeto');
    }
    const subject = state.mode === 'setup' ? 'A preparação' : 'O encerramento';
    elements.impactSummary.textContent = parts.length > 0
      ? `${subject} inclui ${parts.join(' e ')}.`
      : `${subject} não inclui limpeza nem cópia.`;
  }
  updateAction();
}

function schedulePreview() {
  clearTimeout(previewTimer);
  previewTimer = setTimeout(() => {
    previewTimer = null;
    refreshPreview();
  }, 120);
}

function markDirty() {
  state.dirty = true;
  state.changeVersion += 1;
  setSaveState('Alterações não salvas', 'dirty');
  renderBanner();
}

function scheduleSave(delay = 650) {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => {
    saveTimer = null;
    saveNow();
  }, delay);
}

async function saveNow() {
  clearTimeout(saveTimer);
  saveTimer = null;
  if (!state.valid) {
    return false;
  }
  while (saveInFlight) {
    await saveInFlight.catch(() => {});
  }
  if (!state.dirty) {
    return true;
  }

  const version = state.changeVersion;
  const values = collectValues();
  const revision = state.revision;
  setSaveState('Salvando…');
  state.saving = true;
  saveInFlight = api.saveSettings(values, revision);

  let result;
  try {
    result = await saveInFlight;
  } catch (error) {
    result = { ok: false, code: 'IPC', message: error.message || 'Falha de comunicação com o processo principal.' };
  }
  saveInFlight = null;
  state.saving = false;

  if (!result || !result.ok) {
    if (result && result.code === 'CONFLICT') {
      state.externalConflict = true;
      state.conflictRecoveryPath = result.recoveryPath || null;
      state.saveError = null;
      setSaveState('Conflito: recarregue o arquivo', 'error');
    } else if (result && result.code === 'INVALID_VALUES') {
      state.previewIssues = result.errors || [];
      applyFieldErrors(state.previewIssues);
      setSaveState('Corrija os campos destacados', 'error');
    } else {
      state.saveError = {
        title: 'Não foi possível salvar',
        text: `${result && result.message ? result.message : 'Falha ao gravar o settings.json.'} Verifique se o arquivo não está aberto, bloqueado ou somente leitura e tente novamente.`
      };
      setSaveState('Não foi possível salvar', 'error');
    }
    renderBanner();
    updateAction();
    return false;
  }

  state.revision = result.state.revision;
  state.exists = result.state.exists;
  state.unknownKeys = result.state.unknownKeys || [];
  state.warnings = result.state.warnings || [];
  state.saveError = null;
  state.externalConflict = false;
  state.conflictRecoveryPath = null;
  if (state.changeVersion === version) {
    state.dirty = false;
  }
  setSaveState(`Salvo às ${formatTime()}`, 'ok');
  updateSettingsWarning();
  renderBanner();
  updateAction();
  if (state.dirty) {
    scheduleSave(250);
    return false;
  }
  return true;
}

async function flush() {
  clearTimeout(saveTimer);
  saveTimer = null;
  if (!state.dirty && !saveInFlight) {
    return true;
  }
  if (!state.valid) {
    return false;
  }
  if (saveInFlight) {
    await saveInFlight.catch(() => {});
  }
  if (!state.dirty) {
    return true;
  }
  if (state.externalConflict) {
    renderBanner();
    return false;
  }
  return saveNow();
}

function updateSettingsWarning() {
  if (state.unknownKeys && state.unknownKeys.length > 0) {
    const names = state.unknownKeys.join(', ');
    elements.settingsWarning.textContent = `Chaves desconhecidas preservadas: ${names}.`;
    elements.settingsWarning.hidden = false;
  } else {
    elements.settingsWarning.hidden = true;
  }
}

function updateFileLabels() {
  elements.projectPath.textContent = state.projectRoot || '';
  elements.projectPath.title = state.projectRoot || '';
  elements.settingsFile.textContent = state.settingsPath
    ? `Arquivo de configuração: ${state.settingsPath}`
    : 'Arquivo de configuração: settings.json ao lado do aplicativo';
}

function applyLoadedState(result, options = {}) {
  const loaded = result.state;
  state.valid = loaded.valid === true;
  state.exists = loaded.exists === true;
  state.revision = loaded.revision;
  state.values = loaded.values;
  state.errors = loaded.errors || [];
  state.warnings = loaded.warnings || [];
  state.unknownKeys = loaded.unknownKeys || [];
  state.settingsPath = result.settingsPath || loaded.settingsPath || '';
  state.projectRoot = result.projectRoot || '';
  state.scripts = result.scripts || { setup: true, finish: true };
  state.workflowAvailable = result.workflowAvailable === true;
  state.dirty = false;
  state.changeVersion = 0;
  state.saveError = null;
  state.externalConflict = false;
  state.conflictRecoveryPath = null;
  state.previewIssues = [];
  clearFieldErrors();
  setFormValues(loaded.values);
  updateFileLabels();
  updateSettingsWarning();
  setFormDisabled(!state.valid || state.running);
  if (!options.quiet) {
    if (!state.valid) {
      setSaveState('Arquivo inválido — não será sobrescrito', 'error');
    } else if (!state.exists) {
      setSaveState('Padrões em uso', '');
    } else {
      setSaveState('Configuração carregada', 'ok');
    }
  }
  renderBanner();
  updateAction();
}

async function loadSettings(options = {}) {
  const result = await api.loadSettings();
  if (!result || !result.ok) {
    state.valid = false;
    state.errors = [{ message: result && result.message ? result.message : 'Não foi possível ler a configuração.' }];
    renderBanner();
    return false;
  }
  applyLoadedState(result, options);
  if (state.valid) {
    await refreshPreview();
  }
  return state.valid;
}

function withTimeout(promise, milliseconds) {
  return Promise.race([
    promise,
    new Promise((resolve) => setTimeout(() => resolve(false), milliseconds))
  ]);
}

function openReloadDialog() {
  elements.reloadDialog.showModal();
  const cancel = elements.reloadDialog.querySelector('button[value="cancel"]');
  if (cancel) {
    cancel.focus();
  }
}

function updateMode() {
  const mode = elements.modeFinish.checked ? 'finish' : 'setup';
  state.mode = mode;
  elements.impactTitle.textContent = mode === 'setup' ? 'Impacto da preparação' : 'Impacto do encerramento';
  updateAction();
  schedulePreview();
}

function updateConfirmButton() {
  const confirmation = state.confirmation;
  if (!confirmation) {
    return;
  }
  const ackRequired = confirmation.requiresNoCopyAcknowledgment === true;
  const ackGiven = !ackRequired || elements.noCopyCheckbox.checked;
  elements.confirmStart.disabled = confirmation === null || !ackGiven || state.confirmationBusy;
}

async function openConfirmation() {
  if (state.running || state.preparing) {
    return;
  }
  state.preparing = true;
  updateAction();
  try {
    const flushed = await flush();
    if (!flushed) {
      renderBanner();
      return;
    }
    await refreshPreview();
    if (state.previewIssues.length > 0) {
      renderBanner();
      return;
    }
    const result = await api.prepareWorkflow(state.mode);
    if (!result || !result.ok) {
      if (result && result.errors) {
        state.previewIssues = result.errors;
        applyFieldErrors(result.errors);
      }
      if (result && result.code === 'INVALID_SETTINGS') {
        state.valid = false;
        state.errors = result.errors || [{ message: result.message }];
        setFormDisabled(true);
      }
      if (result && result.code === 'SETTINGS_CHANGED') {
        state.externalConflict = true;
      }
      renderBanner();
      updateAction();
      return;
    }

    state.confirmation = result;
    state.confirmationToken = result.token;
    state.confirmationBusy = false;
    elements.confirmError.hidden = true;
    elements.noCopyCheckbox.checked = false;
    elements.noCopyAck.hidden = result.requiresNoCopyAcknowledgment !== true;
    elements.confirmTitle.textContent = state.mode === 'setup' ? 'Confirmar preparação' : 'Confirmar encerramento';
    elements.confirmStart.textContent = state.mode === 'setup' ? 'Preparar sessão' : 'Encerrar sessão';
    let intro = state.mode === 'setup'
      ? 'O console será aberto em uma janela separada. Confirme o impacto abaixo.'
      : 'O encerramento pode salvar o projeto, encerrar o monitor e limpar o computador.';
    if (result.settingsWillBeCreated) {
      intro += ' O settings.json ainda não existe e será criado vazio para proteger esta execução.';
    }
    if (!state.workflowAvailable) {
      intro += ' Este ambiente não é Windows; a execução real está bloqueada.';
    }
    elements.confirmIntro.textContent = intro;
    renderImpact(elements.confirmImpact, result.impact.items);
    updateConfirmButton();
    elements.confirmDialog.showModal();
    const cancel = elements.confirmDialog.querySelector('button[value="cancel"]');
    if (cancel) {
      cancel.focus();
    }
  } finally {
    state.preparing = false;
    updateAction();
  }
}

async function launchConfirmed() {
  const confirmation = state.confirmation;
  if (!confirmation || state.confirmationBusy) {
    return;
  }
  if (confirmation.requiresNoCopyAcknowledgment === true && !elements.noCopyCheckbox.checked) {
    elements.confirmError.textContent = 'Marque a confirmação de que o projeto será apagado sem cópia.';
    elements.confirmError.hidden = false;
    return;
  }

  state.confirmationBusy = true;
  state.launchStatusReceived = false;
  updateConfirmButton();
  elements.confirmStart.textContent = 'Iniciando…';
  elements.confirmError.hidden = true;

  const result = await api.launchWorkflow({
    token: confirmation.token,
    mode: state.mode,
    noCopyAcknowledged: elements.noCopyCheckbox.checked === true
  });

  if (!result || !result.ok) {
    const staleCodes = ['SETTINGS_CHANGED', 'SETTINGS_UNREADABLE', 'INVALID_SETTINGS', 'CONFIRMATION_EXPIRED'];
    if (result && staleCodes.includes(result.code)) {
      if (result.code === 'SETTINGS_CHANGED') {
        state.externalConflict = true;
        state.saveError = null;
      } else if (result.code === 'INVALID_SETTINGS') {
        state.valid = false;
        state.errors = result.errors || [{ message: result.message }];
        setFormDisabled(true);
      } else if (result.code === 'CONFIRMATION_EXPIRED') {
        setWorkflowMessage('A confirmação expirou. Inicie novamente.', 'error');
      }
      state.confirmationToken = null;
      state.confirmation = null;
      state.confirmationBusy = false;
      elements.confirmDialog.close('stale');
      renderBanner();
      updateAction();
      return;
    }

    elements.confirmError.textContent = result && result.message
      ? result.message
      : 'Não foi possível iniciar o workflow.';
    elements.confirmError.hidden = false;
    state.confirmationBusy = false;
    elements.confirmStart.textContent = state.mode === 'setup' ? 'Preparar sessão' : 'Encerrar sessão';
    updateConfirmButton();
    return;
  }

  const statusArrivedBeforeReply = state.launchStatusReceived;
  state.confirmationToken = null;
  state.confirmation = null;
  state.confirmationBusy = false;
  if (!statusArrivedBeforeReply) {
    state.running = true;
    setFormDisabled(true);
    setWorkflowMessage('Workflow em execução…', 'running');
    elements.commandHint.textContent = 'O console está em outra janela. O aplicativo só será fechado quando o processo terminar.';
  }
  updateAction();
  elements.confirmDialog.close('started');
}

function handleWorkflowStatus(status) {
  if (!status) {
    return;
  }
  state.launchStatusReceived = true;
  if (status.running) {
    state.running = true;
    setFormDisabled(true);
    setWorkflowMessage('Workflow em execução…', 'running');
    elements.commandHint.textContent = 'O console está em outra janela. O aplicativo só será fechado quando o processo terminar.';
    updateAction();
    return;
  }

  state.running = false;
  setFormDisabled(!state.valid);
  if (status.state === 'failed') {
    setWorkflowMessage(status.message || 'O console do workflow não pôde ser iniciado.', 'error');
  } else {
    const code = typeof status.exitCode === 'number' ? status.exitCode : 'não observado';
    setWorkflowMessage(`Processo finalizado. Código observado: ${code}. Confira o console para o resultado do workflow.`, '');
  }
  elements.commandHint.textContent = 'A execução abre um console separado e só termina quando o workflow termina.';
  updateAction();
  loadSettings({ quiet: true }).then(() => {
    if (!state.running && status.state !== 'failed') {
      const code = typeof status.exitCode === 'number' ? status.exitCode : 'não observado';
      setWorkflowMessage(`Processo finalizado. Código observado: ${code}. Confira o console para o resultado do workflow.`, '');
    }
  }).catch(() => {});
}

function wireEvents() {
  for (const modeInput of modeInputs) {
    modeInput.addEventListener('change', updateMode);
  }

  for (const input of inputs) {
    if (input.type === 'checkbox') {
      input.addEventListener('change', () => {
        markDirty();
        schedulePreview();
        scheduleSave(120);
      });
    } else {
      input.addEventListener('input', () => {
        markDirty();
        schedulePreview();
        scheduleSave(700);
      });
      input.addEventListener('blur', () => {
        if (state.dirty) {
          saveNow();
        }
      });
      input.addEventListener('keydown', (event) => {
        if (event.key === 'Enter') {
          event.preventDefault();
          input.blur();
        }
      });
    }
  }

  elements.impactToggle.addEventListener('click', () => {
    const willOpen = elements.impactDetails.hidden;
    elements.impactDetails.hidden = !willOpen;
    elements.impactToggle.textContent = willOpen ? 'Ocultar efeitos' : `Ver todos os efeitos (${state.impactCount})`;
    elements.impactToggle.setAttribute('aria-expanded', willOpen ? 'true' : 'false');
  });

  elements.noticeRetry.addEventListener('click', async () => {
    const saved = await saveNow();
    if (saved) {
      state.saveError = null;
      renderBanner();
    }
  });

  elements.noticeReload.addEventListener('click', () => {
    if (state.dirty) {
      openReloadDialog();
    } else {
      loadSettings().then(() => renderBanner());
    }
  });

  elements.reloadConfirm.addEventListener('click', async () => {
    elements.reloadDialog.close('reload');
    state.saveError = null;
    state.externalConflict = false;
    await loadSettings();
    setWorkflowMessage('Configuração recarregada.', '');
  });

  elements.startButton.addEventListener('click', openConfirmation);
  elements.confirmStart.addEventListener('click', launchConfirmed);
  elements.noCopyCheckbox.addEventListener('change', updateConfirmButton);

  elements.confirmDialog.addEventListener('close', () => {
    if (state.confirmationToken) {
      api.cancelWorkflow(state.confirmationToken);
      state.confirmationToken = null;
    }
    state.confirmation = null;
    state.confirmationBusy = false;
  });

  api.onWorkflowStatus(handleWorkflowStatus);

  api.onCloseRequested(async () => {
    if (state.closing) {
      return;
    }
    state.closing = true;
    setSaveState('Salvando antes de fechar…');
    const saved = await withTimeout(flush(), 10000);
    if (saved) {
      api.closeReady();
      return;
    }
    state.closing = false;
    api.closeCancelled();
    state.saveError = {
      title: 'Não foi possível salvar antes de fechar',
      text: 'As alterações continuam neste aplicativo. Verifique o arquivo e use "Tentar salvar" novamente, ou feche somente depois de resolver o conflito.'
    };
    setSaveState('Não foi possível salvar', 'error');
    renderBanner();
  });

  window.addEventListener('unhandledrejection', (event) => {
    const reason = event.reason && event.reason.message ? event.reason.message : 'Falha inesperada.';
    state.saveError = { title: 'Falha inesperada', text: reason };
    renderBanner();
  });
}

async function start() {
  if (!api) {
    document.body.textContent = 'Falha ao carregar a ponte segura do aplicativo.';
    return;
  }
  wireEvents();
  const loaded = await loadSettings();
  if (!loaded) {
    return;
  }
  const status = await api.getWorkflowStatus();
  if (status && status.running) {
    handleWorkflowStatus({ running: true, state: 'running', startedAt: status.startedAt });
  }
  setFormDisabled(!state.valid || state.running);
  updateAction();
}

start().catch((error) => {
  state.valid = false;
  state.errors = [{ message: error.message }];
  renderBanner();
});
