unit uBackgroundJob;

{
  Execução em segundo plano (chamada pelo Agendador de Tarefas com --background):
  - NÃO usa VCL nem exibe GUI.
  - NÃO pede Senha do Dia (passa direto).
  - Adquire Mutex nomeado do Windows para impedir execuções paralelas.
  - Lê BKP\BKPAGENDA.INI e atualiza BKP\BKPAUTOMATICO.INI.
  - Em caso de falha, envia log de erro por e-mail e tenta enviar log ao Dropbox (/SyndataUtils).
}

interface

procedure RunBackgroundJob;

implementation

uses
  System.SysUtils,
  System.IOUtils,
  uLogger,
  uMutex,
  uConfig,
  uSecrets,
  uBackupEngine,
  uRemoteSender,
  uDropbox;

procedure RunBackgroundJob;
var
  Prefix, DbUser, DbPass, Msg, AlertMsg, DbxMsg, LogPath: string;
  Lock: TSingleInstanceLock;
  Cfg: TAppConfig;
  State: TAutoState;
  Migrated, Corrupted: Boolean;
begin
  Prefix := GetInstancePrefix;
  Lock := TSingleInstanceLock.Create(Prefix);
  try
    if not Lock.Acquired then
    begin
      if Lock.ErrorCode = 'already_running' then
        LogEvent(Format('Execução ignorada: já existe um backup em andamento para "%s".', [Prefix]), 'WARN', 'BACKUP_IGNORADO')
      else
        LogEvent(Format('Não foi possível adquirir lock de instância única (%s) para "%s".', [Lock.ErrorCode, Prefix]), 'ERRO', 'BACKUP_LOCK_ERRO');
      Exit;
    end;

    if not TFile.Exists(GetConfigFilePath) then
    begin
      LogEvent('Erro: Arquivo BKP\BKPAGENDA.INI não encontrado. Configure pelo aplicativo primeiro.', 'ERRO', 'BACKUP_ERRO');
      Exit;
    end;

    Cfg := LoadAppConfig(Migrated);
    State := LoadAutoState;
    if State.BackupAutoDesativado then
    begin
      LogEvent('Execução automática ignorada: BACKUP_AUTO_DESATIVADO=S em BKPAUTOMATICO.INI.', 'INFO', 'BACKUP_DESATIVADO');
      Exit;
    end;

    if not GetDbCredentials(DbUser, DbPass) then
    begin
      LogEvent('Erro de segurança: credenciais do banco não configuradas (uSecrets / .env.developer).', 'ERRO', 'BACKUP_ERRO');
      Exit;
    end;

    if (Cfg.DestPath = '') or (Cfg.GbakPath = '') then
    begin
      LogEvent('Erro: Configurações incompletas em BKPAGENDA.INI (PASTABKP ou GBAK_PATH ausente).', 'ERRO', 'BACKUP_ERRO');
      Exit;
    end;

    LogEvent('Iniciando backup em segundo plano das pastas em: ' + GetDefaultSystemDir, 'INFO', 'BACKUP_INICIO');
    try
      Corrupted := False;
      if PerformBackupEx(Cfg, DbUser, DbPass, Msg, Corrupted) then
        LogEvent('Backup concluído: ' + Msg, 'SUCESSO', 'BACKUP_OK')
      else
      begin
        if not Corrupted then
          LogEvent('Falha ao realizar backup: ' + Msg, 'ERRO', 'BACKUP_ERRO');
        LogPath := GetLogFilePath;

        // Atualiza controle de envio de log de erro
        State := LoadAutoState;
        State.DataEnvioLogErro := FormatDateTime('dd/mm/yyyy hh:nn:ss', Now);
        SaveAutoState(State);

        // Para corrupção, PerformBackupEx já disparou SendCorruptionAlertEmail
        if (not Corrupted) and Cfg.RemoteEnabled and (Trim(Cfg.RemoteUser) <> '') and (Cfg.RemotePassPlain <> '') then
          SendAlertEmail(Cfg, Prefix, Msg, LogPath, AlertMsg);

        if ((not State.BackupDropboxDesativado) or State.BackupDropboxForcado) and TFile.Exists(LogPath) then
          UploadToDropbox(LogPath, Prefix, DROPBOX_FOLDER_LOGS, False, DbxMsg);
      end;
    except
      on E: Exception do
        LogEvent('Exceção inesperada durante backup: ' + E.Message, 'ERRO', 'BACKUP_EXCECAO');
    end;
  finally
    Lock.Free;
  end;
end;

end.
