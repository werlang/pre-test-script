'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { parseSettingsText, buildUpdatedText, defaultValues } = require('./settings');
const { replaceFileWithBackup, moveFileNoReplace } = require('./windows-replace');

const UTF8_BOM = Buffer.from([0xef, 0xbb, 0xbf]);
const MAX_SETTINGS_BYTES = 1024 * 1024;

function settingsPathFor(projectRoot) {
  return path.join(projectRoot, 'settings.json');
}

function fingerprintBytes(bytes) {
  return `sha256:${crypto.createHash('sha256').update(bytes).digest('hex')}`;
}

function decodeUtf8File(bytes) {
  if (bytes.length >= 4) {
    if (bytes[0] === 0xff && bytes[1] === 0xfe && bytes[2] === 0x00 && bytes[3] === 0x00) {
      return { ok: false, error: 'O settings.json está em UTF-32. Salve o arquivo em UTF-8.' };
    }
    if (bytes[0] === 0x00 && bytes[1] === 0x00 && bytes[2] === 0xfe && bytes[3] === 0xff) {
      return { ok: false, error: 'O settings.json está em UTF-32. Salve o arquivo em UTF-8.' };
    }
  }
  if (bytes.length >= 2) {
    if ((bytes[0] === 0xff && bytes[1] === 0xfe) || (bytes[0] === 0xfe && bytes[1] === 0xff)) {
      return { ok: false, error: 'O settings.json está em UTF-16. Salve o arquivo em UTF-8.' };
    }
  }

  const hasBom = bytes.length >= 3 && bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf;
  const body = hasBom ? bytes.subarray(3) : bytes;
  try {
    const text = new TextDecoder('utf-8', { fatal: true }).decode(body);
    return { ok: true, text, hasBom };
  } catch {
    return { ok: false, error: 'O settings.json não está em UTF-8 válido. Salve o arquivo novamente em UTF-8.' };
  }
}

function invalidState(message, extra) {
  return {
    exists: extra && extra.exists === true,
    valid: false,
    values: defaultValues(),
    errors: [{ message }],
    warnings: [],
    unknownKeys: [],
    revision: extra && extra.revision ? extra.revision : 'INVALID',
    fingerprint: extra && extra.fingerprint ? extra.fingerprint : 'INVALID',
    hasBom: false,
    text: '',
    settingsPath: extra && extra.settingsPath ? extra.settingsPath : ''
  };
}

/**
 * Read and validate settings beside the executable. Missing files are valid and
 * mean "all defaults"; a malformed file is never repaired or overwritten here.
 */
function readSettingsFile(projectRoot) {
  const settingsPath = settingsPathFor(projectRoot);
  let bytes;
  try {
    bytes = fs.readFileSync(settingsPath);
  } catch (error) {
    if (error && error.code === 'ENOENT') {
      const parsed = parseSettingsText('{}');
      return {
        exists: false,
        valid: true,
        values: parsed.values,
        errors: [],
        warnings: [],
        unknownKeys: [],
        revision: 'ABSENT',
        fingerprint: 'ABSENT',
        hasBom: false,
        text: '',
        settingsPath
      };
    }
    return invalidState(`Não foi possível ler o settings.json: ${error.message}`, {
      exists: true,
      settingsPath
    });
  }

  if (bytes.length > MAX_SETTINGS_BYTES) {
    return invalidState('O settings.json é grande demais para ser editado com segurança.', {
      exists: true,
      revision: fingerprintBytes(bytes),
      fingerprint: fingerprintBytes(bytes),
      settingsPath
    });
  }

  const decoded = decodeUtf8File(bytes);
  if (!decoded.ok) {
    return invalidState(decoded.error, {
      exists: true,
      revision: fingerprintBytes(bytes),
      fingerprint: fingerprintBytes(bytes),
      settingsPath
    });
  }

  const parsed = parseSettingsText(decoded.text);
  const fingerprint = fingerprintBytes(bytes);
  return {
    exists: true,
    valid: parsed.valid,
    values: parsed.values,
    errors: parsed.errors,
    warnings: parsed.warnings,
    unknownKeys: parsed.unknownKeys,
    revision: fingerprint,
    fingerprint,
    hasBom: decoded.hasBom,
    text: decoded.text,
    settingsPath
  };
}

function publicSettingsState(state) {
  return {
    exists: state.exists,
    valid: state.valid,
    values: state.values,
    errors: state.errors,
    warnings: state.warnings,
    unknownKeys: state.unknownKeys,
    revision: state.revision,
    settingsPath: state.settingsPath
  };
}

function temporaryPathFor(target) {
  const directory = path.dirname(target);
  const name = path.basename(target);
  return path.join(directory, `.${name}.${process.pid}.${crypto.randomBytes(6).toString('hex')}.tmp`);
}

function backupPathFor(target) {
  const directory = path.dirname(target);
  const name = path.basename(target);
  return path.join(directory, `.${name}.${process.pid}.${crypto.randomBytes(6).toString('hex')}.bak`);
}

function readFingerprintOrNull(filePath) {
  try {
    return fingerprintBytes(fs.readFileSync(filePath));
  } catch {
    return null;
  }
}

function conflictError(message, recoveryPath = null) {
  const error = new Error(message);
  error.code = 'EXTERNAL_CONFLICT';
  error.recoveryPath = recoveryPath || null;
  return error;
}

async function moveNoReplace(source, target) {
  if (process.platform === 'win32') {
    return moveFileNoReplace({ source, target });
  }
  try {
    await fs.promises.link(source, target);
    await fs.promises.rm(source, { force: true });
    return { ok: true };
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      return { ok: false, code: 'EXISTS', message: 'O destino já existe.' };
    }
    return { ok: false, code: 'MOVE_FAILED', message: error.message };
  }
}

/**
 * Put the displaced backup back only when the current target is still our new
 * content. The target is moved aside first, then the backup is installed with a
 * no-replace move. A third writer at the target is preserved and reported.
 */
async function restoreDisplacedBackup(backupPath, targetPath, newFingerprint) {
  if (readFingerprintOrNull(targetPath) !== newFingerprint) {
    return { restored: false, recoveryPath: fs.existsSync(backupPath) ? backupPath : null };
  }

  const discardPath = temporaryPathFor(targetPath);
  const movedAway = await moveNoReplace(targetPath, discardPath);
  if (!movedAway.ok) {
    return { restored: false, recoveryPath: fs.existsSync(backupPath) ? backupPath : null };
  }

  const restored = await moveNoReplace(backupPath, targetPath);
  if (restored.ok) {
    await fs.promises.rm(discardPath, { force: true }).catch(() => {});
    return { restored: true, recoveryPath: null };
  }

  // The target was claimed again. Restore our new bytes if possible, but keep
  // the displaced backup and report it.
  await moveNoReplace(discardPath, targetPath).catch(() => {});
  await fs.promises.rm(discardPath, { force: true }).catch(() => {});
  return {
    restored: false,
    recoveryPath: fs.existsSync(backupPath) ? backupPath : null
  };
}

async function restoreWhenTargetMissing(backupPath, targetPath) {
  const restored = await moveNoReplace(backupPath, targetPath);
  return {
    restored: restored.ok,
    recoveryPath: restored.ok ? null : (fs.existsSync(backupPath) ? backupPath : null)
  };
}

async function recoverDisplacedBackup(options) {
  const { useWindowsPrimitive, backup, target, newFingerprint } = options;
  if (useWindowsPrimitive) {
    // Conservative Windows recovery: never move an existing target. A third
    // writer may have replaced it after our last hash check. The exact displaced
    // bytes stay in the .bak file and its path is reported.
    if (readFingerprintOrNull(target) === null) {
      return restoreWhenTargetMissing(backup, target);
    }
    return {
      restored: false,
      recoveryPath: fs.existsSync(backup) ? backup : null
    };
  }
  return restoreDisplacedBackup(backup, target, newFingerprint);
}

/**
 * Replace an existing settings file while retaining the actual displaced bytes
 * in a same-directory backup. Windows uses .NET File.Replace through system
 * PowerShell; other systems take a hard-link snapshot and then rename. The
 * displaced backup is hashed after the switch, not before it.
 */
async function commitExistingWithConflictBackup(options) {
  const { target, temp, expectedFingerprint, newFingerprint } = options;
  const backup = backupPathFor(target);
  let backupState = 'none';
  const useWindowsPrimitive = process.platform === 'win32' || typeof options.replaceFile === 'function';

  try {
    if (useWindowsPrimitive) {
      const result = typeof options.replaceFile === 'function'
        ? await options.replaceFile({ source: temp, target, backup })
        : await replaceFileWithBackup({ source: temp, target, backup });

      if (!result.ok) {
        const targetFp = readFingerprintOrNull(target);
        const backupFp = readFingerprintOrNull(backup);
        const hasBackup = backupFp !== null;

        if (hasBackup && targetFp === expectedFingerprint && backupFp === expectedFingerprint) {
          await fs.promises.rm(backup, { force: true }).catch(() => {});
          throw new Error(result.message || 'A substituição segura falhou; o arquivo original foi mantido.');
        }
        if (hasBackup && targetFp === expectedFingerprint) {
          throw conflictError(
            `A substituição segura falhou. O arquivo original está intacto e uma cópia de recuperação foi preservada em ${backup}.`,
            backup
          );
        }
        if (hasBackup && backupFp === expectedFingerprint && targetFp === newFingerprint) {
          const recovered = await recoverDisplacedBackup({
            useWindowsPrimitive,
            backup,
            target,
            newFingerprint
          });
          if (recovered.restored) {
            throw new Error(result.message || 'A substituição segura falhou; o arquivo original foi restaurado.');
          }
          throw conflictError(
            `A substituição segura falhou. A cópia de recuperação foi preservada em ${backup}.`,
            backup
          );
        }
        if (hasBackup && targetFp === null) {
          const restored = await restoreWhenTargetMissing(backup, target);
          if (restored.restored) {
            throw new Error(result.message || 'A substituição segura falhou; o arquivo original foi restaurado.');
          }
          throw conflictError(
            `A substituição segura falhou e o destino foi ocupado. A cópia de recuperação foi preservada em ${backup}.`,
            backup
          );
        }
        if (hasBackup) {
          throw conflictError(
            `A substituição segura falhou. Uma cópia de recuperação foi preservada em ${backup}.`,
            backup
          );
        }
        throw new Error(result.message || 'A substituição segura falhou; o arquivo original foi mantido.');
      }

      backupState = 'replaced';
      if (!fs.existsSync(backup)) {
        throw new Error('A substituição segura não produziu a cópia de recuperação esperada.');
      }
    } else {
      try {
        await fs.promises.link(target, backup);
        backupState = 'linked';
      } catch (error) {
        if (error && error.code === 'ENOENT') {
          throw conflictError('O settings.json desapareceu antes da substituição.');
        }
        const unsupported = new Error('O sistema de arquivos não suporta uma substituição segura por hard link.');
        unsupported.code = 'REPLACE_UNSUPPORTED';
        throw unsupported;
      }

      if (readFingerprintOrNull(backup) !== expectedFingerprint) {
        await fs.promises.rm(backup, { force: true }).catch(() => {});
        backupState = 'none';
        throw conflictError('O settings.json foi alterado antes da substituição segura.');
      }
      const [targetStat, backupStat] = await Promise.all([
        fs.promises.stat(target),
        fs.promises.stat(backup)
      ]);
      if (targetStat.dev !== backupStat.dev || targetStat.ino !== backupStat.ino) {
        await fs.promises.rm(backup, { force: true }).catch(() => {});
        backupState = 'none';
        throw conflictError('O settings.json foi substituído por outro programa antes da gravação.');
      }

      await fs.promises.rename(temp, target);
      backupState = 'replaced';
    }

    const displacedFingerprint = readFingerprintOrNull(backup);
    if (displacedFingerprint === null) {
      throw new Error('A cópia de recuperação desapareceu; o conteúdo original não pôde ser confirmado.');
    }
    if (displacedFingerprint !== expectedFingerprint) {
      const recovered = await recoverDisplacedBackup({
        useWindowsPrimitive,
        backup,
        target,
        newFingerprint
      });
      backupState = recovered.restored ? 'none' : 'retained';
      throw conflictError(
        recovered.restored
          ? 'O settings.json foi alterado por outro programa durante o salvamento. A alteração externa foi restaurada.'
          : `O settings.json foi alterado durante o salvamento. A cópia de recuperação foi preservada em ${backup}.`,
        recovered.recoveryPath
      );
    }

    await fs.promises.rm(backup, { force: true });
    backupState = 'none';
  } catch (error) {
    if (backupState === 'linked') {
      await fs.promises.rm(backup, { force: true }).catch(() => {});
    } else if (backupState === 'replaced' && fs.existsSync(backup) && !error.recoveryPath) {
      error.recoveryPath = backup;
    }
    throw error;
  }
}

/**
 * Write a file through a unique same-directory temporary and an atomic rename.
 * The optional beforeCommit hook exists for fault-injection tests; production
 * callers never pass it.
 */
async function atomicWriteFile(target, data, options = {}) {
  const tempPath = temporaryPathFor(target);
  let handle;
  try {
    handle = await fs.promises.open(tempPath, 'wx', 0o600);
    await handle.writeFile(data);
    await handle.sync();
    await handle.close();
    handle = null;

    if (typeof options.beforeCommit === 'function') {
      await options.beforeCommit(tempPath);
    }
    if (typeof options.beforeRename === 'function') {
      await options.beforeRename(tempPath);
    }

    if (typeof options.commit === 'function') {
      await options.commit(tempPath, target);
    } else {
      await fs.promises.rename(tempPath, target);
    }

    if (typeof options.afterCommit === 'function') {
      await options.afterCommit(tempPath, target);
    }

    try {
      const directoryHandle = await fs.promises.open(path.dirname(target), 'r');
      await directoryHandle.sync();
      await directoryHandle.close();
    } catch {
      // Directory fsync is best effort; Windows does not support it.
    }
  } finally {
    if (handle) {
      await handle.close().catch(() => {});
    }
    await fs.promises.rm(tempPath, { force: true }).catch(() => {});
  }
}

async function saveSettingsFile(projectRoot, values, expectedRevision, options = {}) {
  const current = readSettingsFile(projectRoot);
  if (!current.valid) {
    return { ok: false, code: 'INVALID_SETTINGS', message: 'O settings.json atual é inválido e não será sobrescrito.', state: publicSettingsState(current) };
  }
  if (current.revision !== expectedRevision) {
    return {
      ok: false,
      code: 'CONFLICT',
      message: 'O settings.json foi alterado fora deste aplicativo. Recarregue o arquivo e tente novamente.',
      state: publicSettingsState(current)
    };
  }

  const built = buildUpdatedText(current.text, values);
  if (!built.ok) {
    return { ok: false, code: built.code || 'INVALID_VALUES', errors: built.errors || [], state: publicSettingsState(current) };
  }
  if (built.changedKeys.length === 0) {
    return { ok: true, changedKeys: [], state: publicSettingsState(current) };
  }

  const body = Buffer.from(built.text, 'utf8');
  const bytes = current.hasBom ? Buffer.concat([UTF8_BOM, body]) : body;
  const expectedBytesFingerprint = fingerprintBytes(bytes);

  try {
    if (!current.exists) {
      const created = await atomicCreateNoReplace(current.settingsPath, bytes, {
        beforePublish: options.beforeCommit
      });
      if (!created.created) {
        const latest = readSettingsFile(projectRoot);
        return {
          ok: false,
          code: 'CONFLICT',
          message: 'O settings.json foi criado por outro programa durante o salvamento. Recarregue o arquivo e tente novamente.',
          state: publicSettingsState(latest)
        };
      }
      if (typeof options.afterCommit === 'function') {
        await options.afterCommit(null, current.settingsPath);
      }
    } else {
      await atomicWriteFile(current.settingsPath, bytes, {
        beforeCommit: options.beforeCommit,
        afterCommit: options.afterCommit,
        // Last controllable revision check before the replacement primitive.
        // This is not a compare-and-swap; the displaced backup below is the
        // authoritative conflict evidence.
        beforeRename: async () => {
          const seamState = readSettingsFile(projectRoot);
          if (seamState.revision !== expectedRevision) {
            const conflict = new Error('O settings.json foi alterado durante o salvamento.');
            conflict.code = 'EXTERNAL_CONFLICT';
            throw conflict;
          }
        },
        commit: (tempPath) => commitExistingWithConflictBackup({
          target: current.settingsPath,
          temp: tempPath,
          expectedFingerprint: current.revision,
          newFingerprint: expectedBytesFingerprint,
          replaceFile: options.replaceFile
        })
      });
    }

    const writtenBytes = await fs.promises.readFile(current.settingsPath);
    if (fingerprintBytes(writtenBytes) !== expectedBytesFingerprint) {
      return {
        ok: false,
        code: 'READ_AFTER_WRITE',
        message: 'O settings.json foi alterado por outro programa durante o salvamento. Recarregue o arquivo.',
        state: publicSettingsState(readSettingsFile(projectRoot))
      };
    }

    const after = readSettingsFile(projectRoot);
    if (!after.valid) {
      return { ok: false, code: 'READ_AFTER_WRITE', message: 'O arquivo foi gravado, mas não pôde ser lido de volta. Verifique o settings.json.', state: publicSettingsState(after) };
    }
    if (after.revision !== expectedBytesFingerprint) {
      return {
        ok: false,
        code: 'CONFLICT',
        message: 'O settings.json foi alterado por outro programa depois do salvamento. Recarregue o arquivo e tente novamente.',
        state: publicSettingsState(after)
      };
    }
    return { ok: true, changedKeys: built.changedKeys, state: publicSettingsState(after) };
  } catch (error) {
    if (error && error.code === 'EXTERNAL_CONFLICT') {
      const latest = readSettingsFile(projectRoot);
      const recovery = error.recoveryPath || null;
      return {
        ok: false,
        code: 'CONFLICT',
        message: recovery
          ? `O settings.json foi alterado fora deste aplicativo. Recarregue o arquivo. A cópia de recuperação foi preservada em ${recovery}.`
          : 'O settings.json foi alterado fora deste aplicativo. Recarregue o arquivo e tente novamente.',
        recoveryPath: recovery,
        state: publicSettingsState(latest)
      };
    }
    return {
      ok: false,
      code: 'WRITE_FAILED',
      message: `Não foi possível salvar o settings.json: ${error.message}`,
      recoveryPath: error && error.recoveryPath ? error.recoveryPath : null,
      state: publicSettingsState(current)
    };
  }
}

/**
 * Create a complete file only if the target does not exist. The staged bytes are
 * published with an atomic no-replace primitive: .NET File.Move on Windows
 * (works on FAT/exFAT) and a hard link on other systems. There is no direct
 * exclusive-write fallback, so a published settings.json is never partial.
 */
async function atomicCreateNoReplace(target, data, options = {}) {
  const tempPath = temporaryPathFor(target);
  let tempHandle = null;
  try {
    tempHandle = await fs.promises.open(tempPath, 'wx', 0o600);
    await tempHandle.writeFile(data);
    await tempHandle.sync();
    await tempHandle.close();
    tempHandle = null;

    if (typeof options.beforePublish === 'function') {
      await options.beforePublish(tempPath);
    }

    if (process.platform === 'win32' || options.forceExclusiveFallback === true) {
      if (typeof options.beforeFallbackWrite === 'function') {
        await options.beforeFallbackWrite();
      }
      if (process.platform === 'win32') {
        const moved = await moveFileNoReplace({ source: tempPath, target });
        if (!moved.ok) {
          if (moved.code === 'EXISTS') {
            return { created: false };
          }
          throw new Error(moved.message || 'A publicação atômica do settings.json falhou.');
        }
      } else {
        // Test-only fallback seam. Production non-Windows paths use the hard
        // link above; this branch is never selected by the application.
        if (fs.existsSync(target)) {
          return { created: false };
        }
        await fs.promises.rename(tempPath, target);
      }
    } else {
      try {
        await fs.promises.link(tempPath, target);
      } catch (error) {
        if (error && error.code === 'EEXIST') {
          return { created: false };
        }
        throw new Error('O sistema de arquivos não suporta publicação atômica sem sobrescrever o settings.json.');
      }
    }

    if (readFingerprintOrNull(target) !== fingerprintBytes(data)) {
      throw new Error('O settings.json mudou durante a publicação; o conteúdo existente foi preservado.');
    }
    return { created: true };
  } finally {
    if (tempHandle) {
      await tempHandle.close().catch(() => {});
    }
    await fs.promises.rm(tempPath, { force: true }).catch(() => {});
  }
}

/**
 * Materialize an absent settings.json as an empty object. This is used only
 * after the owner confirms a workflow, so the child process reads a concrete
 * file that can be locked for the launch window.
 */
async function ensureSettingsFile(projectRoot, options = {}) {
  const settingsPath = settingsPathFor(projectRoot);
  try {
    const created = await atomicCreateNoReplace(settingsPath, '{}\n', options);
    return { ok: true, created: created.created };
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      return { ok: true, created: false };
    }
    return { ok: false, code: 'CREATE_FAILED', message: `Não foi possível criar o settings.json: ${error.message}` };
  }
}

module.exports = {
  settingsPathFor,
  readSettingsFile,
  publicSettingsState,
  saveSettingsFile,
  ensureSettingsFile,
  atomicWriteFile,
  atomicCreateNoReplace,
  fingerprintBytes
};
