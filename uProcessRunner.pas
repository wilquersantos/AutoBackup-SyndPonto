unit uProcessRunner;

{
  Execução segura de subprocessos no Windows (gbak, gfix, schtasks, icacls):
  - Redireciona stdout/stderr para arquivos temporários em disco (zero acúmulo de RAM).
  - Lê no máximo os últimos 64 KB da saída para diagnóstico.
  - Aplica timeout com encerramento forçado (TerminateProcess).
  - Injeta variáveis de ambiente Unicode (ISC_USER / ISC_PASSWORD), sem senha na CLI.
  - Decodifica saída OEM (CP850 no Windows PT-BR) sem UnicodeDecodeError.
}

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.Generics.Collections;

const
  MAX_SUBPROCESS_OUTPUT_BYTES = 64 * 1024;

function RunProcessBounded(
  const ACommandLine: string;
  const AExtraEnv: TArray<TPair<string, string>>;
  ATimeoutMs: DWORD;
  out AStdoutTail: string;
  out AStderrTail: string;
  out ATimedOut: Boolean;
  AUseOemEncoding: Boolean = False;
  const AWorkDir: string = ''
): DWORD;

function BuildFirebirdEnv(
  const ADbUser, ADbPass: string;
  const AFbTempDir: string = '';
  const AFbLockDir: string = ''
): TArray<TPair<string, string>>;

implementation

function CreateTempOutputFile(out AFileName: string; out AHandle: THandle): Boolean;
var
  TempDir, TempFile: array[0..MAX_PATH] of WideChar;
  SA: TSecurityAttributes;
begin
  Result := False;
  AFileName := '';
  AHandle := INVALID_HANDLE_VALUE;

  if GetTempPathW(MAX_PATH, TempDir) = 0 then
    Exit;
  if GetTempFileNameW(TempDir, 'abk', 0, TempFile) = 0 then
    Exit;

  AFileName := TempFile;
  FillChar(SA, SizeOf(SA), 0);
  SA.nLength := SizeOf(SA);
  SA.bInheritHandle := True;
  SA.lpSecurityDescriptor := nil;

  AHandle := CreateFileW(
    PChar(AFileName),
    GENERIC_READ or GENERIC_WRITE,
    FILE_SHARE_READ or FILE_SHARE_WRITE,
    @SA,
    CREATE_ALWAYS,
    FILE_ATTRIBUTE_TEMPORARY,
    0
  );
  if AHandle = INVALID_HANDLE_VALUE then
  begin
    TFile.Delete(AFileName);
    AFileName := '';
    Exit;
  end;
  Result := True;
end;

function ReadTailFromFile(const AFileName: string; AUseOemEncoding: Boolean): string;
var
  FS: TFileStream;
  ToRead: Int64;
  Bytes: TBytes;
  Enc: TEncoding;
begin
  Result := '';
  if (AFileName = '') or not TFile.Exists(AFileName) then
    Exit;

  try
    FS := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
    try
      if FS.Size = 0 then
        Exit;
      if FS.Size > MAX_SUBPROCESS_OUTPUT_BYTES then
      begin
        FS.Seek(-MAX_SUBPROCESS_OUTPUT_BYTES, soEnd);
        ToRead := MAX_SUBPROCESS_OUTPUT_BYTES;
      end
      else
        ToRead := FS.Size;

      SetLength(Bytes, ToRead);
      FS.ReadBuffer(Bytes[0], ToRead);
    finally
      FS.Free;
    end;

    if AUseOemEncoding then
    begin
      Enc := TEncoding.GetEncoding(GetOEMCP);
      try
        Result := Enc.GetString(Bytes);
      finally
        Enc.Free;
      end;
    end
    else
      Result := TEncoding.UTF8.GetString(Bytes);
  except
    Result := '';
  end;
end;

function BuildUnicodeEnvBlock(const AExtraEnv: TArray<TPair<string, string>>): string;
var
  EnvList: TStringList;
  RawEnv, P: PWideChar;
  Entry, KeyName: string;
  I, EqPos: Integer;
  Pair: TPair<string, string>;
begin
  EnvList := TStringList.Create;
  try
    EnvList.CaseSensitive := False;
    EnvList.Sorted := False;

    RawEnv := GetEnvironmentStringsW;
    if RawEnv <> nil then
    try
      P := RawEnv;
      while P^ <> #0 do
      begin
        Entry := P;
        EqPos := Pos('=', Entry);
        if EqPos > 1 then
        begin
          KeyName := Copy(Entry, 1, EqPos - 1);
          EnvList.Values[KeyName] := Copy(Entry, EqPos + 1, MaxInt);
        end;
        Inc(P, Length(Entry) + 1);
      end;
    finally
      FreeEnvironmentStringsW(RawEnv);
    end;

    for Pair in AExtraEnv do
      EnvList.Values[Pair.Key] := Pair.Value;

    // Windows exige o bloco de ambiente ordenado; ordena somente após todas as alterações
    EnvList.Sort;

    Result := '';
    for I := 0 to EnvList.Count - 1 do
      Result := Result + EnvList[I] + #0;
    Result := Result + #0;
  finally
    EnvList.Free;
  end;
end;

function BuildFirebirdEnv(
  const ADbUser, ADbPass: string;
  const AFbTempDir: string;
  const AFbLockDir: string
): TArray<TPair<string, string>>;
var
  Count: Integer;
begin
  Count := 2;
  if Trim(AFbTempDir) <> '' then
    Inc(Count);
  if Trim(AFbLockDir) <> '' then
    Inc(Count);

  SetLength(Result, Count);
  Result[0] := TPair<string, string>.Create('ISC_USER', ADbUser);
  Result[1] := TPair<string, string>.Create('ISC_PASSWORD', ADbPass);
  Count := 2;
  if Trim(AFbTempDir) <> '' then
  begin
    Result[Count] := TPair<string, string>.Create('FIREBIRD_TMP', ExcludeTrailingPathDelimiter(Trim(AFbTempDir)));
    Inc(Count);
  end;
  if Trim(AFbLockDir) <> '' then
    Result[Count] := TPair<string, string>.Create('FIREBIRD_LOCK', ExcludeTrailingPathDelimiter(Trim(AFbLockDir)));
end;

procedure KillProcessTree(APid: DWORD);
var
  CmdCopy: string;
  SI: TStartupInfoW;
  PI: TProcessInformation;
begin
  if APid = 0 then
    Exit;
  try
    FillChar(SI, SizeOf(SI), 0);
    SI.cb := SizeOf(SI);
    SI.dwFlags := STARTF_USESHOWWINDOW;
    SI.wShowWindow := SW_HIDE;
    FillChar(PI, SizeOf(PI), 0);
    CmdCopy := Format('taskkill.exe /F /T /PID %d', [APid]);
    UniqueString(CmdCopy);
    if CreateProcessW(nil, PChar(CmdCopy), nil, nil, False, CREATE_NO_WINDOW, nil, nil, SI, PI) then
    begin
      WaitForSingleObject(PI.hProcess, 5000);
      CloseHandle(PI.hThread);
      CloseHandle(PI.hProcess);
    end;
  except
  end;
end;

function CreateInheritableNulInput(out AHandle: THandle): Boolean;
var
  SA: TSecurityAttributes;
begin
  FillChar(SA, SizeOf(SA), 0);
  SA.nLength := SizeOf(SA);
  SA.bInheritHandle := True;
  SA.lpSecurityDescriptor := nil;
  AHandle := CreateFileW(
    'NUL',
    GENERIC_READ,
    FILE_SHARE_READ or FILE_SHARE_WRITE,
    @SA,
    OPEN_EXISTING,
    0,
    0
  );
  Result := (AHandle <> INVALID_HANDLE_VALUE);
end;

function RunProcessBounded(
  const ACommandLine: string;
  const AExtraEnv: TArray<TPair<string, string>>;
  ATimeoutMs: DWORD;
  out AStdoutTail: string;
  out AStderrTail: string;
  out ATimedOut: Boolean;
  AUseOemEncoding: Boolean;
  const AWorkDir: string
): DWORD;
var
  OutFile, ErrFile, CmdCopy, EnvBlock: string;
  OutHandle, ErrHandle, InHandle: THandle;
  SI: TStartupInfoW;
  PI: TProcessInformation;
  WaitRes, CreationFlags: DWORD;
  EnvPtr: Pointer;
  WorkDirPtr: PWideChar;
begin
  Result := High(DWORD);
  AStdoutTail := '';
  AStderrTail := '';
  ATimedOut := False;
  OutFile := '';
  ErrFile := '';
  OutHandle := INVALID_HANDLE_VALUE;
  ErrHandle := INVALID_HANDLE_VALUE;
  InHandle := INVALID_HANDLE_VALUE;

  try
    if not CreateTempOutputFile(OutFile, OutHandle) then
    begin
      AStderrTail := 'Falha ao criar arquivo temporário para stdout.';
      Exit;
    end;
    if not CreateTempOutputFile(ErrFile, ErrHandle) then
    begin
      AStderrTail := 'Falha ao criar arquivo temporário para stderr.';
      Exit;
    end;
    // Redireciona stdin para NUL para evitar que gbak/gfix/isql travem esperando entrada em console oculto
    if not CreateInheritableNulInput(InHandle) then
      InHandle := GetStdHandle(STD_INPUT_HANDLE);

    FillChar(SI, SizeOf(SI), 0);
    SI.cb := SizeOf(SI);
    SI.dwFlags := STARTF_USESHOWWINDOW or STARTF_USESTDHANDLES;
    SI.wShowWindow := SW_HIDE;
    SI.hStdOutput := OutHandle;
    SI.hStdError := ErrHandle;
    SI.hStdInput := InHandle;

    FillChar(PI, SizeOf(PI), 0);

    CmdCopy := ACommandLine;
    UniqueString(CmdCopy);

    CreationFlags := CREATE_NO_WINDOW;
    EnvPtr := nil;
    if Length(AExtraEnv) > 0 then
    begin
      EnvBlock := BuildUnicodeEnvBlock(AExtraEnv);
      EnvPtr := PChar(EnvBlock);
      CreationFlags := CreationFlags or CREATE_UNICODE_ENVIRONMENT;
    end;

    WorkDirPtr := nil;
    if (Trim(AWorkDir) <> '') and TDirectory.Exists(Trim(AWorkDir)) then
      WorkDirPtr := PWideChar(Trim(AWorkDir));

    if not CreateProcessW(
      nil,
      PChar(CmdCopy),
      nil,
      nil,
      True,
      CreationFlags,
      EnvPtr,
      WorkDirPtr,
      SI,
      PI
    ) then
    begin
      AStderrTail := SysErrorMessage(GetLastError);
      Exit;
    end;

    // Fecha cópias dos handles no processo pai
    CloseHandle(OutHandle);
    OutHandle := INVALID_HANDLE_VALUE;
    CloseHandle(ErrHandle);
    ErrHandle := INVALID_HANDLE_VALUE;
    if (InHandle <> INVALID_HANDLE_VALUE) and (InHandle <> GetStdHandle(STD_INPUT_HANDLE)) then
    begin
      CloseHandle(InHandle);
      InHandle := INVALID_HANDLE_VALUE;
    end;

    try
      WaitRes := WaitForSingleObject(PI.hProcess, ATimeoutMs);
      if WaitRes = WAIT_TIMEOUT then
      begin
        ATimedOut := True;
        KillProcessTree(PI.dwProcessId);
        TerminateProcess(PI.hProcess, 1);
        WaitForSingleObject(PI.hProcess, 5000);
        Result := High(DWORD);
      end
      else
      begin
        GetExitCodeProcess(PI.hProcess, Result);
      end;
    finally
      CloseHandle(PI.hThread);
      CloseHandle(PI.hProcess);
    end;

    AStdoutTail := ReadTailFromFile(OutFile, AUseOemEncoding);
    AStderrTail := ReadTailFromFile(ErrFile, AUseOemEncoding);
  finally
    if OutHandle <> INVALID_HANDLE_VALUE then
      CloseHandle(OutHandle);
    if ErrHandle <> INVALID_HANDLE_VALUE then
      CloseHandle(ErrHandle);
    if (InHandle <> INVALID_HANDLE_VALUE) and (InHandle <> GetStdHandle(STD_INPUT_HANDLE)) then
      CloseHandle(InHandle);
    if (OutFile <> '') and TFile.Exists(OutFile) then
      TFile.Delete(OutFile);
    if (ErrFile <> '') and TFile.Exists(ErrFile) then
      TFile.Delete(ErrFile);
  end;
end;

end.
