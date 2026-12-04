'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { packager } = require('@electron/packager');

const projectRoot = path.resolve(__dirname, '..', '..');
const packageJson = require(path.join(projectRoot, 'package.json'));
const defaultOut = process.platform === 'darwin'
  ? '/private/tmp/sessao-de-prova-package'
  : path.join(os.tmpdir(), 'sessao-de-prova-package');
const outDir = path.resolve(process.env.SESSIONAPP_PACKAGE_OUT || defaultOut);
let stagingRoot = null;

const desktopRuntimeFiles = [
  'desktop/main.js',
  'desktop/preload.js',
  'desktop/index.html',
  'desktop/styles.css',
  'desktop/renderer.js',
  'desktop/lib/settings.js',
  'desktop/lib/settings-file.js',
  'desktop/lib/workflow.js',
  'desktop/lib/launch-gate.js',
  'desktop/lib/windows-powershell.js',
  'desktop/lib/launch-helper-script.js',
  'desktop/lib/windows-replace.js'
];

const runtimeFiles = [
  'setup_session.bat',
  'finish_session.bat',
  'cleanup_wamp.bat',
  'import_database.bat',
  'start_wamp.bat',
  'Monitor.ps1',
  'Read-Settings.ps1',
  'extensions.txt',
  'settings.example.json',
  'MONITOR.md',
  'README.md'
];

function resolveJsoncParser() {
  try {
    return path.dirname(require.resolve('jsonc-parser/package.json'));
  } catch {
    throw new Error('jsonc-parser não está disponível. Execute npm ci --omit=dev antes de empacotar.');
  }
}

/**
 * Always stage a positive allowlist. Packaging must never inherit arbitrary
 * ignored, untracked, private, exam or results folders from the checkout.
 */
function stageApplication() {
  const base = process.platform === 'darwin' ? '/private/tmp' : os.tmpdir();
  stagingRoot = fs.mkdtempSync(path.join(base, 'sessao-de-prova-stage-'));
  const stagedPackage = {
    name: packageJson.name,
    productName: packageJson.productName,
    version: packageJson.version,
    private: true,
    description: packageJson.description,
    license: packageJson.license,
    main: packageJson.main,
    dependencies: {
      'jsonc-parser': packageJson.dependencies['jsonc-parser']
    }
  };
  fs.writeFileSync(path.join(stagingRoot, 'package.json'), `${JSON.stringify(stagedPackage, null, 2)}\n`);

  for (const relative of desktopRuntimeFiles) {
    const source = path.join(projectRoot, relative);
    if (!fs.existsSync(source)) {
      throw new Error(`Arquivo de runtime desktop ausente: ${relative}`);
    }
    const destination = path.join(stagingRoot, relative);
    fs.mkdirSync(path.dirname(destination), { recursive: true });
    fs.copyFileSync(source, destination);
  }

  const dependencyDir = resolveJsoncParser();
  fs.mkdirSync(path.join(stagingRoot, 'node_modules'), { recursive: true });
  fs.cpSync(dependencyDir, path.join(stagingRoot, 'node_modules', 'jsonc-parser'), { recursive: true });
  return stagingRoot;
}

async function main() {
  const packageRoot = stageApplication();
  const results = await packager({
    dir: packageRoot,
    out: outDir,
    platform: 'win32',
    arch: 'x64',
    name: 'SessaoDeProva',
    appVersion: packageJson.version,
    electronVersion: packageJson.devDependencies.electron,
    asar: true,
    overwrite: true,
    prune: true,
    quiet: false,
    win32metadata: {
      CompanyName: 'IFSul',
      FileDescription: 'Sessão de prova',
      ProductName: 'Sessão de prova',
      InternalName: 'SessaoDeProva',
      OriginalFilename: 'SessaoDeProva.exe'
    }
  });

  if (!Array.isArray(results) || results.length === 0) {
    throw new Error('O empacotador não retornou uma pasta de saída.');
  }
  const appDir = results[0];
  for (const file of runtimeFiles) {
    const source = path.join(projectRoot, file);
    if (!fs.existsSync(source)) {
      throw new Error(`Arquivo de runtime ausente: ${file}`);
    }
    fs.copyFileSync(source, path.join(appDir, file));
  }
  fs.copyFileSync(path.join(projectRoot, 'LICENSE'), path.join(appDir, 'LICENSE.project'));
  if (fs.existsSync(path.join(appDir, 'settings.json'))) {
    throw new Error('O pacote não pode conter settings.json local.');
  }
  if (!fs.existsSync(path.join(appDir, 'LICENSE'))) {
    throw new Error('A licença upstream do Electron não foi preservada.');
  }
  console.log(`Pacote portátil: ${appDir}`);
  console.log(`Executável: ${path.join(appDir, 'SessaoDeProva.exe')}`);
}

main().catch((error) => {
  console.error(error.stack || error.message);
  process.exitCode = 1;
}).finally(() => {
  if (stagingRoot) {
    fs.rmSync(stagingRoot, { recursive: true, force: true });
  }
});
