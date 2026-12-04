'use strict';

const { parseTree, getNodeValue, modify, applyEdits, printParseErrorCode } = require('jsonc-parser');

// These definitions mirror Read-Settings.ps1 and the README defaults. A test
// parses the PowerShell source to keep this table from drifting.
const SETTINGS_DEFINITIONS = Object.freeze([
  { key: 'cleanup', env: 'CFG_CLEANUP', type: 'boolean', defaultValue: true },
  { key: 'wampFolder', env: 'WAMP_WWW', type: 'string', defaultValue: '' },
  { key: 'sourceFolder', env: 'SOURCE_FOLDER', type: 'string', defaultValue: '' },
  { key: 'removeMacosJunk', env: 'CFG_REMOVE_MACOS_JUNK', type: 'boolean', defaultValue: true },
  { key: 'startWamp', env: 'WAMP_AUTOSTART', type: 'boolean', defaultValue: true },
  { key: 'importDb', env: 'CFG_IMPORT_DB', type: 'boolean', defaultValue: true },
  { key: 'dbFile', env: 'DB_FILE', type: 'string', defaultValue: '' },
  { key: 'copyProject', env: 'CFG_COPY_PROJECT', type: 'boolean', defaultValue: true },
  { key: 'monitorLocalLlm', env: 'CFG_MONITOR_LLM', type: 'boolean', defaultValue: true },
  { key: 'llmProcesses', env: 'CFG_LLM_PROCESSES', type: 'string', defaultValue: '' },
  { key: 'monitorExternalDrive', env: 'CFG_MONITOR_DRIVE', type: 'boolean', defaultValue: true },
  { key: 'openInVscode', env: 'CFG_OPEN_VSCODE', type: 'boolean', defaultValue: true },
  { key: 'copyProjectBack', env: 'CFG_COPY_BACK', type: 'boolean', defaultValue: true },
  { key: 'destinationFolder', env: 'CFG_DESTINATION_FOLDER', type: 'string', defaultValue: '' }
]);

const DEFINITIONS_BY_KEY = new Map(SETTINGS_DEFINITIONS.map((definition) => [definition.key, definition]));
const KNOWN_KEYS = new Set(SETTINGS_DEFINITIONS.map((definition) => definition.key));

function defaultValues() {
  const values = {};
  for (const definition of SETTINGS_DEFINITIONS) {
    values[definition.key] = definition.defaultValue;
  }
  return values;
}

function knownKeyFor(name) {
  const lowered = name.toLowerCase();
  for (const definition of SETTINGS_DEFINITIONS) {
    if (definition.key.toLowerCase() === lowered) {
      return definition.key;
    }
  }
  return null;
}

function parseErrorCode(error) {
  try {
    return printParseErrorCode(error);
  } catch {
    return String(error);
  }
}

function makeError(message, key) {
  return key ? { message, key } : { message };
}

// .NET String.Trim (used by Read-Settings.ps1) treats U+0085 and other Unicode
// separators as whitespace; JavaScript's trim() does not.
const DOTNET_TRIM_PATTERN = /^[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+|[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+$/g;

function trimDotNet(value) {
  return String(value).replace(DOTNET_TRIM_PATTERN, '');
}

function collectLegacyCompatibilityErrors(node, errors) {
  if (!node) {
    return;
  }
  if (node.type === 'object') {
    const seen = new Map();
    for (const property of node.children || []) {
      if (!property.children || property.children.length !== 2) {
        continue;
      }
      const name = getNodeValue(property.children[0]);
      if (typeof name !== 'string') {
        continue;
      }
      if (name === '') {
        errors.push(makeError('A configuração contém uma chave de propriedade vazia, que o leitor do Windows PowerShell 5.1 não aceita.'));
      }
      const lowered = name.toLowerCase();
      if (seen.has(lowered)) {
        errors.push(makeError(`A configuração contém as chaves "${seen.get(lowered)}" e "${name}", que o leitor do Windows PowerShell 5.1 considera duplicadas.`));
      } else {
        seen.set(lowered, name);
      }
      collectLegacyCompatibilityErrors(property.children[1], errors);
    }
    return;
  }
  if (node.type === 'array') {
    for (const child of node.children || []) {
      collectLegacyCompatibilityErrors(child, errors);
    }
  }
}

/**
 * Parse strict JSON without accepting comments or trailing commas. Only the
 * top-level object is interpreted; unknown values stay raw in the source text.
 */
function parseSettingsText(text) {
  const errors = [];
  const parseErrors = [];
  const tree = parseTree(text, parseErrors, {
    disallowComments: true,
    allowTrailingComma: false,
    allowEmptyContent: false
  });

  if (parseErrors.length > 0) {
    for (const error of parseErrors) {
      errors.push(makeError(`JSON inválido (${parseErrorCode(error.error)} na posição ${error.offset}).`));
    }
    return { valid: false, errors, warnings: [], values: defaultValues(), properties: new Map(), unknownKeys: [] };
  }

  if (!tree || tree.type !== 'object' || !Array.isArray(tree.children)) {
    errors.push(makeError('O arquivo deve conter um objeto JSON, por exemplo { "cleanup": true }.'));
    return { valid: false, errors, warnings: [], values: defaultValues(), properties: new Map(), unknownKeys: [] };
  }

  const compatibilityErrors = [];
  collectLegacyCompatibilityErrors(tree, compatibilityErrors);
  if (compatibilityErrors.length > 0) {
    return { valid: false, errors: compatibilityErrors, warnings: [], values: defaultValues(), properties: new Map(), unknownKeys: [] };
  }

  const values = defaultValues();
  const properties = new Map();
  const unknownKeys = [];
  const warnings = [];
  const seenExact = new Set();
  const seenCanonical = new Map();

  for (const propertyNode of tree.children) {
    if (!propertyNode.children || propertyNode.children.length !== 2) {
      errors.push(makeError('Há uma propriedade inválida no objeto JSON.'));
      continue;
    }

    const [nameNode, valueNode] = propertyNode.children;
    const name = getNodeValue(nameNode);
    if (typeof name !== 'string') {
      errors.push(makeError('Há uma chave inválida no objeto JSON.'));
      continue;
    }

    if (seenExact.has(name)) {
      errors.push(makeError(`A chave "${name}" está duplicada.`, name));
      continue;
    }
    seenExact.add(name);

    const canonical = knownKeyFor(name);
    if (canonical) {
      if (seenCanonical.has(canonical)) {
        const previous = seenCanonical.get(canonical);
        errors.push(makeError(
          `As chaves "${previous}" e "${name}" apontam para a mesma configuração; remova a ambiguidade de maiúsculas e minúsculas.`,
          canonical
        ));
      } else {
        seenCanonical.set(canonical, name);
      }
    } else {
      unknownKeys.push(name);
      warnings.push({ message: `A chave desconhecida "${name}" será preservada.`, key: name });
      continue;
    }

    const definition = DEFINITIONS_BY_KEY.get(canonical);
    if (valueNode.type === 'null') {
      properties.set(canonical, { name, valueNode, valueRaw: text.slice(valueNode.offset, valueNode.offset + valueNode.length) });
      continue;
    }

    if (definition.type === 'boolean') {
      if (valueNode.type !== 'boolean') {
        errors.push(makeError(`A chave "${name}" deve ser true ou false.`, canonical));
        continue;
      }
      values[canonical] = getNodeValue(valueNode) === true;
    } else {
      if (valueNode.type !== 'string') {
        errors.push(makeError(`A chave "${name}" deve ser texto.`, canonical));
        continue;
      }
      const raw = getNodeValue(valueNode);
      const trimmed = trimDotNet(raw);
      if (trimmed.includes('"')) {
        errors.push(makeError(`A chave "${name}" não pode conter aspas duplas.`, canonical));
        continue;
      }
      if (trimmed.includes('\r') || trimmed.includes('\n')) {
        errors.push(makeError(`A chave "${name}" não pode conter quebra de linha.`, canonical));
        continue;
      }
      if (canonical === 'dbFile' && (/(^|[\\/])\.\.([\\/]|$)|^[\\/]|:/.test(trimmed))) {
        errors.push(makeError('A chave "dbFile" deve ser um nome ou caminho dentro da pasta da prova.', canonical));
        continue;
      }
      if (canonical === 'llmProcesses' && trimmed && !trimmed.split(',').some((part) => trimDotNet(part))) {
        errors.push(makeError('A chave "llmProcesses" precisa de pelo menos um nome de processo.', canonical));
        continue;
      }
      values[canonical] = trimmed;
    }

    properties.set(canonical, {
      name,
      valueNode,
      valueRaw: text.slice(valueNode.offset, valueNode.offset + valueNode.length)
    });
  }

  if (errors.length > 0) {
    return { valid: false, errors, warnings, values, properties, unknownKeys };
  }

  return { valid: true, errors: [], warnings, values, properties, unknownKeys };
}

function unsafeBatchCharacter(value) {
  const match = String(value).match(/["%!&|<>^()\r\n]/);
  return match ? match[0] : null;
}

function unsafeBatchMessage(key, character) {
  const shown = character === '\r' || character === '\n' ? 'quebra de linha' : `"${character}"`;
  return `A chave "${key}" contém ${shown}, um caractere inseguro para os scripts .bat. Remova-o para evitar expansão inesperada.`;
}

function validateValues(values) {
  const errors = [];
  if (!values || typeof values !== 'object' || Array.isArray(values)) {
    return [makeError('A configuração enviada é inválida.')];
  }

  for (const key of Object.keys(values)) {
    if (!KNOWN_KEYS.has(key)) {
      errors.push(makeError(`Configuração desconhecida: "${key}".`, key));
    }
  }

  for (const definition of SETTINGS_DEFINITIONS) {
    const value = values[definition.key];
    if (definition.type === 'boolean') {
      if (typeof value !== 'boolean') {
        errors.push(makeError(`A chave "${definition.key}" deve ser true ou false.`, definition.key));
      }
      continue;
    }

    if (typeof value !== 'string') {
      errors.push(makeError(`A chave "${definition.key}" deve ser texto.`, definition.key));
      continue;
    }
    const unsafeCharacter = unsafeBatchCharacter(value);
    if (unsafeCharacter) {
      errors.push(makeError(unsafeBatchMessage(definition.key, unsafeCharacter), definition.key));
      continue;
    }
    const trimmed = trimDotNet(value);
    if (definition.key === 'dbFile' && /(^|[\\/])\.\.([\\/]|$)|^[\\/]|:/.test(trimmed)) {
      errors.push(makeError('A chave "dbFile" deve ser um nome ou caminho dentro da pasta da prova.', 'dbFile'));
    }
    if (definition.key === 'llmProcesses' && trimmed && !trimmed.split(',').some((part) => trimDotNet(part))) {
      errors.push(makeError('A chave "llmProcesses" precisa de pelo menos um nome de processo.', 'llmProcesses'));
    }
  }

  return errors;
}

function workflowIssues(mode, values) {
  const issues = [];
  for (const definition of SETTINGS_DEFINITIONS) {
    if (definition.type !== 'string') {
      continue;
    }
    const value = values[definition.key];
    if (typeof value !== 'string') {
      continue;
    }
    const unsafeCharacter = unsafeBatchCharacter(value);
    if (unsafeCharacter) {
      issues.push({ key: definition.key, message: unsafeBatchMessage(definition.key, unsafeCharacter) });
    }
  }

  // These restrictions belong to the batch operation that consumes the value.
  const sourceFolder = trimDotNet(values.sourceFolder || '');
  if (mode === 'setup' && sourceFolder) {
    if (/[\\/]/.test(sourceFolder) || sourceFolder.includes('..')) {
      issues.push({
        key: 'sourceFolder',
        message: 'O setup recusa separadores e ".." na pasta da prova. Use apenas o nome da pasta.'
      });
    }
  }
  const destinationFolder = trimDotNet(values.destinationFolder || '');
  if (mode === 'finish' && values.copyProjectBack === true && destinationFolder && /[:*?<>|]/.test(destinationFolder)) {
    issues.push({
      key: 'destinationFolder',
      message: 'O encerramento recusa os caracteres : * ? < > | na pasta de resultados.'
    });
  }
  return issues;
}

function detectFormattingOptions(text) {
  const eol = text.includes('\r\n') ? '\r\n' : '\n';
  const match = text.match(/(?:^|\r?\n)([ \t]+)"/);
  const indentation = match ? match[1] : '  ';
  return {
    insertSpaces: !indentation.includes('\t'),
    tabSize: indentation.includes('\t') ? 1 : Math.max(1, indentation.length),
    eol,
    indentation
  };
}

/**
 * Append a top-level property using the file's existing newline/indent instead
 * of letting a serializer reformat unrelated values.
 */
function insertTopLevelProperty(text, key, value) {
  const tree = parseTree(text, []);
  if (!tree || tree.type !== 'object') {
    throw new Error('O objeto JSON raiz não foi encontrado.');
  }
  const formatting = detectFormattingOptions(text);
  const serialized = `${JSON.stringify(key)}: ${JSON.stringify(value)}`;
  const closeOffset = tree.offset + tree.length - 1;

  if (!tree.children || tree.children.length === 0) {
    const content = `${formatting.eol}${formatting.indentation}${serialized}${formatting.eol}`;
    return applyEdits(text, [{ offset: closeOffset, length: 0, content }]);
  }

  const last = tree.children[tree.children.length - 1];
  const offset = last.offset + last.length;
  const content = `,${formatting.eol}${formatting.indentation}${serialized}`;
  return applyEdits(text, [{ offset, length: 0, content }]);
}

/**
 * Apply only the changed known keys. jsonc-parser rewrites the affected value
 * span, leaving unknown members and untouched known tokens exactly as they are.
 */
function buildUpdatedText(text, values) {
  const valueErrors = validateValues(values);
  if (valueErrors.length > 0) {
    return { ok: false, code: 'INVALID_VALUES', errors: valueErrors };
  }

  const baseText = text && text.trim() ? text : '{}\n';
  const parsed = parseSettingsText(baseText);
  if (!parsed.valid) {
    return { ok: false, code: 'INVALID_SETTINGS', errors: parsed.errors };
  }

  let nextText = baseText;
  const changedKeys = [];

  for (const definition of SETTINGS_DEFINITIONS) {
    const key = definition.key;
    const original = parsed.values[key];
    const desired = definition.type === 'string' ? trimDotNet(values[key]) : values[key] === true;
    if (desired === original) {
      continue;
    }

    const property = parsed.properties.get(key);
    if (!property && !(definition.type === 'string' && desired === '')) {
      nextText = insertTopLevelProperty(nextText, key, desired);
      changedKeys.push(key);
      continue;
    }

    let valueToWrite = desired;
    if (definition.type === 'string' && desired === '') {
      if (!property) {
        continue;
      }
      valueToWrite = undefined;
    }

    // No formattingOptions: jsonc-parser then changes only the affected value
    // token (or removes the property) and leaves every other raw value intact.
    const edits = modify(nextText, [property.name], valueToWrite, {});
    nextText = applyEdits(nextText, edits);
    changedKeys.push(key);
  }

  if (changedKeys.length === 0) {
    return { ok: true, text: baseText, changedKeys: [] };
  }

  const verifyParsed = parseSettingsText(nextText);
  if (!verifyParsed.valid) {
    return { ok: false, code: 'SERIALIZE_FAILED', errors: verifyParsed.errors };
  }
  for (const definition of SETTINGS_DEFINITIONS) {
    const expected = definition.type === 'string' ? trimDotNet(values[definition.key]) : values[definition.key] === true;
    if (verifyParsed.values[definition.key] !== expected) {
      return {
        ok: false,
        code: 'SERIALIZE_FAILED',
        errors: [makeError(`Não foi possível gravar "${definition.key}" sem alterar o significado do arquivo.`, definition.key)]
      };
    }
  }

  return { ok: true, text: nextText, changedKeys };
}

function behaviorSignature(values) {
  const ordered = {};
  for (const definition of SETTINGS_DEFINITIONS) {
    ordered[definition.key] = definition.type === 'string'
      ? trimDotNet(values[definition.key] || '')
      : values[definition.key] === true;
  }
  return JSON.stringify(ordered);
}

function item(severity, text) {
  return { severity, text };
}

/**
 * Build the human impact shown before any workflow. This is derived from the
 * effective values, including defaults that are not present in the file.
 */
function impactFor(mode, values) {
  const items = [];
  const cleanup = values.cleanup === true;
  const copyProjectBack = values.copyProjectBack === true;
  const copyProject = values.copyProject === true;
  const noCopyAndCleanup = mode === 'finish' && !copyProjectBack && cleanup;
  const wampFolder = trimDotNet(values.wampFolder || '') || 'C:\\wamp64\\www';
  const sourceFolder = trimDotNet(values.sourceFolder || '');
  const dbFile = trimDotNet(values.dbFile || '');
  const destinationFolder = trimDotNet(values.destinationFolder || '');

  if (mode === 'setup') {
    if (cleanup) {
      items.push(item('warning', `A limpeza apaga TODOS os projetos em ${wampFolder} (inclusive os que não serão copiados), remove os bancos desses projetos, apaga Documentos, Área de Trabalho, Downloads, Imagens, Vídeos e Músicas do usuário atual, limpa o perfil ALUNO e áreas públicas, sincroniza extensões e esvazia a lixeira.`));
    } else {
      items.push(item('info', 'A limpeza do computador não será executada.'));
    }
    if (values.startWamp === true) {
      items.push(item('info', 'O WAMP será iniciado e o console aguarda o MySQL responder.'));
    } else {
      items.push(item('warning', 'O WAMP não será iniciado; importar ou remover bancos exige o MySQL já ligado.'));
    }
    if (values.importDb === true) {
      items.push(item('info', dbFile
        ? `O banco "${dbFile}" será importado para o WAMP.`
        : 'O banco será importado a partir do único arquivo .sql encontrado na prova.'));
    } else {
      items.push(item('info', 'Nenhum banco será importado.'));
    }
    if (copyProject) {
      items.push(item('info', `Apenas a pasta da prova escolhida será copiada para ${wampFolder}.`));
    } else {
      items.push(item('info', 'A prova não será copiada para o WAMP.'));
    }
    if (values.openInVscode === true) {
      items.push(copyProject
        ? item('info', 'O projeto copiado será aberto no VS Code.')
        : item('warning', 'O VS Code não abre porque a cópia para o WAMP está desligada.'));
    }
    const needsSource = values.removeMacosJunk === true || values.importDb === true || copyProject;
    if (needsSource && !sourceFolder) {
      items.push(item('warning', 'O console pedirá o nome da pasta da prova antes de continuar.'));
    }
    if (values.monitorLocalLlm !== true && values.monitorExternalDrive !== true) {
      items.push(item('info', 'O monitor não será iniciado.'));
    } else {
      items.push(item('info', 'O monitor registrará LLMs e/ou dispositivos externos durante a prova.'));
    }
  } else {
    if (copyProjectBack) {
      items.push(item('info', destinationFolder
        ? `Apenas um projeto do WAMP será copiado para "${destinationFolder}" no pendrive.`
        : 'Apenas um projeto do WAMP será copiado para uma pasta de resultados escolhida no console.'));
      if (!sourceFolder) {
        items.push(item('info', 'O console pedirá qual projeto do www deve ser copiado.'));
      }
    } else {
      items.push(item('warning', 'O projeto do WAMP não será copiado de volta para o pendrive.'));
    }
    if (noCopyAndCleanup) {
      items.push(item('danger', 'O projeto será apagado do www sem cópia no pendrive. Esta ação não pode ser desfeita.'));
    }
    if (cleanup) {
      items.push(item('warning', `A limpeza apaga TODOS os projetos em ${wampFolder} (inclusive os que não foram copiados), remove os bancos desses projetos, apaga Documentos, Área de Trabalho, Downloads, Imagens, Vídeos e Músicas do usuário atual, limpa o perfil ALUNO e áreas públicas, sincroniza extensões e esvazia a lixeira.`));
    } else {
      items.push(item('info', 'A limpeza do computador não será executada.'));
    }
    if (values.monitorLocalLlm !== true && values.monitorExternalDrive !== true) {
      items.push(item('info', 'Monitoramento desativado: o encerramento do monitor será ignorado.'));
    } else if (copyProjectBack) {
      items.push(item('info', 'Se houver monitor ativo e a exportação for concluída, o monitor será encerrado e o log será gravado dentro da cópia do projeto no pendrive.'));
    } else {
      items.push(item('info', 'Se houver monitor ativo e a exportação for concluída, o monitor será encerrado e o log será gravado na pasta do executável/scripts, não necessariamente na raiz do pendrive.'));
    }
  }

  items.push(item('info', 'O workflow abre um console separado. O aplicativo apenas informa o código de saída observado.'));
  return { mode, items, cleanup, copyProjectBack, copyProject, noCopyAndCleanup };
}

module.exports = {
  SETTINGS_DEFINITIONS,
  defaultValues,
  trimDotNet,
  parseSettingsText,
  validateValues,
  workflowIssues,
  buildUpdatedText,
  behaviorSignature,
  impactFor
};
