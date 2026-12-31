unit uLogger;

{
  Sistema de logs individuais por movimentação na pasta HistoricoAutoBKP\LOG:
  - Cria automaticamente <Raiz>\HistoricoAutoBKP\LOG\.
  - Nada é gravado na pasta Historico\.
  - Arquivos .INI permanecem em <Raiz>\HistoricoAutoBKP\.
  - Cada movimentação gera seu próprio arquivo .log no formato DD-MM-AAAA - HH-MM-SS
    (dentro do arquivo: DD/MM/AAAA - HH:MM:SS).
  - Thread-safe (TCriticalSection).
  - Sanitização automática de senhas, tokens e credenciais.
}

interface

uses
  Winapi.Windows,
  Winapi.WinSock,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.SyncObjs,
  System.RegularExpressions;

const
  LOGS_FOLDER_NAME = 'HistoricoAutoBKP';
  LOGS_SUBFOLDER_NAME = 'LOG';

function GetAppDir: string;
function GetSystemRootDir: string;
function GetLogsDir: string;
function GetLogFilePath: string;
function SanitizeLogMessage(const AMsg: string): string;
procedure LogEvent(const AMsg: string; const ALevel: string = 'INFO'; const AAction: string = '');

implementation

var
  GLogLock: TCriticalSection;
  GLogSeq: Integer = 0;
  GLastLogPath: string = '';
  GCachedLocalIp: string = '';

function GetLocalIpAddress: string;
var
  WSAData: TWSAData;
  HostBuf: array[0..255] of AnsiChar;
  HostEnt: PHostEnt;
  Addr: PInAddr;
begin
  if GCachedLocalIp <> '' then
    Exit(GCachedLocalIp);

  Result := '127.0.0.1';
  try
    if WSAStartup($0202, WSAData) = 0 then
    try
      if gethostname(HostBuf, SizeOf(HostBuf)) = 0 then
      begin
        HostEnt := gethostbyname(HostBuf);
        if (HostEnt <> nil) and (HostEnt^.h_addr_list <> nil) and (HostEnt^.h_addr_list^ <> nil) then
        begin
          Addr := PInAddr(HostEnt^.h_addr_list^);
          Result := string(AnsiString(inet_ntoa(Addr^)));
        end;
      end;
    finally
      WSACleanup;
    end;
  except
    Result := '127.0.0.1';
  end;
  GCachedLocalIp := Result;
end;

function FormatLevelLabel(const ALevel: string): string;
var
  U: string;
begin
  U := UpperCase(Trim(ALevel));
  if U = 'SUCESSO' then Result := 'Sucesso'
  else if U = 'WARN' then Result := 'Aviso'
  else if U = 'ERRO' then Result := 'Erro'
  else if U = 'INFO' then Result := 'Info'
  else if U <> '' then Result := Copy(U, 1, 1) + LowerCase(Copy(U, 2, MaxInt))
  else Result := 'Info';
end;

function GetAppDir: string;
begin
  Result := ExcludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
end;

function GetSystemRootDir: string;
var
  AppDir, Leaf: string;
begin
  AppDir := GetAppDir;
  Leaf := LowerCase(ExtractFileName(AppDir));
  if (Leaf = 'autobkp') or (Leaf = 'bkp') or (Leaf = 'historicoautobkp') then
    Result := ExtractFileDir(AppDir)
  else
    Result := AppDir;
end;

function GetLogsDir: string;
begin
  Result := TPath.Combine(TPath.Combine(GetSystemRootDir, LOGS_FOLDER_NAME), LOGS_SUBFOLDER_NAME);
end;

function GetLogFilePath: string;
begin
  GLogLock.Acquire;
  try
    Result := GLastLogPath;
  finally
    GLogLock.Release;
  end;
end;

function SanitizeLogMessage(const AMsg: string): string;
begin
  Result := AMsg;
  Result := TRegEx.Replace(Result, '(-pass(?:word)?\s+)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(ISC_PASSWORD\s*=\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(AUTOBKP_SMTP_PASS\s*=\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(remote_pass\s*[:=]\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(smtp_pass\s*[:=]\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(ACESSO\s*[:=]\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(refresh_token\s*[:=]\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(app_secret\s*[:=]\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(Bearer\s+)([A-Za-z0-9._\-]+)', '$1***', [roIgnoreCase]);
end;

function NormalizeTag(const ARaw: string): string;
var
  S: string;
begin
  S := UpperCase(Trim(ARaw));
  S := S.Replace('Á', 'A').Replace('À', 'A').Replace('Ã', 'A').Replace('Â', 'A')
        .Replace('É', 'E').Replace('Ê', 'E').Replace('Í', 'I')
        .Replace('Ó', 'O').Replace('Ô', 'O').Replace('Õ', 'O')
        .Replace('Ú', 'U').Replace('Ç', 'C');
  S := TRegEx.Replace(S, '[^A-Z0-9]+', '_');
  S := Trim(S.Replace('__', '_'));
  while S.StartsWith('_') do
    Delete(S, 1, 1);
  while S.EndsWith('_') do
    Delete(S, Length(S), 1);
  if Length(S) > 32 then
    S := Copy(S, 1, 32);
  if S = '' then
    S := 'EVENTO';
  Result := S;
end;

function InferActionTag(const AMsg, ALevel, AAction: string): string;
var
  Lower: string;
begin
  if Trim(AAction) <> '' then
    Exit(NormalizeTag(AAction));

  Lower := LowerCase(AMsg);
  if Pos('corrompid', Lower) > 0 then Exit('BACKUP_CORROMPIDO');
  if Pos('backup', Lower) > 0 then
  begin
    if Pos('conclu', Lower) > 0 then Exit('BACKUP_OK');
    if Pos('inici', Lower) > 0 then Exit('BACKUP_INICIO');
    if (Pos('falh', Lower) > 0) or (Pos('erro', Lower) > 0) then Exit('BACKUP_ERRO');
    Exit('BACKUP');
  end;
  if Pos('restaura', Lower) > 0 then
  begin
    if Pos('conclu', Lower) > 0 then Exit('RESTAURACAO_OK');
    if Pos('inici', Lower) > 0 then Exit('RESTAURACAO_INICIO');
    if (Pos('falh', Lower) > 0) or (Pos('erro', Lower) > 0) then Exit('RESTAURACAO_ERRO');
    Exit('RESTAURACAO');
  end;
  if Pos('servi', Lower) > 0 then
  begin
    if Pos('inici', Lower) > 0 then Exit('SERVICO_INICIADO');
    if Pos('parad', Lower) > 0 then Exit('SERVICO_PARADO');
    if Pos('remov', Lower) > 0 then Exit('SERVICO_REMOVIDO');
    Exit('SERVICO');
  end;
  if Pos('smtp', Lower) > 0 then
  begin
    if Pos('teste', Lower) > 0 then Exit('SMTP_TESTE');
    if Pos('alerta', Lower) > 0 then Exit('SMTP_ALERTA');
    if Pos('erro', Lower) > 0 then Exit('SMTP_ERRO');
    Exit('SMTP');
  end;
  if Pos('dropbox', Lower) > 0 then
    Exit('DROPBOX');
  if Pos('atualiza', Lower) > 0 then
    Exit('ATUALIZACAO');
  if Pos('senha do dia', Lower) > 0 then
    Exit('ACESSO');
  if Pos('valida', Lower) > 0 then
    Exit('VALIDACAO');

  Result := NormalizeTag(ALevel);
end;

function GetExecModeLabel: string;
var
  I: Integer;
  Arg: string;
begin
  for I := 1 to ParamCount do
  begin
    Arg := LowerCase(ParamStr(I));
    if (Arg = '--service') or (Arg = '-service') or (Arg = '/service') then
      Exit('SERVICO_WINDOWS');
    if (Arg = '--background') or (Arg = '-background') or (Arg = '/background') then
      Exit('BACKGROUND');
  end;
  Result := 'INTERFACE_GUI';
end;

function BuildUniqueLogFilePath(const ALogsDir, ATag: string): string;
var
  Stamp: string;
  Suffix: Integer;
begin
  Inc(GLogSeq);
  // Windows não permite '/' ou ':' em nomes de arquivo; usa '-' no mesmo padrão DD-MM-AAAA - HH-MM-SS
  Stamp := FormatDateTime('dd-mm-yyyy" - "hh-nn-ss', Now);
  Result := TPath.Combine(ALogsDir, Format('%s_%.3d_%s.log', [Stamp, GLogSeq, ATag]));
  Suffix := 1;
  while TFile.Exists(Result) do
  begin
    Result := TPath.Combine(ALogsDir, Format('%s_%.3d_%d_%s.log', [Stamp, GLogSeq, Suffix, ATag]));
    Inc(Suffix);
  end;
end;

procedure LogEvent(const AMsg: string; const ALevel: string; const AAction: string);
var
  LogsDir, LogPath, Tag, SafeMsg, CleanMsg, Content: string;
  NowDt: TDateTime;
  Bytes: TBytes;
  FS: TFileStream;
begin
  GLogLock.Acquire;
  try
    try
      LogsDir := GetLogsDir;
      if not TDirectory.Exists(LogsDir) then
        TDirectory.CreateDirectory(LogsDir);

      NowDt := Now;
      Tag := InferActionTag(AMsg, ALevel, AAction);
      LogPath := BuildUniqueLogFilePath(LogsDir, Tag);
      SafeMsg := SanitizeLogMessage(AMsg);
      CleanMsg := Trim(SafeMsg.Replace(#13#10, ' | ').Replace(#10, ' | ').Replace(#13, ' | '));

      Content :=
        Format('AutoBackup: SyndPonto - %s%s', [FormatDateTime('dd/mm/yyyy', NowDt), sLineBreak]) +
        StringOfChar('=', 80) + sLineBreak +
        Format('%s |IP: %s |PID: %d |Usuário: %s |Modo: %s |Evento: %s >>> [%s] %s%s', [
          FormatDateTime('hh:nn:ss.zzz', NowDt),
          GetLocalIpAddress,
          GetCurrentProcessId,
          GetEnvironmentVariable('USERNAME'),
          GetExecModeLabel,
          Tag,
          FormatLevelLabel(ALevel),
          CleanMsg,
          sLineBreak
        ]);

      Bytes := TEncoding.UTF8.GetBytes(Content);
      FS := TFileStream.Create(LogPath, fmCreate or fmShareDenyWrite);
      try
        if Length(Bytes) > 0 then
          FS.WriteBuffer(Bytes[0], Length(Bytes));
      finally
        FS.Free;
      end;

      GLastLogPath := LogPath;
    except
    end;
  finally
    GLogLock.Release;
  end;
end;

initialization
  GLogLock := TCriticalSection.Create;

finalization
  FreeAndNil(GLogLock);

end.
