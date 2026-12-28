unit uLogger;

{
  Sistema de logs individuais por movimentação na pasta historico_autobkp:
  - Cria automaticamente <Raiz>\historico_autobkp\.
  - Cada movimentação gera seu próprio arquivo .log com data/hora, milissegundos,
    sequencial e tipo do evento (não concentra tudo em um único arquivo).
  - Thread-safe (TCriticalSection).
  - Sanitização automática de senhas, tokens e credenciais.
}

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.SyncObjs,
  System.RegularExpressions;

const
  LOGS_FOLDER_NAME = 'historico_autobkp';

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
  if (Leaf = 'autobkp') or (Leaf = 'bkp') then
    Result := ExtractFileDir(AppDir)
  else
    Result := AppDir;
end;

function GetLogsDir: string;
begin
  Result := TPath.Combine(GetSystemRootDir, LOGS_FOLDER_NAME);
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
  Stamp := FormatDateTime('yyyy-mm-dd_hh-nn-ss-zzz', Now);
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
  LogsDir, LogPath, Tag, SafeMsg, Content: string;
  Bytes: TBytes;
  FS: TFileStream;
begin
  GLogLock.Acquire;
  try
    try
      LogsDir := GetLogsDir;
      if not TDirectory.Exists(LogsDir) then
        TDirectory.CreateDirectory(LogsDir);

      Tag := InferActionTag(AMsg, ALevel, AAction);
      LogPath := BuildUniqueLogFilePath(LogsDir, Tag);
      SafeMsg := SanitizeLogMessage(AMsg);

      Content :=
        '============================================================' + sLineBreak +
        'REGISTRO DE MOVIMENTACAO - AUTOBACKUP SYNDPONTO' + sLineBreak +
        '============================================================' + sLineBreak +
        Format('DATA/HORA : %s%s', [FormatDateTime('dd/mm/yyyy hh:nn:ss.zzz', Now), sLineBreak]) +
        Format('EVENTO    : %s%s', [Tag, sLineBreak]) +
        Format('NIVEL     : %s%s', [UpperCase(Trim(ALevel)), sLineBreak]) +
        Format('MODO      : %s%s', [GetExecModeLabel, sLineBreak]) +
        Format('PID       : %d%s', [GetCurrentProcessId, sLineBreak]) +
        Format('USUARIO   : %s%s', [GetEnvironmentVariable('USERNAME'), sLineBreak]) +
        Format('MAQUINA   : %s%s', [GetEnvironmentVariable('COMPUTERNAME'), sLineBreak]) +
        '------------------------------------------------------------' + sLineBreak +
        'MENSAGEM:' + sLineBreak +
        SafeMsg + sLineBreak +
        '============================================================' + sLineBreak;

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
