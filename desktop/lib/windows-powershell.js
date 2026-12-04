'use strict';

const fs = require('node:fs');
const path = require('node:path');

/**
 * Resolve inbox Windows PowerShell 5.1 by its system location, never through
 * PATH. Sysnative is a fallback for a 32-bit process on 64-bit Windows.
 */
function resolveSystemPowerShell(options = {}) {
  const exists = options.exists || ((candidate) => fs.existsSync(candidate));
  const roots = [
    options.systemRoot,
    process.env.SystemRoot,
    process.env.WINDIR,
    'C:\\Windows'
  ].filter(Boolean);

  const seen = new Set();
  for (const root of roots) {
    for (const directory of ['System32', 'Sysnative']) {
      const candidate = path.win32.join(root, directory, 'WindowsPowerShell', 'v1.0', 'powershell.exe');
      if (seen.has(candidate)) {
        continue;
      }
      seen.add(candidate);
      if (exists(candidate)) {
        return candidate;
      }
    }
  }
  return null;
}

module.exports = { resolveSystemPowerShell };
