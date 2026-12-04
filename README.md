# WAMP Lab Setup Script

Script de automação para preparação de computadores de laboratório para provas práticas de programação web.

## Propósito

Este script foi desenvolvido para preparar os computadores do laboratório antes de provas. Ele realiza a limpeza completa dos arquivos de alunos anteriores e instala os arquivos necessários para a prova.

### Contexto de Uso

- **Quando usar**: Antes de aplicar provas práticas nos laboratórios de informática
- **Ambiente**: Computadores com WAMP64 instalado para desenvolvimento web (PHP/MySQL)
- **Segurança**: Os cabos de rede são removidos fisicamente dos PCs para garantir que não haja acesso à internet durante a prova

## O que os Scripts Fazem

São estes scripts, que ficam juntos na raiz do pendrive:

- **`setup_session.bat`**: o script principal. Lê o `settings.json` (opcional) e executa só as operações habilitadas: chama o `cleanup_wamp.bat`, inicia o WAMP (`start_wamp.bat`), importa o banco da prova com o `import_database.bat`, copia a prova, inicia o `Monitor.ps1` e abre o VS Code.
- **`cleanup_wamp.bat`**: só limpa o computador (etapas 1 a 7). Pode ser executado sozinho, por exemplo depois da prova.
- **`import_database.bat`**: importa (ou remove) o banco da prova. Pode ser executado sozinho.
- **`start_wamp.bat`**: inicia o WAMP e espera o MySQL responder. Usado pelo setup e pelo `import_database.bat`. Pode ser executado sozinho.
- **`finish_session.bat`**: lê o `settings.json`, copia o projeto do www de volta para o pendrive, encerra o monitor (o log fica na cópia) e roda o `cleanup_wamp.bat`.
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

1. Copie `setup_session.bat`, `finish_session.bat`, `cleanup_wamp.bat`, `import_database.bat`, `start_wamp.bat`, `Monitor.ps1`, `Read-Settings.ps1` e `extensions.txt` para a raiz do pendrive (e o `settings.json`, se for usar)
2. Crie uma pasta no pendrive com os arquivos da prova (ex: `prova-php-01`)
3. Edite `extensions.txt` com a lista exata de extensões que devem estar instaladas

### Execução (antes da prova)

1. Remova o cabo de rede do computador
2. Insira o pendrive no PC
3. Execute `setup_session.bat`
4. Quando solicitado, digite o nome da pasta da prova (ex: `prova-php-01`), se `sourceFolder` não estiver no `settings.json`
5. Aguarde a conclusão

### Só limpar (depois da prova)

Execute `cleanup_wamp.bat`. Ele faz as etapas 1 a 7 e não pede nome de pasta. Como os bancos são removidos a partir dos `.sql` das pastas do www, o banco da prova que estava instalada também é apagado.

### Estrutura do Pendrive

```
📁 Pendrive (E:\ ou F:\)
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
- No finish, o log do monitor vai para a pasta copiada no pendrive; com `copyProjectBack` em `false`, vai para a raiz do pendrive.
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

- Windows 10/11
- WAMP64 instalado em `C:\wamp64`
- VS Code instalado e acessível via linha de comando (`code`)

## Licença

MIT License - Veja [LICENSE](LICENSE) para detalhes.
