# SyndPontoUtils_Delphi

Substituto em **Delphi 13 (Win64 / VCL)** do `SyndataUtils.exe`, focado exclusivamente no ecossistema **SyndPonto** (`BD\SYNDPONTO.FDB`).

## Funcionalidades

1. **Aba `Serviços` (somente os 4 serviços definidos):**
   - **Firebird 3.0** (`32`/`64 bits`, padrão `Firebird_SYNDATA`, porta `3041`) — detecta conflito de arquitetura 32/64 e atualiza `firebird.conf`.
   - **Serviço SyndPonto** (`WebServiceSyndPontoSRV.exe`, prefixo `SrvWebServiceSyndPonto`, porta `8383`).
   - **SyndPonto AFD/AEJ** (`PrjDDServicos.exe`, serviço `DDServicos`).
   - **Serviço de Backup** (Agendador de Tarefas do Windows com `--background`).
   - Cada linha possui LED de status, verificação TCP em tempo real (`netstat` + `tasklist`) e botões `Instalar`, `Desinstalar`, `Iniciar` e `Parar`.
   - As configurações de serviços ficam em `SyndPontoUtils.ini` (UTF-8). `Config.ini` é exibido apenas em modo **somente leitura**. `CUPOM.DLL` só é lido/sincronizado se for detectado como INI em texto plano (arquivos binários/criptografados nunca são sobrescritos).

2. **Aba `Manutenção de Banco`:**
   - Seleciona `BD\SYNDPONTO.FDB` por padrão (ou qualquer `.fdb`).
   - `Status (gstat)`, `Backup (.fbk)`, `Restore (.fbk)`, `Backup / Restore c/ Manutenção` (`gfix` + `gbak` com cópia de segurança prévia) e `Validar Backup (.zip/.fbk)`.
   - Opção `-VERBINT 100` para detalhamento do progresso.

3. **Aba `Backup / Agendamento`:**
   - Agenda automática no Windows Task Scheduler (`--background`), pasta de destino (`PASTABKP`), unidade `INTERNA`/`EXTERNA`, volume, retenção e `Backup Agora`.
   - Inclui logs `WARN` se `gfix` for ignorado, validação de `.fbk > 0 bytes` e validação estrutural do `.zip` (`TZipFile.IsValid` + `FileCount > 0`).

4. **Aba `Restauração`:**
   - Botão **Validar Arquivo** (executa restauração real de teste `gbak -c -Z` em pasta temporária `%TEMP%`).
   - Restauração protegida pela **Senha do Dia**.

5. **Aba `Envio Remoto`:**
   - SMTP com regra exclusiva `SSL (465)` / `TLS (587)` / sem criptografia `(25)` e validação para Gmail.

6. **Aba `Credenciais`:**
   - Usuário/senha do Firebird e credenciais opcionais do Dropbox salvas com **Windows DPAPI + ACL restrita** (SYSTEM + Administradores) em `BKP\BKPAGENDA.INI`. Zero senhas ou tokens embutidos no código-fonte.

> **Nota:** A aba `BD Compare` não foi incluída nesta versão conforme solicitado.

## Como Compilar (Delphi 13 Community Edition)

O recurso `AppResource.res` pode ser gerado via `build.bat` (usa `brcc32.exe`). Como o **Delphi 13 Community Edition** não permite compilação via linha de comando (`dcc64.exe`), gere o executável pela IDE:

1. Abra `SyndPontoUtils.dproj` no **Delphi 13**.
2. Em *Projects*, selecione **Win64** e **Release**.
3. Pressione **`Shift+F9`** (*Build*).
4. O executável será gerado em `.\dist\SyndPontoUtils.exe`.

## Primeiro Uso

1. Copie `.\dist\SyndPontoUtils.exe` para a pasta do SyndPonto (ex.: `C:\SyndPonto\`).
2. Execute como **Administrador** e informe a **Senha do Dia**.
3. Abra a aba **`Credenciais`**, informe `DB_USER` e `DB_PASS` do Firebird e clique em **Salvar Credenciais**.
4. Confira serviços e portas na aba **`Serviços`** e configure o agendamento na aba **`Backup / Agendamento`**.
