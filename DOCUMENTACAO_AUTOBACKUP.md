# Documentação — AutoBackup (SyndPonto)

Aplicativo desktop em **Delphi 13 (VCL)** desenvolvido para realizar **backup automático e manual local**, **validação real de integridade**, **envio e alertas por E-mail (SMTP)** e **restauração segura** do banco e arquivos do sistema **SyndPonto**.

---

## 1. Visão Geral e Versão Oficial (v1.0.6)

A partir da **`v1.0.4`**, o projeto é distribuído exclusivamente na versão **32 bits** (compatível tanto com Windows 32 bits quanto Windows 64 bits). A partir da **`v1.0.6`**, toda a integração com Dropbox (envio de backup, logs e auto-atualizador) foi removida — o aplicativo opera **100% localmente + E-mail (SMTP)**.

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
- **Senha criptografada:** armazenada com **Windows DPAPI** (`PROTECT`) em `HistoricoAutoBKP\BKPAGENDA.INI`; em tempo de envio trafega apenas via variável de ambiente (`AUTOBKP_SMTP_PASS`), nunca em disco ou na linha de comando.
- **Cópia / Destino** e **Contato do suporte** (incluído automaticamente no e-mail de alerta quando houver corrupção).
- **Botões:** `Salvar Config. E-mail` e `Testar Envio SMTP`.

### 2.4 Pasta Unificada `HistoricoAutoBKP\` (`.INI` + `LOG\`)
- O próprio aplicativo cria automaticamente a pasta **`<Raiz>\HistoricoAutoBKP\`** com **permissões normais do Windows** (você pode abrir, consultar e gerenciar os arquivos sem bloqueio). **Nada é gravado em `Historico\`.**
- Nela ficam centralizados:
  - `BKPAGENDA.INI` e `BKPAUTOMATICO.INI` (arquivos de configuração e estado; senhas protegidas via DPAPI).
  - `Message\backup-imediato.syn` (sinalizador interno do serviço).
  - Subpasta **`LOG\`**: **um arquivo `.log` individual por movimentação** no formato `DD-MM-AAAA - HH-MM-SS_<SEQ>_<EVENTO>.log` *(dentro do arquivo: `DD/MM/AAAA - HH:MM:SS`)*, incluindo inicialização, acesso, início/conclusão/erro de backup, **backup corrompido**, restauração, serviço Windows, SMTP e validação.
- Botão **`Logs`** na aba `Backup e Serviço` abre a pasta `HistoricoAutoBKP\LOG\` diretamente no Explorer.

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
- Card destacado para o resultado do envio / alerta por **E-mail (SMTP)** (quando ativo).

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
   - **Se estiver corrompido:** descarta o `.zip` inválido, grava um log individual `*_BACKUP_CORROMPIDO.log` em `HistoricoAutoBKP\` e, se o SMTP estiver ativo, envia automaticamente um **alerta crítico por e-mail** orientando o cliente a entrar em contato com o suporte técnico da empresa.
6. **Retenção local:** remove backups antigos conforme `Manter backups (dias)`.
7. **Envio e alertas por E-mail (SMTP) (`uRemoteSender`):**
   - Quando ativado na aba `E-mail (SMTP)`, envia o backup sanitizado (omitindo binários `.dll`/`.exe`/scripts apenas do anexo de e-mail para evitar bloqueio `5.7.0`, mantendo o backup completo salvo localmente).
   - Em falhas ou detecção de corrupção, envia alerta automático com o log individual da pasta `HistoricoAutoBKP\`.
8. **Estado atualizado:** grava datas e sequencial em `HistoricoAutoBKP\BKPAUTOMATICO.INI`.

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
5. Recomendado: clique em **`Fazer Backup Agora`** para validar a geração local (e o envio por e-mail, se SMTP estiver configurado).

---

## 5. Arquivos Gerados em Tempo de Execução

| Caminho | Finalidade |
| :--- | :--- |
| `HistoricoAutoBKP\BKPAGENDA.INI` | Configurações do backup, dias, horários, serviço e SMTP (senha protegida via **Windows DPAPI**). |
| `HistoricoAutoBKP\BKPAUTOMATICO.INI` | Data do último backup, sequencial e flags. |
| `HistoricoAutoBKP\Message\backup-imediato.syn` | Marcador interno de disparo manual. |
| `HistoricoAutoBKP\LOG\*.log` | Logs individuais (um arquivo por movimentação em `DD-MM-AAAA - HH-MM-SS_<SEQ>_<EVENTO>.log`; nada é gravado em `Historico\`). |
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
| `uBackupEngine.pas` | Pipeline de backup, `gfix`, `gbak`, validação real e restauração com detalhamento. |
| `uRemoteSender.pas` | Envio SMTP nativo (sem OpenSSL), sanitização de anexos (`.dll`/`.exe`) e alerta de corrupção. |
| `uConfig.pas` | Leitura/gravação de `BKPAGENDA.INI`, `BKPAUTOMATICO.INI` e ACL restrita. |
| `uSecrets.pas` / `uSecretsLocal.inc` | Carregamento de credenciais do banco (DPAPI → embutidas → `.env`). |
| `uWindowsService.pas` | Serviço Windows nativo (`Winapi.WinSvc`, `--service`), instalação/remoção e loop de agendamento. |
| `uTaskScheduler.pas` / `uBackgroundJob.pas` | Limpeza de tarefas legadas do Agendador e execução headless (`RunBackgroundJob`). |
| `uProcessRunner.pas` | Execução segura de subprocessos com *timeout* e saída limitada (64 KB). |
| `uDpapi.pas` / `uMutex.pas` / `uLogger.pas` | Criptografia Windows DPAPI, trava de instância única e logs individuais em `historico_autobkp\`. |
| `embed_secrets.py` | Utilitário local para gerar `uSecretsLocal.inc` (credenciais embutidas). |
