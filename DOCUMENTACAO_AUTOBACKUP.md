# Documentação — AutoBackup (SyndPonto)

Aplicativo desktop em **Delphi 13 (VCL)** desenvolvido para realizar **backup automático e manual**, **validação de integridade**, **envio para o Dropbox** e **restauração segura** do banco e arquivos do sistema **SyndPonto**.

---

## 1. Visão Geral e Versão Oficial (v1.0.4)

A partir da **`v1.0.4`**, o projeto é distribuído exclusivamente na versão **32 bits** (compatível tanto com Windows 32 bits quanto Windows 64 bits):

| Executável | Plataforma | Uso recomendado |
| :--- | :--- | :--- |
| `dist\AutoBackup_32bits.exe` | Windows 32 bits *(também roda em 64 bits)* | Versão única oficial do aplicativo |

> **Observação:** mesmo se a arquitetura do `.exe` divergir da arquitetura do Firebird instalado, o backup e a leitura do **CNPJ** continuam funcionando normalmente (via `gbak.exe`, `gfix.exe` e *fallback* por `isql.exe`).

---

## 2. Interface e Funcionalidades

O aplicativo possui **três abas** (`Backup e Serviço`, `Restauração` e `E-mail (SMTP)`) e exige **execução como Administrador** + **Senha do Dia** para abrir a interface gráfica (execuções em segundo plano com `--service` / `--background` não exibem janela e não exigem senha).

### 2.1 Aba `Backup e Serviço`
- **Serviço Windows de Backup (nativo no próprio `.exe`, `--service`):**
  - LED indicador (**Verde** = `Em execução`, **Âmbar** = `Parado`, **Cinza** = `Não instalado`).
  - Campo editável **Nome do Serviço** (padrão: **`AutoBackupSyndPonto`**; para renomear após instalado, clique em `Remover`, altere o nome e clique em `Iniciar (F3)`).
  - Descrição no `services.msc`: *`Serviço automático de backup e proteção do banco de dados do sistema SyndPonto.`*
  - Botões **`Iniciar (F3)`** (instala/atualiza e inicia o serviço, removendo tarefas antigas do Agendador para evitar duplicidade), **`Parar`** e **`Remover`**.
- **Configurações do Backup:**
  - **Pastas do Backup:** exibe automaticamente quais pastas padrão foram encontradas (`BD`, `ServidorNotaFiscal`, `Relatorio`), com botões **`+`** (adicionar pastas extras) e **`-`** (remover última pasta extra). Salvo em `PASTAS_EXTRAS` no `BKPAGENDA.INI`.
  - **Pasta de Destino:** diretório local onde os arquivos `.zip` serão gravados.
  - **Volume:** opção de volume (`Único`, `20 MB`, `10 MB`, `5 MB`, `1 MB`).
  - **Atraso (seg):** atraso inicial opcional.
  - **Manter backups (dias):** retenção local automática (remove backups antigos mais velhos que o limite informado).
  - **Caminho `gbak.exe`:** detectado automaticamente nas pastas padrão do Firebird.
- **Dias da Semana e Horários:** grade de marcação (Dom–Sáb e `00:00`–`23:00`).
- **Ações:**
  - **`Atualizar (F5)`:** atualiza o status do serviço.
  - **`Fazer Backup Agora`:** dispara o backup imediatamente em segundo plano (com trava contra execução duplicada via *Mutex*).

### 2.2 Aba `Restauração`
- **Arquivo de Origem:** aceita arquivos `.zip`, `.fbk` ou `.gbak`.
- **`Validar Arquivo`:** testa a integridade do backup em uma pasta temporária (`%TEMP%`), executando `TZipFile.IsValid` (para `.zip`) e restauração de teste (`gbak -c -Z`) sem alterar o banco em produção.
- **`Iniciar Restauração`:** exige **Senha do Dia** antes de restaurar os arquivos na raiz do sistema e, ao concluir, abre uma **tela de detalhamento** listando todas as pastas, arquivos/bancos restaurados, tipo e tamanho.

### 2.3 Aba `E-mail (SMTP)`
- Envio de backup e alertas de integridade por **SMTP nativo do Windows** (PowerShell + .NET/SChannel — **zero DLLs OpenSSL externas**), suportando **STARTTLS (587)**, **SSL implícito (465)** e **sem criptografia (25)**.
- **Presets rápidos:** Gmail, Outlook / Office 365, Yahoo, Locaweb e Personalizado.
- **Senha criptografada:** armazenada com **Windows DPAPI** (`PROTECT` + ACL restrita) em `BKP\BKPAGENDA.INI`; em tempo de envio trafega apenas via variável de ambiente (`AUTOBKP_SMTP_PASS`), nunca em disco ou na linha de comando.
- **Cópia / Destino** e **Contato do suporte** (incluído automaticamente no e-mail de alerta quando houver corrupção).
- **Botões:** `Salvar Config. E-mail` e `Testar Envio SMTP`.

### 2.4 Logs Individuais (`historico_autobkp\`)
- O próprio aplicativo cria automaticamente a pasta **`<Raiz>\historico_autobkp\`**.
- Cada movimentação (inicialização, acesso, início/conclusão/erro de backup, **backup corrompido**, restauração, serviço Windows, SMTP, Dropbox e atualização) gera **seu próprio arquivo `.log` individual** (`YYYY-MM-DD_HH-NN-SS-ZZZ_<SEQ>_<EVENTO>.log`), facilitando auditoria e envio de anexos em alertas.
- Botão **`Logs`** na aba `Backup e Serviço` abre a pasta `historico_autobkp\` diretamente no Explorer.

### 2.3 Atalhos de Teclado
- **`F5`** — Atualizar status do serviço
- **`F3`** — Iniciar agendamento (quando parado)
- **`Enter`** — Avançar campo / fechar quadros informativos
- **`Esc`** — Fechar janela / fechar quadros informativos

### 2.4 Quadro Informativo Estilizado
Todos os retornos (sucesso, aviso, informação e erro) usam um diálogo próprio com:
- Cabeçalho colorido por status (`✓` Sucesso, `i` Info, `!` Aviso, `✕` Erro).
- Card **`ARQUIVO GERADO`** com caminho completo selecionável e botão **`Abrir Pasta`** (abre o Explorer já selecionando o `.zip`).
- Card **`CONTEÚDO DO BACKUP`** (pastas, arquivos, `.fbk` e entradas no ZIP).
- Card destacado para o resultado do envio ao **Dropbox**.

---

## 3. Fluxo Completo do Backup

Executado da mesma forma no modo **manual** e no modo **automático agendado (`--background`)**:

1. **Lock de instância única (`uMutex`):** impede dois backups simultâneos.
2. **Espaço em disco e coleta de lixo (`uGarbageCollector`):** verifica espaço livre antes de iniciar.
3. **Serviço Firebird:** se estiver instalado e parado, tenta iniciá-lo silenciosamente.
4. **Cópia prévia e processamento dos bancos `.fdb`:**
   - Copia cada `.fdb` para área temporária (não trava o sistema em produção).
   - Consulta `EMPRESA` (`CNPJ` e `NOME_FANTASIA`) e `VERSAO_SISTEMA` (via FireDAC `fbclient.dll` com *fallback* via `isql.exe`).
   - Executa `gfix -v -full` (registrando aviso `WARN` no log caso seja ignorado por *lock*, *timeout* ou ausência do `gfix.exe`).
   - Executa `gbak -backup -g -Z` usando credenciais em variáveis de ambiente (`ISC_USER` / `ISC_PASSWORD`, nunca expostas na linha de comando).
   - Confirma que o `.fbk` existe e tem tamanho `> 0` bytes.
5. **Compactação e verificação real de integridade:**
   - Empacota `.fbk`, arquivo de versão (`Versao_SyndPonto_<CNPJ>.txt` contendo `SISTEMA=SyndPonto`, `EMPRESA`, `CNPJ`, `VERSAO_SISTEMA` e `DATA_BACKUP`), pastas padrão e eventuais pastas extras (`+`) em `.syn`.
   - Renomeia para `<Nome>_<CNPJ>_<dd-mm-yyyy_hh-nn-ss>_BKP<seq>.zip`.
   - Valida o `.zip` com `TZipFile.IsValid`, lê **todos os streams internos** para detectar falhas de CRC/compressão e executa **teste real de restauração temporária (`gbak -c -Z`)** do `.fbk` dentro do `.zip`.
   - **Se estiver corrompido:** descarta o `.zip` inválido (não sobe para o Dropbox), grava um log individual `*_BACKUP_CORROMPIDO.log` em `historico_autobkp\` e, se o SMTP estiver ativo, envia automaticamente um **alerta crítico por e-mail** orientando o cliente a entrar em contato com o suporte técnico da empresa.
6. **Retenção local:** remove backups antigos conforme `Manter backups (dias)`.
7. **Envio automático para o Dropbox (`uDropbox`):**
   - Renova o token automaticamente via OAuth2 (`refresh_token`) com `Content-Type: application/x-www-form-urlencoded`.
   - Envia em blocos (*chunks*) de **4 MB** com tentativas automáticas em caso de falha ou *rate limit* (`HTTP 429`).
   - Salva na estrutura abaixo e mantém os **3 backups `.zip` mais recentes** dentro da subpasta do próprio CNPJ:
     ```text
     /BackupSyndPonto/
       └── <CNPJ_DO_CLIENTE>/
             └── <Nome>_<CNPJ>_<dd-mm-yyyy_hh-nn-ss>_BKP<seq>.zip
     ```
     *(Caso o CNPJ não possa ser lido, o backup é salvo em `/BackupSyndPonto/SEM_CNPJ/`.)*
   - Em falhas de execução **agendada**, tenta enviar o log de erro para `/BackupSyndPonto/Logs`.
8. **Estado atualizado:** grava datas e sequencial em `BKP\BKPAUTOMATICO.INI`.

---

## 4. Instalação e Primeiro Uso no Cliente (Standalone)

O aplicativo é **totalmente autocontido** — na máquina do cliente basta copiar **apenas o executável** (`AutoBackup_32bits.exe` ou `AutoBackup_64bits.exe`). **Não** é necessário copiar `uSecretsLocal.inc`, `.env`, `embed_secrets.py`, `.dfm` ou DLLs do OpenSSL.

Já vai **compilado dentro do `.exe`**:
- Credenciais do banco Firebird (`EMB_DB_USER` / `EMB_DB_PASS`).
- Credenciais OAuth2 permanentes do Dropbox (`App Key` / `App Secret` / `Refresh Token`).
- Interface VCL completa (criada 100% em código), ícone (`MAINICON`) e manifesto `requireAdministrator` (`AppResource.res`).
- Cliente HTTPS nativo do Windows (**WinHTTP / SChannel** via `System.Net.HttpClient`, zero DLLs OpenSSL).

Do cliente, o app usa apenas o que já existe na instalação do **SyndPonto / Firebird** (`gbak.exe`, `gfix.exe`, `isql.exe`, `fbclient.dll`), e cria automaticamente na primeira execução os arquivos de configuração/log (`BKP\BKPAGENDA.INI`, `BKP\BKPAUTOMATICO.INI`, `AutoBkp\`).

### Passos no cliente
1. Copie **`AutoBackup_32bits.exe`** ou **`AutoBackup_64bits.exe`** para a pasta raiz do SyndPonto (ex.: `C:\SyndPonto\`).
2. Execute como **Administrador** e informe a **Senha do Dia**.
3. Na aba **`Backup e Serviço`**:
   - Escolha a **Pasta de Destino**.
   - Confirme o caminho do **`gbak.exe`**.
   - Marque os **Dias da Semana** e **Horários** desejados.
   - Defina **Manter backups (dias)**.
4. Clique em **`Iniciar (F3)`** para ativar o agendamento automático.
5. Recomendado: clique em **`Fazer Backup Agora`** para validar a geração local e o envio para `/BackupSyndPonto/<CNPJ>/` no Dropbox.

---

## 5. Arquivos Gerados em Tempo de Execução

| Caminho | Finalidade |
| :--- | :--- |
| `BKP\BKPAGENDA.INI` | Configurações do backup, dias, horários e eventuais credenciais protegidas via **Windows DPAPI + ACL restrita**. |
| `BKP\BKPAUTOMATICO.INI` | Data do último backup, último envio ao Dropbox, sequencial e flags (`BACKUP_DROPBOX_DESATIVADO`, `BACKUP_DROPBOX_FORCADO`). |
| `BKP\Message\backup-imediato.syn` | Marcador interno de disparo manual. |
| `historico_autobkp\*.log` | Logs individuais (um arquivo por movimentação: inicialização, backup, corrupção, restauração, serviço, SMTP, etc.). |
| `AutoBkp\` | Pasta legada de compatibilidade (se presente). |

---

## 6. Segurança e Credenciais

- **Zero segredos versionados:** o arquivo `uSecretsLocal.inc` é mantido fora do Git (`.gitignore`).
- **Atualização de credenciais no build:** use o script local `embed_secrets.py` (nunca compartilhe senhas ou tokens em texto aberto):
  ```powershell
  cd "C:\Users\wilqu\Documents\SYNDATA APPS\SyndPontoUtils_Delphi"
  python embed_secrets.py
  ```
  - O script aplica mascaramento XOR com chave aleatória de 16 bytes e quebra arrays em 16 bytes/linha (compatível com o limite de 1023 caracteres por linha do Delphi).
  - Para o Dropbox, utilize sempre **`App Key` + `App Secret` + `Refresh Token`** (o script pode abrir o navegador e trocar o `code` automaticamente).
- **Linha de comando limpa:** credenciais Firebird são passadas ao `gbak`, `gfix` e `isql` exclusivamente via variáveis de ambiente (`ISC_USER` / `ISC_PASSWORD`).
- **Proteção contra Zip Slip:** a restauração valida todos os caminhos internos do `.zip` antes de extrair.
- **Aviso:** mascaramento XOR embutido no `.exe` dificulta leitura trivial (`strings`), mas não impede engenharia reversa técnica por quem possuir o executável.

---

## 7. Como Recompilar (Delphi 13 Community Edition)

1. Abra `SyndPontoUtils.dproj` no **Delphi 13**.
2. Pressione **`Ctrl+Alt+F11`** para abrir o painel **`Projects`**.
3. Expanda **`SyndPontoUtils.exe` → `Target Platforms`**:
   - Duplo clique em **`Windows 32-bit`** → **`Shift+F9`** → gera **`dist\AutoBackup_32bits.exe`** (versão única oficial).
4. Mantenha todos os arquivos `.pas` / `.dpr` / `.inc` salvos em **UTF-8 com BOM** (`EF BB BF`) para preservar corretamente a acentuação.

---

## 8. Principais Arquivos do Projeto

| Arquivo | Responsabilidade |
| :--- | :--- |
| `SyndPontoUtils.dpr` / `.dproj` | Ponto de entrada (`--background` vs GUI) e configuração Win32/Win64. |
| `uMainForm.pas` | Interface VCL (`Backup e Serviço` e `Restauração`), `TUiButton`, `TCardPanel` e `TStyledDialogHelper`. |
| `uLoginForm.pas` | Diálogo estilizado da Senha do Dia. |
| `uBackupEngine.pas` | Pipeline de backup, `gfix`, `gbak`, validação real e restauração. |
| `uDropbox.pas` | Upload em *chunks* de 4 MB, renovação OAuth2 e rotação dos 3 backups mais recentes por CNPJ. |
| `uConfig.pas` | Leitura/gravação de `BKPAGENDA.INI`, `BKPAUTOMATICO.INI` e ACL restrita. |
| `uSecrets.pas` / `uSecretsLocal.inc` | Carregamento de credenciais (DPAPI → embutidas → `.env`). |
| `uWindowsService.pas` | Serviço Windows nativo (`Winapi.WinSvc`, `--service`), instalação/remoção e loop de agendamento. |
| `uTaskScheduler.pas` / `uBackgroundJob.pas` | Limpeza de tarefas legadas do Agendador e execução headless (`RunBackgroundJob`). |
| `uProcessRunner.pas` | Execução segura de subprocessos com *timeout* e saída limitada (64 KB). |
| `uDpapi.pas` / `uMutex.pas` / `uLogger.pas` | Criptografia Windows DPAPI, trava de instância única e logs. |
| `uUpdater.pas` | Auto-atualização privada via Dropbox (`/BackupSyndPonto/_Atualizacao/`) com validação SHA-256 e troca segura do `.exe` + reinício do serviço. |
| `publish_update.py` | Utilitário local para arquivar a versão anterior em `/BackupSyndPonto/_Atualizacao/Historico/AutoBackup_v<versao>.zip`, gerar `version.json` (com SHA-256) e publicar Win32/Win64 no Dropbox. |
| `embed_secrets.py` | Utilitário local para gerar `uSecretsLocal.inc` (Firebird + Dropbox OAuth2). |

---

## 9. Publicação de Atualizações e Histórico no Dropbox

Ao publicar uma nova versão com `publish_update.py`:

```powershell
cd "C:\Users\wilqu\Documents\SYNDATA APPS\SyndPontoUtils_Delphi"
python publish_update.py --notes "Descrição das melhorias"
```

1. **Backup automático da versão anterior:** antes de sobrescrever `/BackupSyndPonto/_Atualizacao/`, o script baixa o `version.json` e os executáveis da versão atualmente publicada, compacta tudo em ZIP (validado com `testzip()`) e salva em:
   ```text
   /BackupSyndPonto/_Atualizacao/Historico/AutoBackup_v<versao_anterior>.zip
   ```
2. **Publicação segura:** envia `AutoBackup_32bits.exe` (versão única oficial) e, por último, `version.json` (com SHA-256).
3. **Flags úteis:**
   - `--archive-only`: apenas arquiva em ZIP a versão atualmente publicada no Dropbox (sem enviar nova versão).
   - `--no-archive`: publica sem arquivar a versão anterior.
   - `--dry-run`: apenas gera `dist\version.json` localmente.

> A subpasta `Historico/` não interfere no atualizador dos clientes (`uUpdater.pas`), que lê somente `version.json` e os `.exe` diretamente em `/BackupSyndPonto/_Atualizacao/`.
