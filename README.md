# WAMP Lab Setup Script

Script de automação para preparação de computadores de laboratório para provas práticas de programação web.

O pacote também inclui **Sessão de prova**, um aplicativo desktop offline para Windows x64 que edita o `settings.json`, mostra o impacto de cada modo e abre os mesmos scripts em um console separado. O aplicativo não altera os contratos dos scripts em lote.

## Propósito

Este script foi desenvolvido para preparar os computadores do laboratório antes de provas. Ele realiza a limpeza completa dos arquivos de alunos anteriores e instala os arquivos necessários para a prova.

### Contexto de Uso

- **Quando usar**: Antes de aplicar provas práticas nos laboratórios de informática
- **Ambiente**: Computadores com WAMP64 instalado para desenvolvimento web (PHP/MySQL)
- **Segurança**: Os cabos de rede são removidos fisicamente dos PCs para garantir que não haja acesso à internet durante a prova

## O que os Scripts Fazem

São estes scripts, que ficam juntos na raiz do pendrive:

- **Sessão de prova** (`SessaoDeProva.exe`, pasta portátil): interface para editar o `settings.json` e iniciar `setup_session.bat` ou `finish_session.bat` com confirmação do impacto. Não é necessário instalar.
- **`setup_session.bat`**: o script principal. Lê o `settings.json` (opcional) e executa só as operações habilitadas: chama o `cleanup_wamp.bat`, inicia o WAMP (`start_wamp.bat`), importa o banco da prova com o `import_database.bat`, copia a prova, inicia o `Monitor.ps1` e abre o VS Code.
- **`cleanup_wamp.bat`**: só limpa o computador (etapas 1 a 7). Pode ser executado sozinho, por exemplo depois da prova.
- **`import_database.bat`**: importa (ou remove) o banco da prova. Pode ser executado sozinho.
- **`start_wamp.bat`**: inicia o WAMP e espera o MySQL responder. Usado pelo setup e pelo `import_database.bat`. Pode ser executado sozinho.
- **`finish_session.bat`**: lê o `settings.json`, copia o projeto do www de volta para o pendrive, encerra o monitor (o log fica na cópia ou na pasta dos scripts quando não há cópia) e roda o `cleanup_wamp.bat`.
- **`settings.json`** (opcional) e **`Read-Settings.ps1`**: configuração das operações do setup e do finish. Veja [Configurações](#configurações-settingsjson).

Também há o `Monitor.ps1` (registra processos de LLMs, como Ollama, LM Studio e llama.cpp, e conexões de dispositivos, como pendrives, durante a prova). Veja [MONITOR.md](MONITOR.md).

Os módulos são opcionais: se `cleanup_wamp.bat`, `start_wamp.bat` ou `import_database.bat` não estiver no pendrive, o setup avisa e pula aquela etapa (o `import_database.bat` precisa do `start_wamp.bat`). No setup, se um módulo existir e falhar, o setup para. No cleanup, uma falha ao remover um banco (ex: MySQL desligado) só gera um aviso, e a limpeza dos arquivos continua. O `settings.json` só pode existir junto com o `Read-Settings.ps1`.

| Etapa | Script | Ação | Motivo |
|-------|--------|------|--------|
| 1 | cleanup | Limpa pastas do usuário atual | Remove arquivos de sessões anteriores |
| 2 | cleanup | Limpa pastas públicas "ALUNO" (D:) | Limpa áreas compartilhadas onde alunos salvam arquivos |
| 3 | cleanup | Limpa perfil do usuário ALUNO | Remove arquivos do perfil padrão de aluno |
| 4 | cleanup | Remove os bancos dos projetos do www | Chama `import_database.bat <projeto> cleanup` para cada pasta do www, antes de apagá-las |
| 5 | cleanup | Limpa pasta www do WAMP | Prepara ambiente limpo para a prova |
| 6 | cleanup | Sincroniza extensões do VS Code | **Remove extensões não permitidas e instala as obrigatórias** |
| 7 | cleanup | Esvazia lixeira | Impede recuperação de arquivos anteriores |
| 8 | setup | Inicia o WAMP | Chama `start_wamp.bat`, que abre o WAMP como `Administrador` e espera o MySQL responder |
| 9 | setup | Copia arquivos da prova | Remove metadados do macOS (`._*`, `.DS_Store`), importa o banco da prova (`import_database.bat`) e transfere os arquivos do pendrive para o WAMP |
| 10 | setup | Inicia o monitor | `Monitor.ps1` registra processos de LLMs e conexões de dispositivos |
| 11 | setup | Abre VS Code | Inicia o ambiente de desenvolvimento no projeto copiado |
| 12 | finish | Copia o projeto de volta | Salva o projeto do www em `<pendrive>\<destinationFolder>\<projeto>` |
| 13 | finish | Encerra o monitor | O log vai para a pasta copiada no pendrive |
| 14 | finish | Limpa o computador | Roda o `cleanup_wamp.bat` |

Cada operação pode ser desligada no `settings.json`.

## Como Usar

### Preparação

1. Copie a pasta portátil do aplicativo para o pendrive, com `SessaoDeProva.exe`, `setup_session.bat`, `finish_session.bat`, `cleanup_wamp.bat`, `import_database.bat`, `start_wamp.bat`, `Monitor.ps1`, `Read-Settings.ps1` e `extensions.txt` na mesma pasta (e o `settings.json`, se for usar)
2. Crie uma pasta no pendrive com os arquivos da prova (ex: `prova-php-01`)
3. Edite `extensions.txt` com a lista exata de extensões que devem estar instaladas

### Aplicativo Sessão de prova (recomendado)

1. Copie a pasta portátil inteira para o pendrive (o `SessaoDeProva.exe` e os scripts precisam ficar na mesma pasta). A pasta da prova (`sourceFolder`) fica ao lado do executável e dos scripts; o encerramento grava em `<letra do pendrive>:\<destinationFolder>\<projeto>`.
2. Dê duplo clique em `SessaoDeProva.exe`.
3. Escolha **Preparar sessão** ou **Encerrar sessão**. O painel de impacto e a confirmação mostram o que será executado.
4. Edite a configuração na própria janela. As alterações são salvas automaticamente no `settings.json` ao sair do campo ou após uma pequena pausa.
5. Confirme a execução. O workflow abre em um console separado e visível; o aplicativo apenas acompanha o processo e informa o código de saída observado.

O aplicativo não inicia o workflow no macOS ou em outro sistema que não seja Windows. Nesse ambiente de desenvolvimento, a confirmação pode ser visualizada, mas a execução real fica bloqueada.

### Execução manual (antes da prova)

1. Remova o cabo de rede do computador
2. Insira o pendrive no PC
3. Execute `setup_session.bat` (ou use o aplicativo)
4. Quando solicitado, digite o nome da pasta da prova (ex: `prova-php-01`), se `sourceFolder` não estiver no `settings.json`
5. Aguarde a conclusão

### Só limpar (depois da prova)

Execute `cleanup_wamp.bat`. Ele faz as etapas 1 a 7 e não pede nome de pasta. Como os bancos são removidos a partir dos `.sql` das pastas do www, o banco da prova que estava instalada também é apagado.

### Estrutura do Pendrive

```
📁 Pendrive (E:\ ou F:\)
├── SessaoDeProva.exe        ← Aplicativo portátil (sem instalação)
├── resources/               ← Runtime do aplicativo
├── setup_session.bat
├── finish_session.bat
├── settings.json             ← Opcional (veja settings.example.json)
├── Read-Settings.ps1
├── Monitor.ps1
├── start_wamp.bat
├── cleanup_wamp.bat
├── import_database.bat
├── extensions.txt
└── 📁 prova-php-01/          ← Pasta com arquivos da prova
    ├── index.php
    ├── conexao.php
    ├── api/banco.sql         ← Banco da prova (opcional, em qualquer subpasta)
    └── ...
```

## Aplicativo Sessão de prova

### Janela e estados

- **Preparar sessão** e **Encerrar sessão** ficam lado a lado, com o impacto resumido logo abaixo. Use **Ver todos os efeitos** para abrir a lista completa.
- A confirmação sempre abre com **Cancelar** em foco. Quando `copyProjectBack` está `false` e `cleanup` está `true`, o botão de encerrar só é liberado depois de marcar explicitamente que o projeto será apagado sem cópia.
- A janela aceita rolagem em telas pequenas e mantém a ação principal no rodapé. O layout foi verificado em 1120×800 e 760×535.
- O aplicativo não fecha enquanto um workflow está em execução. Ao fechar, ele tenta salvar; se o salvamento falhar ou demorar, a janela continua aberta para tentar novamente ou para um descarte explícito.

### Salvamento e conflitos

- Chaves desconhecidas e valores conhecidos não editados são preservados. A gravação usa edições pontuais no JSON.
- Campos de texto em branco removem a chave e restauram o padrão documentado; `null` também vale como “não definido”.
- Um arquivo inválido, com tipos incompatíveis, comentários, vírgula final, chaves duplicadas (inclusive com diferença de maiúsculas/minúsculas) ou chave de objeto vazia nunca é sobrescrito. Corrija-o fora do aplicativo e use **Recarregar**.
- O aplicativo recusa texto com aspas duplas, quebras de linha ou caracteres que possam ser reinterpretados pelos `.bat` (`%`, `!`, `&`, `|`, `<`, `>`, `^`, `(`, `)`). A mensagem no campo explica o caractere recusado.
- UTF-8 (com ou sem BOM) é lido e preservado. UTF-16/UTF-32 é recusado.
- Antes de salvar, o aplicativo compara a revisão do arquivo com a última leitura. Se outro programa alterou o `settings.json`, o salvamento é recusado, o arquivo externo é preservado e o aplicativo oferece **Recarregar**. Há uma checagem adicional imediatamente antes da troca atômica, mas isso não é um compare-and-swap: um escritor externo que ignore o compartilhamento ainda pode alterar o arquivo no intervalo mínimo entre a checagem e o `rename`. Nesse caso o aplicativo relata o conflito e manda recarregar; não há promessa de CAS.
- O salvamento usa um arquivo temporário na mesma pasta e uma publicação atômica sem sobrescrever bytes desconhecidos. No Windows, arquivos existentes usam `System.IO.File.Replace` via Windows PowerShell, com backup na mesma pasta; os bytes realmente deslocados são comparados com a revisão confirmada. Se o sistema de arquivos não suportar essa primitiva segura, o salvamento falha com o arquivo original preservado — não há sobrescrita silenciosa. Em outros sistemas, o teste usa hard link + rename; a recuperação de conflito no Windows é conservadora: mantém o `.bak` e informa o caminho, sem mover um destino que possa ter sido reocupado por um terceiro.
- A criação inicial usa `System.IO.File.Move` sem sobrescrever no Windows (funciona em FAT/exFAT) e hard link em outros sistemas. O arquivo só aparece completo; não há gravação exclusiva direta que publique bytes parciais. Se o `settings.json` não existe, ele só é criado depois da confirmação de um workflow, como `{}`, para que o console leia um arquivo concreto protegido por trava de leitura.

### Execução e ambiente

- O aplicativo inicia apenas `.\setup_session.bat` ou `.\finish_session.bat` na pasta onde o executável está, via `cmd.exe` do sistema, com `Start-Process -WindowStyle Normal -PassThru`. O console é visível e interativo; o aplicativo aguarda apenas o processo `cmd`, não processos que o workflow deixe abertos (como o monitor ou o VS Code). O código de saída é o observado desse processo; o aplicativo nunca afirma que a prova foi preparada ou encerrada com sucesso.
- Antes de abrir o console, um auxiliar fixo do Windows PowerShell 5.1 adquire um mutex (evita execução duplicada), abre o `settings.json` com `FileShare.Read` e espera a confirmação. O arquivo fica protegido contra escrita externa durante a execução; o mutex e a trava são mantidos até o processo `cmd` terminar.
- Variáveis internas herdadas (`CFG_*`, `WAMP_AUTOSTART`, `DB_FILE`, `SETUP_WAMP_SKIP_*`, `CLEANUP_WAMP_NO_PAUSE`, `IMPORT_DATABASE_NO_PAUSE`, `START_WAMP_NO_PAUSE`) são removidas do processo filho. `WAMP_WWW` e `SOURCE_FOLDER` são definidas a partir dos valores efetivos mostrados no aplicativo, para que o console não seja influenciado por valores antigos do ambiente. `MYSQL_PASS`, `MYSQL_START_TIMEOUT` e `WAMP_ADMIN_USER` continuam disponíveis.
- A execução real é habilitada somente em Windows. O modo de desenvolvimento em macOS usa uma pasta de fixture explícita (`--fixture-root`) e nunca lê o `settings.json` do checkout.

## Configurações (settings.json)

O `setup_session.bat` e o `finish_session.bat` leem um `settings.json` opcional, que fica ao lado dos scripts (veja [settings.example.json](settings.example.json) com todas as chaves). Sem o arquivo, ou sem uma chave, vale o padrão da tabela: tudo habilitado. Valores inválidos (JSON quebrado, texto no lugar de `true`/`false`) param o script com um erro, e chaves desconhecidas geram um aviso.

| Chave | Tipo | Padrão | Script | O que faz |
|-------|------|--------|--------|-----------|
| `cleanup` | boolean | `true` | setup, finish | Executa o `cleanup_wamp.bat` (no setup, antes de tudo; no finish, no fim) |
| `wampFolder` | string | variável `WAMP_WWW`, senão `C:\wamp64\www` | setup, finish | Pasta do servidor web local (www) |
| `sourceFolder` | string | variável `SOURCE_FOLDER`; senão pergunta no setup e lista o www no finish | setup, finish | Pasta da prova no pendrive. No finish, o projeto de mesmo nome dentro do www |
| `removeMacosJunk` | boolean | `true` | setup | Remove metadados do macOS da pasta da prova antes de copiar |
| `startWamp` | boolean | `true` | setup, finish | Inicia o WAMP. Com `false`, nenhum script inicia o WAMP (importar ou remover bancos falha se o MySQL estiver desligado) |
| `importDb` | boolean | `true` | setup | Importa o banco da prova |
| `dbFile` | string | o único `.sql` da pasta | setup | Arquivo `.sql` a importar: só o nome (ex: `banco.sql`, procurado nas subpastas) ou o caminho a partir da pasta da prova (ex: `public/api/banco.sql`). Caminhos com `..` ou absolutos são recusados. Se não for encontrado, o setup para |
| `copyProject` | boolean | `true` | setup | Copia a pasta da prova para o www |
| `monitorLocalLlm` | boolean | `true` | setup, finish | Monitora processos de LLMs locais |
| `llmProcesses` | string | lista padrão do `Monitor.ps1` | setup | Nomes de processo separados por vírgula (ex: `ollama,LM Studio`), sem `.exe`. Substituem a lista padrão |
| `monitorExternalDrive` | boolean | `true` | setup, finish | Registra conexões de dispositivos, como pendrives e HDs externos |
| `openInVscode` | boolean | `true` | setup | Abre o projeto copiado no VS Code. Só abre se `copyProject` for `true` |
| `copyProjectBack` | boolean | `true` | finish | Copia o projeto do www de volta para o pendrive |
| `destinationFolder` | string | pergunta no finish | finish | Pasta no pendrive que recebe o projeto: `<pendrive>\<destinationFolder>\<projeto>` |

Exemplo mínimo (só troca o que não é padrão). Em JSON, a barra invertida é escrita duas vezes:

```json
{
  "sourceFolder": "prova-php-01",
  "dbFile": "banco.sql",
  "monitorExternalDrive": false,
  "destinationFolder": "resultados"
}
```

- `monitorLocalLlm` e `monitorExternalDrive` ligam partes do mesmo `Monitor.ps1`. Com os dois em `false`, o monitor não é iniciado no setup nem encerrado no finish.
- No finish, o log do monitor vai para a pasta copiada no pendrive; com `copyProjectBack` em `false`, vai para a pasta do executável/scripts (não necessariamente a raiz do pendrive).
- Com `cleanup` em `true` e `copyProjectBack` em `false`, o finish apaga o projeto do www sem salvar uma cópia (ele avisa antes).
- O `settings.json` vale só para o setup e o finish. O `cleanup_wamp.bat` e o `import_database.bat` executados sozinhos não o leem; quando chamados pelo setup ou pelo finish, recebem `wampFolder` e `startWamp` (e o setup passa `dbFile` ao `import_database.bat`).

## Importar o Banco da Prova

O `import_database.bat` recebe a pasta da prova como argumento, procura um arquivo `.sql` dentro dela (incluindo subpastas) e o importa no MySQL do WAMP da máquina. Ele usa o `mysql.exe` do WAMP (`C:\wamp64\bin\mysql\...` ou `C:\wamp\...`, com MariaDB como alternativa) e o usuário `root` sem senha.

| Comando | O que faz |
|---------|-----------|
| `import_database.bat prova-php-01` | Executa o `.sql` encontrado na pasta (cria o banco da prova) |
| `import_database.bat prova-php-01 cleanup` | Só remove o(s) banco(s) do `.sql`, sem executar o script |

- Antes de importar ou remover, o script chama o `start_wamp.bat`, que verifica se o servidor MySQL está respondendo (`mysqladmin ping`). Se não estiver, abre o WAMP do mesmo jeito que o atalho do laboratório, como `Administrador` e com a senha salva (`runas /user:Administrador /savecred "cmd /C c:\wamp64\wampmanager.exe"`), e espera o MySQL subir por até 60 segundos (`MYSQL_START_TIMEOUT`). Se o WAMP já estiver aberto com o MySQL parado, inicia o serviço do MySQL/MariaDB da mesma forma. O usuário pode ser trocado com `WAMP_ADMIN_USER`. Se a senha ainda não estiver salva, o `runas` pede a senha uma vez no terminal. Com `WAMP_AUTOSTART=0` (`startWamp: false`), o WAMP não é aberto e o script dá erro se o MySQL estiver desligado.
- Com `DB_FILE` definido (`dbFile` no `settings.json`), só esse arquivo é importado, mesmo que a pasta tenha outros `.sql`: um nome simples é procurado nas subpastas e um caminho (`public/api/banco.sql` ou `public\api\banco.sql`) é lido a partir da pasta da prova. Se ele não existir, o script dá erro. O modo `cleanup` ignora `DB_FILE`.
- Se não houver `.sql` na pasta, o WAMP não é iniciado.
- A pasta pode ser relativa ao script (ex: `prova-php-01`) ou um caminho completo.
- A pasta deve ter **um único** `.sql` (a menos que `DB_FILE` esteja definido). Com mais de um, o script dá erro. Sem nenhum, ele avisa e termina sem erro (o setup segue sem importar).
- Arquivos de metadados do macOS (`._*.sql`) são ignorados.
- No modo `cleanup`, os nomes dos bancos são lidos das instruções `CREATE DATABASE`/`CREATE SCHEMA` e `USE` do arquivo, e cada um é removido com `DROP DATABASE IF EXISTS`. Os bancos de sistema do MySQL (`mysql`, `sys`, `information_schema`, `performance_schema`) nunca são removidos.
- O `cleanup_wamp.bat` usa o modo `cleanup` em cada pasta do `www` antes de apagá-la, para remover o banco da prova anterior.
- Se o `root` do MySQL tiver senha, defina `MYSQL_PASS` antes de executar (ex: `set MYSQL_PASS=senha` no prompt).

## Extensões do VS Code

O `cleanup_wamp.bat` ajusta o VS Code para bater exatamente com `extensions.txt`.

- Extensões **instaladas mas fora da lista** são removidas
- Extensões **presentes na lista mas ainda não instaladas** são instaladas

### Por que remover extensões?

- Alunos instalam extensões de **IA** (GitHub Copilot, Tabnine, etc.) que não são permitidas em provas
- Extensões desnecessárias podem atrapalhar ou dar vantagem indevida

Para definir as extensões obrigatórias, edite `extensions.txt` com o ID da extensão (uma por linha).

## Caminhos Configurados

| Variável | Caminho | Descrição |
|----------|---------|-----------|
| `WAMP_WWW` | `C:\wamp64\www` | Pasta raiz do servidor web (ou `wampFolder` no `settings.json`) |
| `ALUNO_PROFILE` | `C:\Users\aluno` | Perfil padrão dos alunos |
| `DOC_PATH` | `D:\Documentos\aluno` | Pasta pública (PT-BR) |
| `DOCS_PATH` | `D:\Documents\aluno` | Pasta pública (EN) |

## ⚠️ Avisos Importantes

- **Script destrutivo**: Apaga permanentemente arquivos de usuários
- **Execute apenas em laboratórios**: Nunca execute em máquinas pessoais
- **Teste antes**: Valide em um PC de teste antes de aplicar em todos
- **Backup**: Se necessário, faça backup antes de executar

## Requisitos

- Windows 10/11 x64 para o aplicativo e os workflows
- Windows PowerShell 5.1 (incluso no Windows; não use `PATH` para localizá-lo)
- WAMP64 instalado em `C:\wamp64`
- VS Code instalado e acessível via linha de comando (`code`)

## Desenvolvimento, testes e pacote portátil

Requisitos de desenvolvimento: Node.js 22.12.0 ou superior e npm (piso exigido pelo Electron 45.6.1 e pelo @electron/packager 20.3.1). O aplicativo em si não precisa de Node instalado.

```sh
npm ci
npm test
npm run package:win
```

- `npm test` executa os testes de contrato, o parser/gravador de settings, conflito externo, falha de commit, preservação de chaves desconhecidas, preview, trava de execução e contrato da interface. Os testes usam somente pastas temporárias e nunca leem ou gravam o `settings.json` do projeto.
- Os testes do leitor existente podem ser executados com Windows PowerShell ou PowerShell 7: `pwsh -NoProfile -File tests/Read-Settings.Tests.ps1`.
- `npm run package:win` gera uma pasta portátil para Windows x64 em `/private/tmp/sessao-de-prova-package` no macOS ou em `%TEMP%\sessao-de-prova-package` no Windows. Defina `SESSIONAPP_PACKAGE_OUT` para outro destino. O script sempre monta uma área temporária com uma lista positiva de arquivos (manifesto, runtime `desktop/`, `jsonc-parser`), independentemente de existir `node_modules` local; pastas ignoradas ou não rastreadas do checkout não entram no `app.asar`. O `settings.json` real não é copiado.
- A pasta final contém `SessaoDeProva.exe`, o runtime do Electron, `README.md`, `MONITOR.md`, `LICENSE.project` e os scripts originais ao lado do executável. A licença upstream do Electron (`LICENSE` e `LICENSES.chromium.html`) é preservada; a licença do projeto fica em `LICENSE.project`.
- O empacotamento não gera instalador e não envia nada para a rede. O script prepara a área temporária mesmo quando o projeto já tem `node_modules`, usando o `jsonc-parser` resolvido. Na primeira execução, o runtime Windows do Electron pode ser baixado se ainda não estiver no cache local.
- Fixtures e capturas de desenvolvimento ficam fora do checkout, em diretórios temporários. O aplicativo carrega `settings.json` ao lado do executável; em desenvolvimento, use `--fixture-root=<pasta>` para apontar para uma fixture segura.
- Limitação real de armazenamento: no Windows, arquivos existentes usam `System.IO.File.Replace` com backup na mesma pasta; o hash dos bytes realmente deslocados é comparado com a revisão confirmada. Em conflito, o `.bak` exato é preservado e o caminho é informado; a recuperação automática só move o backup quando o destino está ausente, para não deslocar um terceiro escritor. Em outros sistemas, o teste usa hard link + rename; a checagem antes do `rename` não é CAS e um escritor que substitua o alvo no intervalo mínimo pode não ser detectado. Sistemas de arquivos sem a primitiva segura fazem o salvamento falhar com o arquivo original preservado. A primitiva Windows é coberta por seam injetado no Mac, não por runtime Windows real. O auxiliar de execução mantém `FileShare.Read` durante o workflow para bloquear escritores normais.

## Licença

MIT License - Veja [LICENSE](LICENSE) para detalhes.
