unit uLogger;

{
  Log diário no padrão Syndata: Historico\Synd_Backup_ddMMyy.log
  - Thread-safe (TCriticalSection).
  - Rotação por tamanho (máx. 5 MB × 3 backups).
  - Sanitização automática de senhas e tokens.
}

interface

uses
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.SyncObjs,
  System.RegularExpressions;

const
  MAX_LOG_BYTES = 5 * 1024 * 1024; // 5 MB por arquivo
  MAX_LOG_BACKUPS = 3;

function GetAppDir: string;
function GetSystemRootDir: string;
function GetLogFilePath: string;
function SanitizeLogMessage(const AMsg: string): string;
procedure LogEvent(const AMsg: string; const ALevel: string = 'INFO');

implementation

var
  GLogLock: TCriticalSection;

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

function GetLogFilePath: string;
begin
  Result := TPath.Combine(
    TPath.Combine(GetSystemRootDir, 'Historico'),
    Format('Synd_Backup_%s.log', [FormatDateTime('ddmmyy', Date)])
  );
end;

function SanitizeLogMessage(const AMsg: string): string;
begin
  Result := AMsg;
  Result := TRegEx.Replace(Result, '(-pass(?:word)?\s+)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(ISC_PASSWORD\s*=\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(remote_pass\s*[:=]\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(ACESSO\s*[:=]\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(refresh_token\s*[:=]\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(app_secret\s*[:=]\s*)(\S+)', '$1***', [roIgnoreCase]);
  Result := TRegEx.Replace(Result, '(Bearer\s+)([A-Za-z0-9._\-]+)', '$1***', [roIgnoreCase]);
end;

procedure RotateIfNeeded(const ALogPath: string);
var
  Info: TFileStream;
  Size: Int64;
  I: Integer;
  Src, Dst: string;
begin
  if not TFile.Exists(ALogPath) then
    Exit;

  try
    Info := TFileStream.Create(ALogPath, fmOpenRead or fmShareDenyNone);
    try
      Size := Info.Size;
    finally
      Info.Free;
    end;

    if Size < MAX_LOG_BYTES then
      Exit;

    for I := MAX_LOG_BACKUPS downto 1 do
    begin
      if I = 1 then
        Src := ALogPath
      else
        Src := ALogPath + '.' + IntToStr(I - 1);
      Dst := ALogPath + '.' + IntToStr(I);

      if TFile.Exists(Dst) then
        TFile.Delete(Dst);
      if TFile.Exists(Src) then
        TFile.Move(Src, Dst);
    end;
  except
  end;
end;

procedure LogEvent(const AMsg: string; const ALevel: string);
var
  LogPath, LogDir, Line: string;
  FS: TFileStream;
  Bytes: TBytes;
begin
  GLogLock.Acquire;
  try
    try
      LogPath := GetLogFilePath;
      LogDir := ExtractFileDir(LogPath);
      if (LogDir <> '') and not TDirectory.Exists(LogDir) then
        TDirectory.CreateDirectory(LogDir);

      RotateIfNeeded(LogPath);

      Line := Format('[%s] [%s] %s%s', [
        FormatDateTime('dd/mm/yyyy hh:nn:ss', Now),
        ALevel,
        SanitizeLogMessage(AMsg),
        sLineBreak
      ]);
      Bytes := TEncoding.UTF8.GetBytes(Line);

      if TFile.Exists(LogPath) then
        FS := TFileStream.Create(LogPath, fmOpenReadWrite or fmShareDenyNone)
      else
        FS := TFileStream.Create(LogPath, fmCreate or fmShareDenyNone);
      try
        FS.Seek(0, soEnd);
        if Length(Bytes) > 0 then
          FS.WriteBuffer(Bytes[0], Length(Bytes));
      finally
        FS.Free;
      end;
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
