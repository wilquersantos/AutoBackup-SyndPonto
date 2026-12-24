unit uUpdater;

{
  Auto-atualizador privado via Dropbox (/BackupSyndPonto/_Atualizacao/):
    1. Lê version.json (versão mais recente, notas e SHA-256 dos executáveis Win32/Win64).
    2. Compara semanticamente com APP_VERSION.
    3. Baixa o executável compatível com a bitagem atual para %TEMP%.
    4. Valida SHA-256 (System.Hash — zero OpenSSL) quando informado no JSON.
    5. Gera script .bat temporário que para o serviço Windows (se estava rodando),
       aguarda a GUI fechar, substitui o .exe, reinicia o serviço e reabre o app.
}

interface

uses
  Winapi.Windows,
  Winapi.ShellAPI,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.JSON,
  System.Hash;

type
  TUpdateInfo = record
    Available: Boolean;
    LatestVersion: string;
    Notes: string;
    AssetName: string;
    ExpectedSha256: string;
  end;

function GetCurrentPlatformAssetName: string;
function CompareSemVer(const ACurrent, ALatest: string): Integer;

function CheckForUpdate(
  const ACurrentVersion: string;
  out AInfo: TUpdateInfo;
  out AError: string
): Boolean;

function DownloadAndVerifyUpdate(
  const AInfo: TUpdateInfo;
  out ALocalExePath: string;
  out AError: string
): Boolean;

function LaunchSelfUpdateScript(
  const ANewExePath: string;
  const AServiceName: string;
  ARelaunchGui: Boolean;
  out AError: string
): Boolean;

implementation

uses
  uLogger,
  uDropbox,
  uServiceManager,
  uWindowsService;

const
  UPDATE_MANIFEST_PATH = DROPBOX_FOLDER_UPDATES + '/version.json';
  MIN_VALID_EXE_BYTES  = 100 * 1024;

function GetCurrentPlatformAssetName: string;
begin
  {$IFDEF WIN64}
  Result := 'AutoBackup_64bits.exe';
  {$ELSE}
  Result := 'AutoBackup_32bits.exe';
  {$ENDIF}
end;

function ParseVersionParts(const AVer: string): TArray<Integer>;
var
  Clean: string;
  Tokens: TArray<string>;
  I, V: Integer;
begin
  Clean := Trim(AVer);
  if Clean.StartsWith('v', True) then
    Clean := Copy(Clean, 2, MaxInt);
  Tokens := Clean.Split(['.']);
  SetLength(Result, 4);
  for I := 0 to 3 do
  begin
    if (I < Length(Tokens)) and TryStrToInt(Trim(Tokens[I]), V) then
      Result[I] := V
    else
      Result[I] := 0;
  end;
end;

function CompareSemVer(const ACurrent, ALatest: string): Integer;
var
  A, B: TArray<Integer>;
  I: Integer;
begin
  A := ParseVersionParts(ACurrent);
  B := ParseVersionParts(ALatest);
  for I := 0 to 3 do
  begin
    if A[I] < B[I] then Exit(-1);
    if A[I] > B[I] then Exit(1);
  end;
  Result := 0;
end;

function GetJsonString(AObj: TJSONObject; const AKey: string; const ADefault: string = ''): string;
var
  Val: TJSONValue;
begin
  Result := ADefault;
  if AObj = nil then Exit;
  Val := AObj.Values[AKey];
  if (Val <> nil) and (not (Val is TJSONNull)) then
    Result := Trim(Val.Value);
end;

function GetFileSizeBytes(const APath: string): Int64;
var
  Attr: TWin32FileAttributeData;
begin
  Result := 0;
  if not GetFileAttributesExW(PChar(APath), GetFileExInfoStandard, @Attr) then
    Exit;
  Result := (Int64(Attr.nFileSizeHigh) shl 32) or Int64(Attr.nFileSizeLow);
end;

function CheckForUpdate(
  const ACurrentVersion: string;
  out AInfo: TUpdateInfo;
  out AError: string
): Boolean;
var
  JsonText: string;
  Json: TJSONObject;
  FileKey, HashKey: string;
begin
  Result := False;
  AError := '';
  AInfo.Available := False;
  AInfo.LatestVersion := '';
  AInfo.Notes := '';
  AInfo.AssetName := GetCurrentPlatformAssetName;
  AInfo.ExpectedSha256 := '';

  if not DownloadDropboxText(UPDATE_MANIFEST_PATH, JsonText, AError) then
    Exit;

  // Remove eventual BOM UTF-8
  if (Length(JsonText) > 0) and (JsonText[1] = #$FEFF) then
    Delete(JsonText, 1, 1);

  Json := TJSONObject.ParseJSONValue(Trim(JsonText)) as TJSONObject;
  if Json = nil then
  begin
    AError := 'Manifesto version.json inválido no Dropbox.';
    Exit;
  end;
  try
    AInfo.LatestVersion := GetJsonString(Json, 'version');
    if AInfo.LatestVersion = '' then
    begin
      AError := 'Campo "version" ausente em version.json.';
      Exit;
    end;

    AInfo.Notes := GetJsonString(Json, 'notes');

    {$IFDEF WIN64}
    FileKey := 'file_64';
    HashKey := 'sha256_64';
    {$ELSE}
    FileKey := 'file_32';
    HashKey := 'sha256_32';
    {$ENDIF}

    AInfo.AssetName := GetJsonString(Json, FileKey, GetCurrentPlatformAssetName);
    AInfo.ExpectedSha256 := LowerCase(GetJsonString(Json, HashKey));
    AInfo.Available := CompareSemVer(ACurrentVersion, AInfo.LatestVersion) < 0;
    Result := True;
  finally
    Json.Free;
  end;
end;

procedure SafeDeleteFile(const APath: string);
begin
  if APath = '' then
    Exit;
  try
    if TFile.Exists(APath) then
      TFile.Delete(APath);
  except
  end;
end;

function IsValidAssetName(const AName: string): Boolean;
begin
  Result := (AName <> '') and
            (Pos('..', AName) = 0) and
            (Pos('/', AName) = 0) and
            (Pos('\', AName) = 0);
end;

function CheckSha256Match(const AFilePath, AExpectedHex: string): Boolean;
var
  ActualHash: string;
begin
  if Trim(AExpectedHex) = '' then
    Exit(True);
  ActualHash := LowerCase(THashSHA2.GetHashStringFromFile(AFilePath));
  Result := SameText(ActualHash, Trim(AExpectedHex));
end;

function DownloadAndVerifyUpdate(
  const AInfo: TUpdateInfo;
  out ALocalExePath: string;
  out AError: string
): Boolean;
var
  RemotePath: string;
begin
  Result := False;
  ALocalExePath := '';
  AError := '';

  if not IsValidAssetName(AInfo.AssetName) then
  begin
    AError := 'Nome do arquivo de atualização inválido.';
    Exit;
  end;

  RemotePath := DROPBOX_FOLDER_UPDATES + '/' + AInfo.AssetName;
  ALocalExePath := TPath.Combine(
    TPath.GetTempPath,
    Format('autobackup_upd_%s_%s', [StringReplace(AInfo.LatestVersion, '.', '_', [rfReplaceAll]), AInfo.AssetName])
  );

  if not DownloadFromDropbox(RemotePath, ALocalExePath, AError) then
    Exit;

  if (not TFile.Exists(ALocalExePath)) or (GetFileSizeBytes(ALocalExePath) < MIN_VALID_EXE_BYTES) then
  begin
    SafeDeleteFile(ALocalExePath);
    ALocalExePath := '';
    AError := 'O arquivo baixado está incompleto ou inválido.';
    Exit;
  end;

  if not CheckSha256Match(ALocalExePath, AInfo.ExpectedSha256) then
  begin
    SafeDeleteFile(ALocalExePath);
    ALocalExePath := '';
    AError := 'Falha na verificação de integridade (SHA-256 divergente). Atualização abortada.';
    LogEvent(AError, 'ERRO');
    Exit;
  end;

  LogEvent('Atualização v' + AInfo.LatestVersion + ' baixada e verificada.', 'INFO');
  Result := True;
end;

function LaunchSelfUpdateScript(
  const ANewExePath: string;
  const AServiceName: string;
  ARelaunchGui: Boolean;
  out AError: string
): Boolean;
var
  CurrentExe, BatPath, SvcName: string;
  WasRunning: Boolean;
  Script: TStringBuilder;
  RC: HINST;
begin
  Result := False;
  AError := '';

  if not TFile.Exists(ANewExePath) then
  begin
    AError := 'Executável de atualização não encontrado em %TEMP%.';
    Exit;
  end;

  CurrentExe := ParamStr(0);
  SvcName := Trim(AServiceName);
  if SvcName = '' then
    SvcName := LoadBackupServiceName;

  WasRunning := (QueryBackupServiceState(SvcName) = srsRunning);
  BatPath := TPath.Combine(TPath.GetTempPath, Format('autobackup_apply_%d.bat', [GetCurrentProcessId]));

  Script := TStringBuilder.Create;
  try
    Script.AppendLine('@echo off');
    Script.AppendLine('setlocal EnableExtensions');
    Script.AppendLine('timeout /t 2 /nobreak >nul');

    if WasRunning then
    begin
      Script.AppendLine(Format('sc stop "%s" >nul 2>&1', [SvcName]));
      Script.AppendLine('set /a SW=0');
      Script.AppendLine(':wait_svc');
      Script.AppendLine(Format('sc query "%s" | find "STOPPED" >nul 2>&1', [SvcName]));
      Script.AppendLine('if not errorlevel 1 goto svc_stopped');
      Script.AppendLine('set /a SW+=1');
      Script.AppendLine('if %SW% GEQ 20 goto svc_stopped');
      Script.AppendLine('timeout /t 1 /nobreak >nul');
      Script.AppendLine('goto wait_svc');
      Script.AppendLine(':svc_stopped');
    end;

    Script.AppendLine('set /a TR=0');
    Script.AppendLine(':copy_loop');
    Script.AppendLine(Format('copy /Y "%s" "%s" >nul 2>&1', [ANewExePath, CurrentExe]));
    Script.AppendLine('if not errorlevel 1 goto copied_ok');
    Script.AppendLine('set /a TR+=1');
    Script.AppendLine('if %TR% GEQ 15 goto copy_done');
    Script.AppendLine('timeout /t 1 /nobreak >nul');
    Script.AppendLine('goto copy_loop');
    Script.AppendLine(':copied_ok');
    Script.AppendLine(Format('del /F /Q "%s" >nul 2>&1', [ANewExePath]));
    Script.AppendLine(':copy_done');

    if WasRunning then
      Script.AppendLine(Format('sc start "%s" >nul 2>&1', [SvcName]));

    if ARelaunchGui then
      Script.AppendLine(Format('start "" "%s"', [CurrentExe]));

    Script.AppendLine('(goto) 2>nul & del "%~f0"');

    TFile.WriteAllText(BatPath, Script.ToString, TEncoding.ANSI);
  finally
    Script.Free;
  end;

  LogEvent(Format('Iniciando aplicação da atualização (serviço em execução antes: %s).', [BoolToStr(WasRunning, True)]), 'INFO');
  RC := ShellExecuteW(0, 'open', 'cmd.exe', PWideChar('/c "' + BatPath + '"'), nil, SW_HIDE);
  if RC <= 32 then
  begin
    AError := Format('Não foi possível iniciar o atualizador (código %d).', [NativeInt(RC)]);
    Exit;
  end;
  Result := True;
end;

end.
