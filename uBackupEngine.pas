unit uBackupEngine;

{
  Pipeline de backup, restauração e validação de integridade adaptado ao SyndPonto
  (BD\SYNDPONTO.FDB e demais bancos .fdb presentes em BD\ / ServidorNotaFiscal\BD\):
    1. Checagem de espaço em disco + Coleta de Lixo se necessário.
    2. Montagem/conexão da unidade externa (se UNIDADE_BKP = 'EXTERNA').
    3. Firebird 3.0:
       - Garante serviço Firebird ativo (se instalado e parado).
       - Cópia prévia dos .fdb (não trava produção) -> gfix -v -full -> gbak -backup -g -Z.
       - Credenciais via ISC_USER / ISC_PASSWORD (sem -pass na CLI), timeout e saída limitada (64 KB).
       - Registra aviso (WARN) sempre que o gfix for ignorado (ausente, timeout ou lock).
       - Confirma que o .fbk foi gerado e possui tamanho > 0 bytes.
    4. Pastas opcionais: Relatorio\, RelatorioPersonalizado\, CTeMDFe\database\, Debug\*.log, Historico\, LogPdv\.
    5. Compactação em .syn -> renomeia para <Nome>_<data>_BKP<seq>.zip -> valida ZIP (IsValid + FileCount > 0).
    6. Atualiza BKP\BKPAUTOMATICO.INI, retenção local e SMTP (quando configurado).
    7. Exporta ValidateBackupArchive para teste real de restauração (gbak -c -Z em %TEMP%).
}

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.StrUtils,
  System.Classes,
  System.IOUtils,
  System.Zip,
  System.RegularExpressions,
  Data.DB,
  FireDAC.Stan.Intf,
  FireDAC.Stan.Option,
  FireDAC.Stan.Error,
  FireDAC.Stan.Def,
  FireDAC.Stan.Pool,
  FireDAC.Stan.Async,
  FireDAC.Phys,
  FireDAC.Phys.FB,
  FireDAC.Phys.FBDef,
  FireDAC.DApt,
  FireDAC.Comp.Client,
  uConfig;

type
  TRestoreItem = record
    RelPath: string;
    FolderGroup: string;
    SizeBytes: Int64;
    IsDatabase: Boolean;
  end;

  TRestoreReport = record
    SourceFile: string;
    TargetRoot: string;
    RestoredDbs: Integer;
    RestoredFiles: Integer;
    TotalBytes: Int64;
    Items: TArray<TRestoreItem>;
  end;

const
  GFIX_TIMEOUT_MS = 10 * 60 * 1000;          // 10 minutos
  GBAK_TIMEOUT_MS = 30 * 60 * 1000;          // 30 minutos para backup
  GBAK_VALIDATE_TIMEOUT_MS = 5 * 60 * 1000;  // 5 minutos para teste de restauração
  GBAK_RESTORE_TIMEOUT_MS = 15 * 60 * 1000;  // 15 minutos para restauração
  GFIX_SHUTDOWN_TIMEOUT_MS = 45 * 1000;      // 45 segundos para shutdown/online

function PerformBackup(
  const ACfg: TAppConfig;
  const ADbUser, ADbPass: string;
  out AMsg: string
): Boolean;

function PerformBackupEx(
  const ACfg: TAppConfig;
  const ADbUser, ADbPass: string;
  out AMsg: string;
  out ACorrupted: Boolean
): Boolean;

function PerformRestore(
  const ASrcPath, ARootDir, AGbakPath, ADbUser, ADbPass: string;
  out AMsg: string
): Boolean;

function PerformRestoreEx(
  const ASrcPath, ARootDir, AGbakPath, ADbUser, ADbPass: string;
  out AReport: TRestoreReport;
  out AMsg: string
): Boolean;

function ValidateBackupArchive(
  const ASrcPath, AGbakPath, ADbUser, ADbPass: string;
  out AMsg: string
): Boolean;

function ValidateBackupArchiveEx(
  const ASrcPath, AGbakPath, ADbUser, ADbPass: string;
  out AReport: TRestoreReport;
  out AMsg: string
): Boolean;

implementation

uses
  uLogger,
  uProcessRunner,
  uRemoteSender,
  uGarbageCollector,
  uVolumeHelper,
  uServiceManager;

const
  CORRUPTION_MARKERS: array[0..7] of string = (
    'database file appears corrupt',
    'wrong page type',
    'checksum error',
    'consistency check',
    'can''t continue after bugcheck',
    'is of wrong type',
    'not a data page',
    'error accessing blob'
  );

  OPTIONAL_BACKUP_DIRS: array[0..3] of string = (
    'RelatorioPersonalizado',
    'CTeMDFe\database',
    'Historico',
    'LogPdv'
  );

function GetFileSizeBytes(const APath: string): Int64;
var
  Attr: TWin32FileAttributeData;
begin
  Result := 0;
  if not GetFileAttributesExW(PChar(APath), GetFileExInfoStandard, @Attr) then
    Exit;
  Result := (Int64(Attr.nFileSizeHigh) shl 32) or Int64(Attr.nFileSizeLow);
end;

procedure SafeRemoveFile(const APath: string);
var
  TryIdx: Integer;
begin
  if APath = '' then
    Exit;
  for TryIdx := 1 to 3 do
  begin
    try
      if not TFile.Exists(APath) then
        Exit;
      TFile.Delete(APath);
      Exit;
    except
      on E: Exception do
      begin
        if TryIdx < 3 then
          Sleep(400)
        else
          LogEvent('Aviso: não foi possível remover temporário ' + APath + ': ' + E.Message, 'WARN');
      end;
    end;
  end;
end;

procedure SafeRemoveDir(const APath: string);
begin
  if APath = '' then
    Exit;
  try
    if TDirectory.Exists(APath) then
      TDirectory.Delete(APath, True);
  except
    on E: Exception do
      LogEvent('Aviso: não foi possível remover pasta temporária ' + APath + ': ' + E.Message, 'WARN');
  end;
end;

function GetGfixPath(const AGbakPath: string): string;
begin
  Result := TPath.Combine(ExtractFileDir(AGbakPath), 'gfix.exe');
end;

function HasGbakCorruptionSignal(const AOutput: string; out AMatched: string): Boolean;
var
  Lower, Marker: string;
begin
  Result := False;
  AMatched := '';
  Lower := LowerCase(AOutput);
  for Marker in CORRUPTION_MARKERS do
  begin
    if Pos(Marker, Lower) > 0 then
    begin
      AMatched := Marker;
      Exit(True);
    end;
  end;
end;

procedure EnsureFirebirdServiceRunning(const AGbakPath: string);
var
  SvcCfg: TServiceSettings;
  SvcName, InstSvc, OutText, ErrText: string;
  TimedOut: Boolean;
  State: TServiceRunState;
begin
  SvcCfg := LoadServiceSettings;
  SvcName := Trim(SvcCfg.FirebirdServiceName);
  if SvcName = '' then
    SvcName := DEFAULT_FB_SERVICE_NAME;

  State := QueryServiceState(SvcName);
  if (State = srsRunning) or (State = srsNotInstalled) then
    Exit;

  LogEvent(Format('Serviço Firebird "%s" parado — tentando iniciar...', [SvcName]), 'INFO');
  RunProcessBounded(Format('sc start "%s"', [SvcName]), nil, 15000, OutText, ErrText, TimedOut, True);
  InstSvc := TPath.Combine(ExtractFileDir(AGbakPath), 'instsvc.exe');
  if TFile.Exists(InstSvc) and (QueryServiceState(SvcName) <> srsRunning) then
    RunProcessBounded(Format('"%s" sta -n "%s"', [InstSvc, SvcName]), nil, 15000, OutText, ErrText, TimedOut, True);
end;

function IsPathSafeRelative(const ARawEntry: string; out ASafeRelPath: string): Boolean;
var
  Norm, Part: string;
  Parts: TArray<string>;
begin
  Result := False;
  ASafeRelPath := '';
  Norm := ARawEntry.Replace('\', '/');
  if (Norm = '') or Norm.EndsWith('/') then
    Exit;
  if Norm.StartsWith('/') or TRegEx.IsMatch(Norm, '^[A-Za-z]:') then
    Exit;

  Parts := Norm.Split(['/']);
  if Length(Parts) = 0 then
    Exit;

  for Part in Parts do
    if (Part = '') or (Part = '..') or (Part = '.') then
      Exit;

  ASafeRelPath := Norm.Replace('/', PathDelim);
  Result := True;
end;

function ResolveFirebirdDbTarget(const AGbakPath, ADbPath: string; out AUsingService: Boolean): string; forward;
function EnsureIsolatedLockDir(const ABaseTempDir: string): string; forward;

function IsDllMatchingCurrentProcess(const ADllPath: string): Boolean;
var
  FS: TFileStream;
  MzSig: Word;
  PeOffset: Cardinal;
  PeSig: Cardinal;
  Machine: Word;
begin
  Result := False;
  if not TFile.Exists(ADllPath) then
    Exit;
  try
    FS := TFileStream.Create(ADllPath, fmOpenRead or fmShareDenyNone);
    try
      if FS.Size < 64 then Exit;
      FS.ReadBuffer(MzSig, SizeOf(MzSig));
      if MzSig <> $5A4D then Exit;
      FS.Seek($3C, soBeginning);
      FS.ReadBuffer(PeOffset, SizeOf(PeOffset));
      if Int64(PeOffset) + 6 > FS.Size then Exit;
      FS.Seek(PeOffset, soBeginning);
      FS.ReadBuffer(PeSig, SizeOf(PeSig));
      if PeSig <> $00004550 then Exit;
      FS.ReadBuffer(Machine, SizeOf(Machine));
      {$IFDEF WIN64}
      Result := (Machine = $8664);
      {$ELSE}
      Result := (Machine = $014C);
      {$ENDIF}
    finally
      FS.Free;
    end;
  except
    Result := False;
  end;
end;

procedure QueryCompanyMetadata(
  const ADbPath, ADbUser, ADbPass, AGbakPath: string;
  out ADbLabel, ACnpj, AVersao, AInfoText: string
);
var
  DriverLink: TFDPhysFBDriverLink;
  Conn: TFDConnection;
  Qry: TFDQuery;
  DllPath, NomeFantasia: string;
  UseFireDac: Boolean;
begin
  ADbLabel := '';
  ACnpj := '';
  AVersao := '';
  AInfoText := '';
  NomeFantasia := '';
  DriverLink := nil;
  Conn := nil;
  Qry := nil;
  DllPath := TPath.Combine(ExtractFileDir(AGbakPath), 'fbclient.dll');
  UseFireDac := IsDllMatchingCurrentProcess(DllPath);

  if UseFireDac then
  try
    try
      DriverLink := TFDPhysFBDriverLink.Create(nil);
      DriverLink.VendorLib := DllPath;

      Conn := TFDConnection.Create(nil);
      Conn.LoginPrompt := False;
      Conn.Params.DriverID := 'FB';
      Conn.Params.Database := ADbPath;
      Conn.Params.UserName := ADbUser;
      Conn.Params.Password := ADbPass;
      Conn.Connected := True;

      Qry := TFDQuery.Create(nil);
      Qry.Connection := Conn;

      try
        Qry.SQL.Text := 'SELECT FIRST 1 NOME_FANTASIA, CNPJ FROM EMPRESA';
        Qry.Open;
        if not Qry.IsEmpty then
        begin
          NomeFantasia := Trim(Qry.FieldByName('NOME_FANTASIA').AsString);
          ACnpj := TRegEx.Replace(Trim(Qry.FieldByName('CNPJ').AsString), '[^\d]', '');
        end;
        Qry.Close;
      except
        try
          Qry.Close;
          Qry.SQL.Text := 'SELECT FIRST 1 * FROM CONFIG_LOJA';
          Qry.Open;
          if not Qry.IsEmpty then
          begin
            if Qry.FindField('NOME_FANTASIA') <> nil then
              NomeFantasia := Trim(Qry.FieldByName('NOME_FANTASIA').AsString);
            if Qry.FindField('CNPJ') <> nil then
              ACnpj := TRegEx.Replace(Trim(Qry.FieldByName('CNPJ').AsString), '[^\d]', '');
          end;
          Qry.Close;
        except
        end;
      end;

      try
        Qry.SQL.Text := 'SELECT FIRST 1 * FROM VERSAO_SISTEMA ORDER BY ID_VERSAO_SISTEMA DESC';
        try
          Qry.Open;
        except
          Qry.SQL.Text := 'SELECT FIRST 1 * FROM VERSAO_SISTEMA';
          Qry.Open;
        end;
        if not Qry.IsEmpty then
        begin
          if Qry.FindField('VERSAO_SISTEMA') <> nil then
            AVersao := Trim(Qry.FieldByName('VERSAO_SISTEMA').AsString)
          else if Qry.FindField('VERSAO') <> nil then
            AVersao := Trim(Qry.FieldByName('VERSAO').AsString);
        end;
        Qry.Close;
      except
      end;

      NomeFantasia := TRegEx.Replace(NomeFantasia, '[\\/*?:"<>|]', '');
      NomeFantasia := Trim(NomeFantasia).Replace(' ', '_');

      if (NomeFantasia <> '') and (ACnpj <> '') then
        ADbLabel := NomeFantasia + '_' + ACnpj
      else if NomeFantasia <> '' then
        ADbLabel := NomeFantasia
      else if ACnpj <> '' then
        ADbLabel := ACnpj;

      if (NomeFantasia <> '') or (ACnpj <> '') or (AVersao <> '') then
        AInfoText := Format(
          'SISTEMA=SyndPonto%sEMPRESA=%s%sCNPJ=%s%sVERSAO_SISTEMA=%s%sDATA_BACKUP=%s%s',
          [
            sLineBreak,
            NomeFantasia, sLineBreak,
            ACnpj, sLineBreak,
            AVersao, sLineBreak,
            FormatDateTime('dd/mm/yyyy hh:nn:ss', Now), sLineBreak
          ]
        );
    except
      on E: Exception do
        LogEvent('Aviso: não foi possível consultar metadados no banco: ' + E.Message, 'WARN');
    end;
  finally
    Qry.Free;
    if Conn <> nil then
    begin
      try
        if Conn.Connected then
          Conn.Connected := False;
      except
      end;
      Conn.Free;
    end;
    DriverLink.Free;
  end;

  // Fallback cross-bitness (32↔64 bits): consulta via isql.exe quando fbclient.dll falhar
  if ACnpj = '' then
  begin
    var IsqlPath := TPath.Combine(ExtractFileDir(AGbakPath), 'isql.exe');
    if TFile.Exists(IsqlPath) then
    begin
      var SqlFile := TPath.Combine(TPath.GetTempPath, Format('spu_meta_%d_%d.sql', [GetCurrentProcessId, GetTickCount]));
      try
        try
          TFile.WriteAllText(
            SqlFile,
            'SET HEADING OFF;' + sLineBreak +
            'SET LIST ON;' + sLineBreak +
            'SELECT FIRST 1 ''META_CNPJ='' || COALESCE(CNPJ, '''') FROM EMPRESA;' + sLineBreak +
            'SELECT FIRST 1 ''META_NOME='' || COALESCE(NOME_FANTASIA, '''') FROM EMPRESA;' + sLineBreak +
            'SELECT FIRST 1 ''META_VERSAO='' || COALESCE(VERSAO_SISTEMA, '''') FROM VERSAO_SISTEMA ORDER BY ID_VERSAO_SISTEMA DESC;' + sLineBreak +
            'EXIT;' + sLineBreak,
            TEncoding.ASCII
          );
          var OutTxt, ErrTxt, IsqlTarget, IsqlLock, FbDirLocal: string;
          var TimedOut, IsqlUsingSvc: Boolean;
          FbDirLocal := ExtractFileDir(AGbakPath);
          IsqlTarget := ResolveFirebirdDbTarget(AGbakPath, ADbPath, IsqlUsingSvc);
          IsqlLock := '';
          if not IsqlUsingSvc then
            IsqlLock := EnsureIsolatedLockDir(ExtractFileDir(SqlFile));
          try
            if RunProcessBounded(
                 Format('"%s" -q -i "%s" "%s"', [IsqlPath, SqlFile, IsqlTarget]),
                 BuildFirebirdEnv(ADbUser, ADbPass, ExtractFileDir(SqlFile), IsqlLock),
                 15000, OutTxt, ErrTxt, TimedOut, True, FbDirLocal
               ) = 0 then
          begin
            for var Line in OutTxt.Split([#13, #10]) do
            begin
              var CleanL := Trim(Line);
              var P := Pos('META_CNPJ=', CleanL);
              if P > 0 then
                ACnpj := TRegEx.Replace(Copy(CleanL, P + 10, MaxInt), '[^\d]', '')
              else
              begin
                P := Pos('META_NOME=', CleanL);
                if (P > 0) and (NomeFantasia = '') then
                begin
                  NomeFantasia := Trim(Copy(CleanL, P + 10, MaxInt));
                  NomeFantasia := TRegEx.Replace(NomeFantasia, '[\\/*?:"<>|]', '').Replace(' ', '_');
                end
                else
                begin
                  P := Pos('META_VERSAO=', CleanL);
                  if (P > 0) and (AVersao = '') then
                    AVersao := Trim(Copy(CleanL, P + 12, MaxInt));
                end;
              end;
            end;
            if (NomeFantasia <> '') and (ACnpj <> '') then
              ADbLabel := NomeFantasia + '_' + ACnpj
            else if ACnpj <> '' then
              ADbLabel := ACnpj;
            if (AInfoText = '') and ((NomeFantasia <> '') or (ACnpj <> '') or (AVersao <> '')) then
              AInfoText := Format('SISTEMA=SyndPonto%sEMPRESA=%s%sCNPJ=%s%sVERSAO_SISTEMA=%s%sDATA_BACKUP=%s%s', [
                sLineBreak,
                NomeFantasia, sLineBreak, ACnpj, sLineBreak,
                AVersao, sLineBreak,
                FormatDateTime('dd/mm/yyyy hh:nn:ss', Now), sLineBreak
              ]);
          end;
          finally
            if (IsqlLock <> '') and (IsqlLock <> ExtractFileDir(SqlFile)) then
              SafeRemoveDir(IsqlLock);
          end;
        except
        end;
      finally
        SafeRemoveFile(SqlFile);
      end;
    end;
  end;
end;

function FindRunningFirebirdServiceName(const APreferredName: string): string;
var
  Candidates: TArray<string>;
  C, OutText, ErrText, Line, CleanLine, SvcName: string;
  TimedOut: Boolean;
  P: Integer;
begin
  Result := '';
  Candidates := [Trim(APreferredName), DEFAULT_FB_SERVICE_NAME, 'FirebirdServerDefaultInstance'];
  for C in Candidates do
    if (C <> '') and (QueryServiceState(C) = srsRunning) then
      Exit(C);

  // Busca genérica por qualquer serviço ativo cujo nome contenha "firebird"
  try
    if RunProcessBounded('sc query type= service state= active', nil, 8000, OutText, ErrText, TimedOut, True) = 0 then
    begin
      for Line in OutText.Split([#13, #10]) do
      begin
        CleanLine := Trim(Line);
        if CleanLine.StartsWith('SERVICE_NAME:', True) then
        begin
          P := Pos(':', CleanLine);
          SvcName := Trim(Copy(CleanLine, P + 1, MaxInt));
          if (SvcName <> '') and (Pos('firebird', LowerCase(SvcName)) > 0) then
            Exit(SvcName);
        end;
      end;
    end;
  except
  end;
end;

function GetFirebirdServicePort(const AGbakPath: string): Integer;
var
  FbDir: string;
  SvcCfg: TServiceSettings;
begin
  FbDir := ExtractFileDir(AGbakPath);
  if ReadFirebirdConfPort(FbDir, Result) and (Result > 0) then
    Exit;

  SvcCfg := LoadServiceSettings;
  if (SvcCfg.FirebirdPort > 0) and CheckTcpPort(SvcCfg.FirebirdPort).InUse then
    Exit(SvcCfg.FirebirdPort);
  if CheckTcpPort(3050).InUse then
    Exit(3050);
  if CheckTcpPort(3041).InUse then
    Exit(3041);
  if SvcCfg.FirebirdPort > 0 then
    Result := SvcCfg.FirebirdPort
  else
    Result := 3050;
end;

function ResolveFirebirdDbTarget(const AGbakPath, ADbPath: string; out AUsingService: Boolean): string;
var
  SvcCfg: TServiceSettings;
  RunningSvc: string;
  Port: Integer;
begin
  if ADbPath.StartsWith('localhost', True) or ADbPath.StartsWith('127.0.0.1') then
  begin
    AUsingService := True;
    Exit(ADbPath);
  end;

  SvcCfg := LoadServiceSettings;
  RunningSvc := FindRunningFirebirdServiceName(SvcCfg.FirebirdServiceName);
  if RunningSvc <> '' then
  begin
    Port := GetFirebirdServicePort(AGbakPath);
    AUsingService := True;
    if Port <> 3050 then
      Result := Format('localhost/%d:%s', [Port, ADbPath])
    else
      Result := 'localhost:' + ADbPath;
  end
  else
  begin
    AUsingService := False;
    Result := ADbPath;
  end;
end;

procedure CleanupOrphanDirPattern(const ABaseDir, APattern: string; const ALogTag: string);
var
  Dirs: TArray<string>;
  DirPath: string;
  Cutoff: TDateTime;
begin
  try
    if (ABaseDir = '') or (not TDirectory.Exists(ABaseDir)) then
      Exit;
    Cutoff := Now - (1.0 / 24.0); // remove apenas órfãos com mais de 1 hora
    Dirs := TDirectory.GetDirectories(ABaseDir, APattern);
    for DirPath in Dirs do
    begin
      try
        if TDirectory.GetLastWriteTime(DirPath) >= Cutoff then
          Continue;
        TDirectory.Delete(DirPath, True);
        LogEvent('Pasta temporária órfã removida: ' + ExtractFileName(DirPath), 'INFO', ALogTag);
      except
      end;
    end;
  except
  end;
end;

function EnsureIsolatedLockDir(const ABaseTempDir: string): string;
begin
  // Mantido vazio: no Windows, Firebird 3.0 compartilha fb12_trace global em
  // C:\ProgramData\firebird\. Definir FIREBIRD_LOCK customizado causa erro
  // "Wrong file for memory mapping".
  Result := '';
end;

function ValidateDatabase(
  const ADbPath, AGbakPath, ADbUser, ADbPass: string;
  out AMsg: string
): Boolean;
var
  GfixPath, FbDir, TargetDb, LockDir, CmdLine, OutText, ErrText, Combined, Matched: string;
  RC: DWORD;
  TimedOut, UsingSvc: Boolean;
begin
  AMsg := '';
  FbDir := ExtractFileDir(AGbakPath);
  GfixPath := GetGfixPath(AGbakPath);
  if not TFile.Exists(GfixPath) then
  begin
    AMsg := Format('Validação gfix ignorada: gfix.exe não encontrado em "%s".', [FbDir]);
    Exit(True);
  end;

  TargetDb := ResolveFirebirdDbTarget(AGbakPath, ADbPath, UsingSvc);
  LockDir := '';
  if not UsingSvc then
    LockDir := ''; // Não altera FIREBIRD_LOCK (evita "Wrong file for memory mapping" no Firebird 3.0)
  try
    CmdLine := Format('"%s" -v -full "%s"', [GfixPath, TargetDb]);
    RC := RunProcessBounded(
      CmdLine,
      BuildFirebirdEnv(ADbUser, ADbPass, ExtractFileDir(ADbPath), LockDir),
      GFIX_TIMEOUT_MS,
      OutText,
      ErrText,
      TimedOut,
      True,
      FbDir
    );
  finally
  end;

  if TimedOut then
  begin
    AMsg := Format('Validação gfix ignorada para "%s" (tempo limite atingido).', [ExtractFileName(ADbPath)]);
    Exit(True);
  end;

  Combined := OutText + ' ' + ErrText;
  if (Pos('lock conflict', LowerCase(Combined)) > 0) or
     (Pos('object is in use', LowerCase(Combined)) > 0) or
     (Pos('lock on database', LowerCase(Combined)) > 0) or
     (Pos('another engine instance', LowerCase(Combined)) > 0) or
     (Pos('wrong file for memory mapping', LowerCase(Combined)) > 0) or
     (Pos('shared memory region', LowerCase(Combined)) > 0) then
  begin
    AMsg := Format('Validação gfix ignorada para "%s" (ambiente/sessão Firebird ocupada: %s).', [
      ExtractFileName(ADbPath), Trim(ErrText + ' ' + OutText)
    ]);
    Exit(True);
  end;

  if HasGbakCorruptionSignal(Combined, Matched) or
     (Pos('corrupt', LowerCase(Combined)) > 0) or
     (Pos('validation errors', LowerCase(Combined)) > 0) or
     (Pos('missing crypt plugin', LowerCase(Combined)) > 0) or
     (Pos('page errors', LowerCase(Combined)) > 0) or
     (Pos('record errors', LowerCase(Combined)) > 0) or
     (Pos('index errors', LowerCase(Combined)) > 0) then
  begin
    AMsg := Format('Banco possivelmente corrompido (sinal: %s).%sDetalhes gfix:%s%s%s%s', [
      IfThen(Matched <> '', Matched, 'erro gfix'),
      sLineBreak, sLineBreak, OutText, sLineBreak, ErrText
    ]);
    Exit(False);
  end;

  // Se gfix retornou erro não relacionado a corrupção (ex.: rede/permissão),
  // registra aviso e deixa o gbak -backup + gbak -c validar de fato.
  if (RC <> 0) and (Trim(ErrText + OutText) <> '') then
    AMsg := Format('Validação gfix ignorada para "%s" (código %d: %s).', [
      ExtractFileName(ADbPath), RC, Trim(ErrText + ' ' + OutText)
    ]);

  Result := True;
end;

procedure ApplyLocalRetention(const ADestPath: string; ARetentionDays: Integer);
var
  Files: TArray<string>;
  FullPath, FileName: string;
  Cutoff: TDateTime;
  Pattern: TRegEx;
begin
  if ARetentionDays <= 0 then
    Exit;

  Cutoff := Now - ARetentionDays;
  Pattern := TRegEx.Create('(_BKP\d+|_\d{2}-\d{2}-\d{4}_\d{2}-\d{2}-\d{2})\.(zip|7z)$', [roIgnoreCase]);
  Files := TDirectory.GetFiles(ADestPath, '*.*');
  for FullPath in Files do
  begin
    FileName := ExtractFileName(FullPath);
    if Pattern.IsMatch(FileName) then
    begin
      try
        if TFile.GetLastWriteTime(FullPath) < Cutoff then
          TFile.Delete(FullPath);
      except
        on E: Exception do
          LogEvent('Aviso: falha ao remover backup antigo ' + FileName + ': ' + E.Message, 'WARN');
      end;
    end;
  end;
end;

function GetRelativeZipPath(const ABaseRoot, AFullFilePath: string): string;
var
  RootNorm: string;
begin
  RootNorm := IncludeTrailingPathDelimiter(TPath.GetFullPath(ABaseRoot));
  Result := TPath.GetFullPath(AFullFilePath).Substring(Length(RootNorm)).Replace('\', '/');
end;

function CalculateDirSize(const ADir: string): Int64;
var
  Files: TArray<string>;
  F: string;
  FS: TFileStream;
begin
  Result := 0;
  if not TDirectory.Exists(ADir) then
    Exit;
  try
    Files := TDirectory.GetFiles(ADir, '*', TSearchOption.soAllDirectories);
    for F in Files do
    begin
      try
        FS := TFileStream.Create(F, fmOpenRead or fmShareDenyNone);
        try
          Inc(Result, FS.Size);
        finally
          FS.Free;
        end;
      except
      end;
    end;
  except
  end;
end;

procedure AddFileToZipSafe(
  AZip: TZipFile;
  const ASrcFile, AArchivePath: string;
  var AAddedCount: Integer;
  var ASkippedCount: Integer
);
var
  FS: TFileStream;
begin
  try
    FS := TFileStream.Create(ASrcFile, fmOpenRead or fmShareDenyNone);
    try
      AZip.Add(FS, AArchivePath, zcDeflate);
      Inc(AAddedCount);
    finally
      FS.Free;
    end;
  except
    on E: Exception do
    begin
      Inc(ASkippedCount);
      LogEvent(Format('Aviso: arquivo ignorado no backup (%s): %s', [ASrcFile, E.Message]), 'WARN');
    end;
  end;
end;

procedure AddFolderRecursiveToZip(
  AZip: TZipFile;
  const ARootDir, ASubFolder, AExtFilter: string;
  ASkipFdb: Boolean;
  var AAddedCount: Integer;
  var ASkippedCount: Integer
);
var
  FolderPath, FilePath, RelPath, Mask: string;
  Files: TArray<string>;
begin
  FolderPath := TPath.Combine(ARootDir, ASubFolder);
  if not TDirectory.Exists(FolderPath) then
    Exit;

  if AExtFilter <> '' then
    Mask := AExtFilter
  else
    Mask := '*';

  Files := TDirectory.GetFiles(FolderPath, Mask, TSearchOption.soAllDirectories);
  for FilePath in Files do
  begin
    if ASkipFdb and SameText(ExtractFileExt(FilePath), '.fdb') then
      Continue;
    RelPath := GetRelativeZipPath(ARootDir, FilePath);
    AddFileToZipSafe(AZip, FilePath, RelPath, AAddedCount, ASkippedCount);
  end;
end;

function VerifyZipIntegrity(const AZipPath: string; out AEntryCount: Integer; out AError: string): Boolean;
var
  Zip: TZipFile;
  I, ReadLen: Integer;
  EntryStream: TStream;
  Header: TZipHeader;
  Buf: array[0..65535] of Byte;
  TotalRead: Int64;
begin
  Result := False;
  AEntryCount := 0;
  AError := '';

  if (not TFile.Exists(AZipPath)) or (GetFileSizeBytes(AZipPath) = 0) then
  begin
    AError := 'Arquivo ZIP não foi gerado ou está vazio (0 bytes).';
    Exit;
  end;

  if not TZipFile.IsValid(AZipPath) then
  begin
    AError := 'Arquivo ZIP inválido ou corrompido (falha em TZipFile.IsValid).';
    Exit;
  end;

  Zip := TZipFile.Create;
  try
    try
      Zip.Open(AZipPath, zmRead);
      AEntryCount := Zip.FileCount;
      if AEntryCount = 0 then
      begin
        AError := 'Arquivo ZIP está vazio (nenhuma entrada).';
        Exit;
      end;

      // Lê todos os streams internos para detectar corrupção de CRC/compressão
      for I := 0 to AEntryCount - 1 do
      begin
        if Zip.FileNames[I].Replace('\', '/').EndsWith('/') then
          Continue;
        Zip.Read(I, EntryStream, Header);
        try
          TotalRead := 0;
          repeat
            ReadLen := EntryStream.Read(Buf[0], SizeOf(Buf));
            Inc(TotalRead, ReadLen);
          until ReadLen = 0;
        finally
          EntryStream.Free;
        end;
        if (Header.UncompressedSize > 0) and (TotalRead <> Int64(Header.UncompressedSize)) then
        begin
          AError := Format('Entrada corrompida no ZIP: "%s" (tamanho lido divergente).', [Zip.FileNames[I]]);
          Exit;
        end;
      end;

      Result := True;
    except
      on E: Exception do
        AError := 'Falha ao verificar integridade interna do ZIP: ' + E.Message;
    end;
  finally
    Zip.Free;
  end;
end;

procedure ProcessFdbFile(
  const ARootDir, AFdbFile, ATempWorkDir, AGbakPath, ADbUser, ADbPass: string;
  var AFdbCount: Integer;
  var ADbLabel, ACnpj, AVersao, AMetadataText: string;
  out AOk: Boolean;
  out ACorrupted: Boolean;
  out AError: string
);
var
  RelFromRoot, TempFdbPath, TempFbkPath, TargetFbkPath, ValidationMsg: string;
  CmdLine, OutText, ErrText, MatchedCorrupt: string;
  RC: DWORD;
  TimedOut: Boolean;
  FbkSize: Int64;
begin
  AOk := False;
  ACorrupted := False;
  AError := '';
  Inc(AFdbCount);

  RelFromRoot := GetRelativeZipPath(ARootDir, AFdbFile).Replace('/', PathDelim);
  TempFdbPath := TPath.Combine(ATempWorkDir, Format('copy_%d_%s', [AFdbCount, ExtractFileName(AFdbFile)]));
  TempFbkPath := TPath.Combine(ATempWorkDir, Format('bkp_%d_%s.fbk', [AFdbCount, TPath.GetFileNameWithoutExtension(AFdbFile)]));

  if not CopyFileW(PChar(AFdbFile), PChar(TempFdbPath), False) then
  begin
    AError := Format('Erro ao copiar o banco "%s": %s', [AFdbFile, SysErrorMessage(GetLastError)]);
    Exit;
  end;

  try
    if ADbLabel = '' then
      QueryCompanyMetadata(TempFdbPath, ADbUser, ADbPass, AGbakPath, ADbLabel, ACnpj, AVersao, AMetadataText);

    if not ValidateDatabase(TempFdbPath, AGbakPath, ADbUser, ADbPass, ValidationMsg) then
    begin
      ACorrupted := True;
      AError := ValidationMsg;
      Exit;
    end
    else if ValidationMsg <> '' then
      LogEvent(ValidationMsg, 'WARN');

    // gbak -backup -g -Z na cópia via serviço Firebird (ou embedded com FIREBIRD_LOCK isolado)
    var FbDirLocal := ExtractFileDir(AGbakPath);
    var UsingSvc: Boolean;
    var SrcTarget := ResolveFirebirdDbTarget(AGbakPath, TempFdbPath, UsingSvc);
    var LockDir := '';
    if not UsingSvc then
      LockDir := EnsureIsolatedLockDir(ATempWorkDir);
    try
      CmdLine := Format('"%s" -backup -g -Z "%s" "%s"', [AGbakPath, SrcTarget, TempFbkPath]);
      RC := RunProcessBounded(
        CmdLine,
        BuildFirebirdEnv(ADbUser, ADbPass, ATempWorkDir, LockDir),
        GBAK_TIMEOUT_MS,
        OutText,
        ErrText,
        TimedOut,
        True,
        FbDirLocal
      );

      // Fallback para embedded isolado se localhost/<porta> falhar (não em timeout)
      if (not TimedOut) and (RC <> 0) and (SrcTarget <> TempFdbPath) then
      begin
        SafeRemoveFile(TempFbkPath);
        if LockDir = '' then
          LockDir := EnsureIsolatedLockDir(ATempWorkDir);
        CmdLine := Format('"%s" -backup -g -Z "%s" "%s"', [AGbakPath, TempFdbPath, TempFbkPath]);
        RC := RunProcessBounded(
          CmdLine,
          BuildFirebirdEnv(ADbUser, ADbPass, ATempWorkDir, LockDir),
          GBAK_TIMEOUT_MS,
          OutText,
          ErrText,
          TimedOut,
          True,
          FbDirLocal
        );
      end;
    finally
      if (LockDir <> '') and (LockDir <> ATempWorkDir) then
        SafeRemoveDir(LockDir);
    end;
    if TimedOut then
    begin
      AError := Format('Tempo limite excedido ao executar gbak em "%s" (%d min).', [ExtractFileName(AFdbFile), GBAK_TIMEOUT_MS div 60000]);
      Exit;
    end;

    if HasGbakCorruptionSignal(OutText + ' ' + ErrText, MatchedCorrupt) then
    begin
      ACorrupted := True;
      AError := Format('Corrupção detectada pelo gbak em "%s" (%s):%s%s', [
        ExtractFileName(AFdbFile), MatchedCorrupt, sLineBreak, ErrText
      ]);
      Exit;
    end;

    if RC <> 0 then
    begin
      AError := Format('Erro no gbak (%s, código %d):%s%s', [ExtractFileName(AFdbFile), RC, sLineBreak, Trim(ErrText + ' ' + OutText)]);
      Exit;
    end;

    FbkSize := GetFileSizeBytes(TempFbkPath);
    if (not TFile.Exists(TempFbkPath)) or (FbkSize = 0) then
    begin
      ACorrupted := True;
      AError := Format('O arquivo .fbk gerado para "%s" não existe ou está vazio (0 bytes).', [ExtractFileName(AFdbFile)]);
      Exit;
    end;
  finally
    SafeRemoveFile(TempFdbPath);
  end;

  TargetFbkPath := TPath.Combine(
    TPath.Combine(ATempWorkDir, 'FDB_OUT'),
    TPath.ChangeExtension(RelFromRoot, '.fbk')
  );
  if not TDirectory.Exists(ExtractFileDir(TargetFbkPath)) then
    TDirectory.CreateDirectory(ExtractFileDir(TargetFbkPath));
  if TFile.Exists(TargetFbkPath) then
    TFile.Delete(TargetFbkPath);
  TFile.Move(TempFbkPath, TargetFbkPath);
  AOk := True;
end;

procedure AddExternalFolderToZip(
  AZip: TZipFile;
  const ARootDir, AFolderPath: string;
  var AAddedCount: Integer;
  var ASkippedCount: Integer
);
var
  RootFull, FolderFull, BasePrefix, FilePath, RelPath: string;
  Files: TArray<string>;
begin
  if not TDirectory.Exists(AFolderPath) then
    Exit;

  RootFull := IncludeTrailingPathDelimiter(TPath.GetFullPath(ARootDir));
  FolderFull := ExcludeTrailingPathDelimiter(TPath.GetFullPath(AFolderPath));
  if not FolderFull.StartsWith(RootFull, True) then
  begin
    LogEvent(Format('Aviso: pasta extra fora do diretório do SyndPonto ignorada: "%s".', [AFolderPath]), 'WARN');
    Exit;
  end;

  RelPath := FolderFull.Substring(Length(RootFull));
  AddFolderRecursiveToZip(AZip, ARootDir, RelPath, '', False, AAddedCount, ASkippedCount);
end;

procedure HandleCorruptedBackupAlert(
  const ACfg: TAppConfig;
  const ADbLabel, ADetailMsg: string;
  var AMsg: string
);
var
  LogFile, AlertMsg, SupportInfo: string;
begin
  // Detalhe técnico completo fica registrado apenas no log interno para o suporte
  LogEvent('INSTABILIDADE/CORRUPCAO DETECTADA NA VERIFICACAO DO BACKUP: ' + ADetailMsg, 'ERRO', 'BACKUP_VERIFICACAO');
  LogFile := GetLogFilePath;

  SupportInfo := Trim(ACfg.SupportContact);
  if SupportInfo <> '' then
    SupportInfo := sLineBreak + 'Contato do suporte: ' + SupportInfo;

  // Mensagem amigável para o cliente final (abstrai termos técnicos e cabe no card visual)
  AMsg :=
    'Fique tranquilo(a): os dados em uso no sistema não foram alterados.' + sLineBreak +
    'Identificamos uma instabilidade nesta cópia. Entre em contato com o suporte técnico para uma rápida verificação.' +
    SupportInfo;

  if ACfg.RemoteEnabled and (Trim(ACfg.RemoteUser) <> '') and (ACfg.RemotePassPlain <> '') then
  begin
    if SendCorruptionAlertEmail(ACfg, IfThen(ADbLabel <> '', ADbLabel, GetInstancePrefix), ADetailMsg, LogFile, AlertMsg) then
      AMsg := AMsg + sLineBreak + '[+] ' + AlertMsg
    else
      AMsg := AMsg + sLineBreak + '[-] ' + AlertMsg;
  end
  else
    AMsg := AMsg + sLineBreak + '[-] Dica: ative a aba E-mail (SMTP) para enviar avisos automáticos ao suporte.';
end;

function PerformBackup(
  const ACfg: TAppConfig;
  const ADbUser, ADbPass: string;
  out AMsg: string
): Boolean;
var
  DummyCorrupted: Boolean;
begin
  Result := PerformBackupEx(ACfg, ADbUser, ADbPass, AMsg, DummyCorrupted);
end;

function PerformBackupEx(
  const ACfg: TAppConfig;
  const ADbUser, ADbPass: string;
  out AMsg: string;
  out ACorrupted: Boolean
): Boolean;
var
  RootDir, Timestamp, TempWorkDir, FolderName, FullFolderPath: string;
  DbLabel, Cnpj, Versao, MetaText, MetaFilePath, OptDir: string;
  TempSynPath, FinalZipPath, RemoteMsg, TmpMsg, FoundFolders, MountErr, DriveLetter, ZipErr: string;
  TotalEstBytes, FreeAvail, TotalBytes, TotalFree: Int64;
  FdbFiles: TArray<string>;
  FdbFile, FdbErr: string;
  Zip: TZipFile;
  Ok, HasAnyFolder, MountedExternal, FdbOk, FdbCorrupt: Boolean;
  FdbCount, AddedCount, SkippedCount, ZipEntries: Integer;
  State: TAutoState;
begin
  Result := False;
  ACorrupted := False;
  AMsg := '';
  MountedExternal := False;
  DriveLetter := '';
  DbLabel := '';

  if (ACfg.DestPath = '') or (ACfg.GbakPath = '') or (ADbUser = '') or (ADbPass = '') then
  begin
    AMsg := 'Destino, caminho do gbak.exe e credenciais do banco devem estar preenchidos.';
    Exit;
  end;

  if not TFile.Exists(ACfg.GbakPath) then
  begin
    AMsg := 'Utilitário gbak.exe não encontrado: ' + ACfg.GbakPath;
    Exit;
  end;

  RootDir := GetDefaultSystemDir;
  HasAnyFolder := False;
  FoundFolders := '';
  TotalEstBytes := 0;

  for FolderName in BACKUP_FOLDERS do
  begin
    FullFolderPath := TPath.Combine(RootDir, FolderName);
    if TDirectory.Exists(FullFolderPath) then
    begin
      HasAnyFolder := True;
      if FoundFolders <> '' then
        FoundFolders := FoundFolders + ', ';
      FoundFolders := FoundFolders + FolderName;
      Inc(TotalEstBytes, CalculateDirSize(FullFolderPath));
    end
    else if SameText(FolderName, 'BD') then
      LogEvent(Format('Aviso: pasta principal "BD" não encontrada em "%s".', [RootDir]), 'WARN');
  end;

  // Pastas extras adicionadas pelo usuário (+) — somente subpastas dentro da raiz do SyndPonto
  var RootFullCheck := IncludeTrailingPathDelimiter(TPath.GetFullPath(RootDir));
  var ExtraDirs := GetExtraFoldersList(ACfg.ExtraFolders);
  for var ExtraDir in ExtraDirs do
  begin
    if not ExcludeTrailingPathDelimiter(TPath.GetFullPath(ExtraDir)).StartsWith(RootFullCheck, True) then
      LogEvent(Format('Aviso: pasta extra ignorada (fora do diretório do SyndPonto): "%s".', [ExtraDir]), 'WARN')
    else if not TDirectory.Exists(ExtraDir) then
      LogEvent(Format('Aviso: pasta extra não encontrada: "%s".', [ExtraDir]), 'WARN')
    else
    begin
      HasAnyFolder := True;
      Inc(TotalEstBytes, CalculateDirSize(ExtraDir));
    end;
  end;

  if not HasAnyFolder then
  begin
    AMsg := Format(
      'Nenhuma pasta de backup (ex.: BD) foi encontrada em: %s',
      [RootDir]
    );
    Exit;
  end;

  if SameText(ACfg.UnidadeBkp, 'EXTERNA') then
  begin
    DriveLetter := GetDriveLetterFromPath(ACfg.DestPath);
    if SameText(DriveLetter, 'C:') then
    begin
      AMsg := 'Configuração inválida: a unidade C: não pode ser configurada como EXTERNA.';
      Exit;
    end;
    if not MountExternalDrive(DriveLetter, ACfg.TipoDrive, ACfg.NomeVolumeUnidade, MountErr) then
    begin
      AMsg := 'Falha ao montar unidade externa: ' + MountErr;
      Exit;
    end;
    MountedExternal := True;
  end;

  TempWorkDir := '';
  TempSynPath := '';
  try
    try
      if not TDirectory.Exists(ACfg.DestPath) then
        TDirectory.CreateDirectory(ACfg.DestPath);

      CleanupOrphanDirPattern(ACfg.DestPath, 'temp_bkp_*', 'TEMP_LIMPEZA');
      CleanupOrphanDirPattern(TPath.GetTempPath, 'spu_validate_*', 'TEMP_LIMPEZA');

    try
      if GetDiskFreeSpaceExW(PChar(ACfg.DestPath), FreeAvail, TotalBytes, @TotalFree) then
      begin
        if (TotalEstBytes > 0) and (FreeAvail < (TotalEstBytes * 2)) then
        begin
          LogEvent('Espaço livre baixo detectado — acionando Coleta de Lixo...', 'WARN');
          RunGarbageCollector(RootDir, ACfg.RetentionDays);
          GetDiskFreeSpaceExW(PChar(ACfg.DestPath), FreeAvail, TotalBytes, @TotalFree);
        end;

        if (TotalEstBytes > 0) and (FreeAvail < TotalEstBytes) then
        begin
          AMsg := Format(
            'Espaço insuficiente em disco no destino. Estimativa: %.1f MB; livre: %.1f MB.',
            [TotalEstBytes / (1024 * 1024), FreeAvail / (1024 * 1024)]
          );
          Exit;
        end;
      end;
    except
    end;

    EnsureFirebirdServiceRunning(ACfg.GbakPath);

    Timestamp := FormatDateTime('dd-mm-yyyy_hh-nn-ss', Now);
    TempWorkDir := TPath.Combine(ACfg.DestPath, 'temp_bkp_' + Timestamp);
    TDirectory.CreateDirectory(TempWorkDir);

    DbLabel := '';
    Cnpj := '';
    Versao := '';
    MetaText := '';
    FdbCount := 0;
    AddedCount := 0;
    SkippedCount := 0;

    // Processa todos os bancos .fdb dentro de BD\ (incluindo SYNDPONTO.FDB) e ServidorNotaFiscal\BD\ (se existir)
    for FolderName in ['BD', 'ServidorNotaFiscal\BD'] do
    begin
      FullFolderPath := TPath.Combine(RootDir, FolderName);
      if not TDirectory.Exists(FullFolderPath) then
        Continue;

      FdbFiles := TDirectory.GetFiles(FullFolderPath, '*.fdb', TSearchOption.soAllDirectories);
      for FdbFile in FdbFiles do
      begin
        ProcessFdbFile(
          RootDir, FdbFile, TempWorkDir, ACfg.GbakPath, ADbUser, ADbPass,
          FdbCount, DbLabel, Cnpj, Versao, MetaText, FdbOk, FdbCorrupt, FdbErr
        );
        if not FdbOk then
        begin
          AMsg := FdbErr;
          if FdbCorrupt then
          begin
            ACorrupted := True;
            HandleCorruptedBackupAlert(ACfg, DbLabel, FdbErr, AMsg);
          end;
          Exit;
        end;
      end;
    end;

    if DbLabel = '' then
      DbLabel := 'SyndPonto_' + GetInstancePrefix;

    // Arquivo informativo com a versão do sistema SyndPonto (substitui Multiloja_*.txt)
    if MetaText = '' then
      MetaText := Format(
        'SISTEMA=SyndPonto%sEMPRESA=%s%sCNPJ=%s%sVERSAO_SISTEMA=nao_identificada%sDATA_BACKUP=%s%s',
        [sLineBreak, DbLabel, sLineBreak, Cnpj, sLineBreak, sLineBreak, FormatDateTime('dd/mm/yyyy hh:nn:ss', Now), sLineBreak]
      );

    MetaFilePath := TPath.Combine(
      TempWorkDir,
      Format('Versao_SyndPonto%s.txt', [IfThen(Cnpj <> '', '_' + Cnpj, '')])
    );
    TFile.WriteAllText(MetaFilePath, MetaText, TEncoding.UTF8);

    State := LoadAutoState;
    Inc(State.BkpSequencial);
    TempSynPath := TPath.Combine(
      ACfg.DestPath,
      Format('%s_%s_BKP%d.syn', [DbLabel, Timestamp, State.BkpSequencial])
    );
    FinalZipPath := TPath.ChangeExtension(TempSynPath, '.zip');

    Zip := TZipFile.Create;
    try
      Zip.Open(TempSynPath, zmWrite);

      if TDirectory.Exists(TPath.Combine(TempWorkDir, 'FDB_OUT')) then
        AddFolderRecursiveToZip(Zip, TPath.Combine(TempWorkDir, 'FDB_OUT'), '', '', False, AddedCount, SkippedCount);

      if TFile.Exists(MetaFilePath) then
        AddFileToZipSafe(Zip, MetaFilePath, ExtractFileName(MetaFilePath), AddedCount, SkippedCount);

      AddFolderRecursiveToZip(Zip, RootDir, 'BD', '', True, AddedCount, SkippedCount);
      AddFolderRecursiveToZip(Zip, RootDir, 'ServidorNotaFiscal', '', True, AddedCount, SkippedCount);
      AddFolderRecursiveToZip(Zip, RootDir, 'Relatorio', '', False, AddedCount, SkippedCount);

      for OptDir in OPTIONAL_BACKUP_DIRS do
      begin
        var OptFull := ExcludeTrailingPathDelimiter(TPath.GetFullPath(TPath.Combine(RootDir, OptDir)));
        var IsInExtras := False;
        for var ED in ExtraDirs do
          if SameText(ExcludeTrailingPathDelimiter(TPath.GetFullPath(ED)), OptFull) then
            IsInExtras := True;
        if (not IsInExtras) and TDirectory.Exists(OptFull) then
          AddFolderRecursiveToZip(Zip, RootDir, OptDir, '', True, AddedCount, SkippedCount);
      end;

      if TDirectory.Exists(TPath.Combine(RootDir, 'Debug')) then
        AddFolderRecursiveToZip(Zip, RootDir, 'Debug', '*.log', False, AddedCount, SkippedCount);

      // Inclui pastas extras adicionadas pelo usuário (+) com contagem real de arquivos
      for var ExtraDir in ExtraDirs do
      begin
        var ExtraFull := ExcludeTrailingPathDelimiter(TPath.GetFullPath(ExtraDir));
        if not ExtraFull.StartsWith(RootFullCheck, True) then
        begin
          if FoundFolders <> '' then FoundFolders := FoundFolders + ', ';
          FoundFolders := FoundFolders + ExtractFileName(ExtraFull) + ' (ignorada: fora da raiz)';
          Continue;
        end;
        if not TDirectory.Exists(ExtraFull) then
        begin
          if FoundFolders <> '' then FoundFolders := FoundFolders + ', ';
          FoundFolders := FoundFolders + ExtractFileName(ExtraFull) + ' (não encontrada)';
          Continue;
        end;
        var BeforeAdd := AddedCount;
        AddExternalFolderToZip(Zip, RootDir, ExtraFull, AddedCount, SkippedCount);
        var Delta := AddedCount - BeforeAdd;
        if FoundFolders <> '' then FoundFolders := FoundFolders + ', ';
        if Delta > 0 then
          FoundFolders := FoundFolders + Format('%s (%d arq.)', [ExtractFileName(ExtraFull), Delta])
        else
        begin
          FoundFolders := FoundFolders + ExtractFileName(ExtraFull) + ' (vazia)';
          LogEvent(Format('Aviso: pasta extra "%s" está vazia (0 arquivos adicionados).', [ExtraFull]), 'WARN');
        end;
      end;
    finally
      Zip.Free;
    end;

    if TFile.Exists(FinalZipPath) then
      TFile.Delete(FinalZipPath);
    TFile.Move(TempSynPath, FinalZipPath);
    TempSynPath := '';

    // Verifica integridade estrutural (CRC/streams internos) do ZIP gerado
    if not VerifyZipIntegrity(FinalZipPath, ZipEntries, ZipErr) then
    begin
      ACorrupted := True;
      SafeRemoveFile(FinalZipPath);
      HandleCorruptedBackupAlert(ACfg, DbLabel, ZipErr, AMsg);
      Exit;
    end;

    // Teste real de restauração temporária dos bancos .fbk dentro do ZIP gerado
    if FdbCount > 0 then
    begin
      var DeepValMsg: string;
      if not ValidateBackupArchive(FinalZipPath, ACfg.GbakPath, ADbUser, ADbPass, DeepValMsg) then
      begin
        ACorrupted := True;
        SafeRemoveFile(FinalZipPath);
        HandleCorruptedBackupAlert(ACfg, DbLabel, DeepValMsg, AMsg);
        Exit;
      end;
      LogEvent('Integridade do backup confirmada (ZIP + teste de restauração): ' + ExtractFileName(FinalZipPath), 'SUCESSO', 'INTEGRIDADE_OK');
    end;

    SafeRemoveDir(TempWorkDir);
    TempWorkDir := '';

    State.DataUltimoBkp := FormatDateTime('dd/mm/yyyy', Date);
    State.DtHoraExecBackupAuto := FormatDateTime('dd/mm/yyyy hh:nn:ss', Now);

    try
      ApplyLocalRetention(ACfg.DestPath, ACfg.RetentionDays);
      RunGarbageCollector(RootDir, ACfg.RetentionDays);
    except
      on E: Exception do
        LogEvent('Aviso: falha na retenção/coleta de lixo: ' + E.Message, 'WARN');
    end;

    SaveAutoState(State);

    RemoteMsg := '';
    if ACfg.RemoteEnabled and (Trim(ACfg.RemoteUser) <> '') then
    begin
      Ok := ProcessRemoteSend(FinalZipPath, DbLabel, ACfg, TmpMsg);
      if Ok then
        RemoteMsg := sLineBreak + '[+] ' + TmpMsg
      else
        RemoteMsg := sLineBreak + '[-] Falha Envio E-mail (SMTP): ' + TmpMsg;
    end;

    AMsg := Format(
      'Backup concluído e verificado com sucesso!%sArquivo: %s%sPastas: %s (%d arquivo(s), %d banco(s) .fbk, %d entradas no ZIP%s)%s',
      [
        sLineBreak,
        FinalZipPath,
        sLineBreak,
        FoundFolders,
        AddedCount,
        FdbCount,
        ZipEntries,
        IfThen(SkippedCount > 0, Format(', %d ignorado(s)', [SkippedCount]), ''),
        RemoteMsg
      ]
    );
    Result := True;
    except
      on E: Exception do
        AMsg := E.Message;
    end;
  finally
    SafeRemoveFile(TempSynPath);
    SafeRemoveDir(TempWorkDir);

    if MountedExternal then
      UnmountExternalDrive(DriveLetter, ACfg.TipoDrive, MountErr);
  end;
end;

procedure CleanupOrphanRestoreDirs;
begin
  CleanupOrphanDirPattern(TPath.GetTempPath, 'spu_restore_*', 'TEMP_LIMPEZA');
end;

function ResolveFirebirdRestoreTarget(const AGbakPath, ADestFdb: string): string;
var
  UsingSvc: Boolean;
begin
  Result := ResolveFirebirdDbTarget(AGbakPath, ADestFdb, UsingSvc);
end;

function RestoreSingleGbak(
  const AGbakPath, ASrcGbak, ADestFdb, ADbUser, ADbPass: string;
  out AError: string
): Boolean;
var
  DestDir, FinalDest, ShutdownDest, GfixPath, CmdLine, OutText, ErrText: string;
  RC: DWORD;
  TimedOut, DummyTO, DidShutdown: Boolean;
begin
  Result := False;
  AError := '';
  DidShutdown := False;

  DestDir := ExtractFileDir(ADestFdb);
  if (DestDir <> '') and not TDirectory.Exists(DestDir) then
    TDirectory.CreateDirectory(DestDir);

  EnsureFirebirdServiceRunning(AGbakPath);
  FinalDest := ResolveFirebirdRestoreTarget(AGbakPath, ADestFdb);
  ShutdownDest := FinalDest;
  GfixPath := GetGfixPath(AGbakPath);

  if TFile.Exists(GfixPath) and TFile.Exists(ADestFdb) then
  begin
    LogEvent('Restauração etapa gfix (-shut full): ' + ShutdownDest, 'INFO', 'RESTAURACAO_GFIX');
    CmdLine := Format('"%s" "%s" -shut full -force 0', [GfixPath, ShutdownDest]);
    RC := RunProcessBounded(
      CmdLine,
      BuildFirebirdEnv(ADbUser, ADbPass),
      GFIX_SHUTDOWN_TIMEOUT_MS,
      OutText,
      ErrText,
      TimedOut,
      True
    );
    if TimedOut then
      LogEvent('Aviso: gfix -shut full excedeu tempo limite (' + IntToStr(GFIX_SHUTDOWN_TIMEOUT_MS div 1000) + 's) em ' + ShutdownDest, 'WARN', 'RESTAURACAO_GFIX_TIMEOUT')
    else if RC = 0 then
      DidShutdown := True
    else
      LogEvent(Format('Aviso: gfix -shut full retornou código %d em %s (%s).', [RC, ShutdownDest, Trim(ErrText + ' ' + OutText)]), 'WARN', 'RESTAURACAO_GFIX');
  end;

  LogEvent(Format('Restauração etapa gbak (-rep): %s -> %s', [ExtractFileName(ASrcGbak), FinalDest]), 'INFO', 'RESTAURACAO_GBAK');
  CmdLine := Format('"%s" -rep "%s" "%s"', [AGbakPath, ASrcGbak, FinalDest]);
  RC := RunProcessBounded(
    CmdLine,
    BuildFirebirdEnv(ADbUser, ADbPass),
    GBAK_RESTORE_TIMEOUT_MS,
    OutText,
    ErrText,
    TimedOut,
    True
  );

  // Fallback para caminho local direto se localhost/<porta> falhar (não em timeout)
  if (not TimedOut) and (RC <> 0) and (FinalDest <> ADestFdb) then
  begin
    LogEvent(Format('gbak via %s falhou (código %d: %s) — tentando restauração local direta: %s', [
      FinalDest, RC, Trim(ErrText + ' ' + OutText), ADestFdb
    ]), 'WARN', 'RESTAURACAO_FALLBACK');
    FinalDest := ADestFdb;
    CmdLine := Format('"%s" -rep "%s" "%s"', [AGbakPath, ASrcGbak, FinalDest]);
    RC := RunProcessBounded(
      CmdLine,
      BuildFirebirdEnv(ADbUser, ADbPass),
      GBAK_RESTORE_TIMEOUT_MS,
      OutText,
      ErrText,
      TimedOut,
      True
    );
  end;

  if TimedOut then
  begin
    if DidShutdown and TFile.Exists(GfixPath) then
      RunProcessBounded(Format('"%s" "%s" -online', [GfixPath, ShutdownDest]), BuildFirebirdEnv(ADbUser, ADbPass), GFIX_SHUTDOWN_TIMEOUT_MS, OutText, ErrText, DummyTO, True);
    AError := Format('Tempo limite excedido ao restaurar com gbak (%d min). Verifique se o banco está em uso pelo sistema.', [GBAK_RESTORE_TIMEOUT_MS div 60000]);
    LogEvent(AError, 'ERRO', 'RESTAURACAO_TIMEOUT');
    Exit;
  end;

  if RC <> 0 then
  begin
    if DidShutdown and TFile.Exists(GfixPath) then
      RunProcessBounded(Format('"%s" "%s" -online', [GfixPath, ShutdownDest]), BuildFirebirdEnv(ADbUser, ADbPass), GFIX_SHUTDOWN_TIMEOUT_MS, OutText, ErrText, DummyTO, True);
    AError := Format('Erro no gbak ao restaurar (código %d):%s%s', [RC, sLineBreak, Trim(ErrText + ' ' + OutText)]);
    LogEvent(AError, 'ERRO', 'RESTAURACAO_GBAK_ERRO');
    Exit;
  end;

  if TFile.Exists(GfixPath) then
    RunProcessBounded(Format('"%s" "%s" -online', [GfixPath, FinalDest]), BuildFirebirdEnv(ADbUser, ADbPass), GFIX_SHUTDOWN_TIMEOUT_MS, OutText, ErrText, DummyTO, True);

  LogEvent('Banco restaurado com sucesso em: ' + ADestFdb, 'SUCESSO', 'RESTAURACAO_GBAK_OK');
  Result := True;
end;

function TestRestoreSingleFbk(
  const AGbakPath, ASrcFbk, ATempDir, ADbUser, ADbPass: string;
  out AOutInfo: string;
  out AError: string
): Boolean;
var
  TempFdb, TargetFdb, FbDir, LockDir, CmdLine, OutText, ErrText, Matched: string;
  RC: DWORD;
  TimedOut, UsingSvc: Boolean;
  FbkSize, FdbSize: Int64;
begin
  Result := False;
  AOutInfo := '';
  AError := '';

  FbkSize := GetFileSizeBytes(ASrcFbk);
  if (not TFile.Exists(ASrcFbk)) or (FbkSize = 0) then
  begin
    AError := Format('Arquivo "%s" não existe ou está vazio (0 bytes).', [ExtractFileName(ASrcFbk)]);
    Exit;
  end;

  FbDir := ExtractFileDir(AGbakPath);
  TempFdb := TPath.Combine(ATempDir, Format('test_restore_%s.fdb', [TPath.GetFileNameWithoutExtension(ASrcFbk)]));
  SafeRemoveFile(TempFdb);
  LockDir := '';
  try
    EnsureFirebirdServiceRunning(AGbakPath);
    TargetFdb := ResolveFirebirdDbTarget(AGbakPath, TempFdb, UsingSvc);
    if not UsingSvc then
      LockDir := EnsureIsolatedLockDir(ATempDir);

    // Usa o servidor Firebird em execução (localhost/<porta>) para evitar conflito
    // cross-session / deadlock do modo embedded sob LocalSystem (Session 0).
    CmdLine := Format('"%s" -c -Z "%s" "%s"', [AGbakPath, ASrcFbk, TargetFdb]);
    RC := RunProcessBounded(
      CmdLine,
      BuildFirebirdEnv(ADbUser, ADbPass, ATempDir, LockDir),
      GBAK_VALIDATE_TIMEOUT_MS,
      OutText,
      ErrText,
      TimedOut,
      True,
      FbDir
    );

    // Fallback para embedded isolado apenas se localhost/<porta> falhar (não em timeout)
    if (not TimedOut) and (RC <> 0) and (TargetFdb <> TempFdb) then
    begin
      LogEvent(Format('Teste gbak -c via %s falhou (código %d: %s) — tentando modo local isolado.', [
        TargetFdb, RC, Trim(ErrText + ' ' + OutText)
      ]), 'WARN', 'INTEGRIDADE_FALLBACK');
      SafeRemoveFile(TempFdb);
      if LockDir = '' then
        LockDir := EnsureIsolatedLockDir(ATempDir);
      TargetFdb := TempFdb;
      CmdLine := Format('"%s" -c -Z "%s" "%s"', [AGbakPath, ASrcFbk, TargetFdb]);
      RC := RunProcessBounded(
        CmdLine,
        BuildFirebirdEnv(ADbUser, ADbPass, ATempDir, LockDir),
        GBAK_VALIDATE_TIMEOUT_MS,
        OutText,
        ErrText,
        TimedOut,
        True,
        FbDir
      );
    end;

    if TimedOut then
    begin
      AError := Format('Tempo limite excedido ao testar restauração de "%s" (%d min, destino: %s).', [
        ExtractFileName(ASrcFbk), GBAK_VALIDATE_TIMEOUT_MS div 60000, TargetFdb
      ]);
      Exit;
    end;
    if HasGbakCorruptionSignal(OutText + ' ' + ErrText, Matched) then
    begin
      AError := Format('Corrupção detectada ao testar "%s" (%s): %s', [ExtractFileName(ASrcFbk), Matched, Trim(ErrText + ' ' + OutText)]);
      Exit;
    end;
    if RC <> 0 then
    begin
      AError := Format('Falha no gbak -c em "%s" (código %d, destino: %s): %s', [ExtractFileName(ASrcFbk), RC, TargetFdb, Trim(ErrText + ' ' + OutText)]);
      Exit;
    end;

    FdbSize := GetFileSizeBytes(TempFdb);
    if (not TFile.Exists(TempFdb)) or (FdbSize = 0) then
    begin
      AError := Format('O teste de restauração de "%s" não gerou um .fdb válido.', [ExtractFileName(ASrcFbk)]);
      Exit;
    end;

    AOutInfo := Format('(%.2f MB → %.2f MB restaurado)', [
      FbkSize / (1024 * 1024), FdbSize / (1024 * 1024)
    ]);
    Result := True;
  finally
    SafeRemoveFile(TempFdb);
    if (LockDir <> '') and (LockDir <> ATempDir) then
      SafeRemoveDir(LockDir);
  end;
end;

function IsBackupDbExt(const AExt: string): Boolean;
begin
  Result := SameText(AExt, '.fbk') or SameText(AExt, '.gbak');
end;

procedure AppendRestoreItem(
  var AReport: TRestoreReport;
  const ARelPath, AFolderGroup: string;
  ASizeBytes: Int64;
  AIsDatabase: Boolean
);
var
  Idx: Integer;
begin
  Idx := Length(AReport.Items);
  SetLength(AReport.Items, Idx + 1);
  AReport.Items[Idx].RelPath := ARelPath;
  AReport.Items[Idx].FolderGroup := AFolderGroup;
  AReport.Items[Idx].SizeBytes := ASizeBytes;
  AReport.Items[Idx].IsDatabase := AIsDatabase;
  Inc(AReport.TotalBytes, ASizeBytes);
end;

function ValidateBackupArchive(
  const ASrcPath, AGbakPath, ADbUser, ADbPass: string;
  out AMsg: string
): Boolean;
var
  DummyReport: TRestoreReport;
begin
  Result := ValidateBackupArchiveEx(ASrcPath, AGbakPath, ADbUser, ADbPass, DummyReport, AMsg);
end;

function ValidateBackupArchiveEx(
  const ASrcPath, AGbakPath, ADbUser, ADbPass: string;
  out AReport: TRestoreReport;
  out AMsg: string
): Boolean;
var
  Ext, TempDir, SafeRel, TopFolder, TempFbk, ZipErr, EntryInfo, EntryErr, Details: string;
  Zip: TZipFile;
  EntryStream: TStream;
  OutStream: TFileStream;
  Header: TZipHeader;
  I, EntryCount, TestedDbs: Integer;
  ItemSize: Int64;
  IsDb: Boolean;
begin
  Result := False;
  AMsg := '';
  AReport.SourceFile := ASrcPath;
  AReport.TargetRoot := '';
  AReport.RestoredDbs := 0;
  AReport.RestoredFiles := 0;
  AReport.TotalBytes := 0;
  SetLength(AReport.Items, 0);

  if (ASrcPath = '') or (AGbakPath = '') or (ADbUser = '') or (ADbPass = '') then
  begin
    AMsg := 'Selecione o arquivo de backup, informe o gbak.exe e configure as credenciais Firebird.';
    Exit;
  end;
  if not TFile.Exists(ASrcPath) then
  begin
    AMsg := 'Arquivo não encontrado: ' + ASrcPath;
    Exit;
  end;
  if not TFile.Exists(AGbakPath) then
  begin
    AMsg := 'Utilitário gbak.exe não encontrado: ' + AGbakPath;
    Exit;
  end;

  TempDir := TPath.Combine(TPath.GetTempPath, Format('spu_validate_%d_%d', [GetCurrentProcessId, GetTickCount]));
  Ext := LowerCase(ExtractFileExt(ASrcPath));
  Details := '';
  TestedDbs := 0;

  try
    try
      TDirectory.CreateDirectory(TempDir);
    except
      TempDir := TPath.Combine(GetBkpDir, Format('spu_val_%d_%d', [GetCurrentProcessId, GetTickCount]));
      TDirectory.CreateDirectory(TempDir);
    end;

    if IsBackupDbExt(Ext) then
    begin
      if not TestRestoreSingleFbk(AGbakPath, ASrcPath, TempDir, ADbUser, ADbPass, EntryInfo, EntryErr) then
      begin
        AMsg := 'Backup INVÁLIDO: ' + EntryErr;
        Exit;
      end;
      ItemSize := GetFileSizeBytes(ASrcPath);
      AReport.RestoredDbs := 1;
      AppendRestoreItem(AReport, ExtractFileName(ASrcPath), '(Avulso)', ItemSize, True);
      AMsg := 'Tudo certo com este arquivo!' + sLineBreak +
              'Banco de dados verificado com sucesso:' + sLineBreak +
              '• ' + ExtractFileName(ASrcPath) + ' ' + EntryInfo;
      Exit(True);
    end;

    if Ext <> '.zip' then
    begin
      AMsg := 'Formato inválido. Selecione um arquivo .zip, .fbk ou .gbak.';
      Exit;
    end;

    if not VerifyZipIntegrity(ASrcPath, EntryCount, ZipErr) then
    begin
      AMsg := 'Arquivo ZIP INVÁLIDO: ' + ZipErr;
      Exit;
    end;

    Zip := TZipFile.Create;
    try
      Zip.Open(ASrcPath, zmRead);
      for I := 0 to Zip.FileCount - 1 do
      begin
        if Zip.FileNames[I].Replace('\', '/').EndsWith('/') then
          Continue;
        if not IsPathSafeRelative(Zip.FileNames[I], SafeRel) then
        begin
          AMsg := 'Arquivo ZIP INVÁLIDO: contém caminho não permitido (proteção Zip Slip).';
          Exit;
        end;

        if Pos(PathDelim, SafeRel) > 0 then
          TopFolder := SafeRel.Split([PathDelim])[0]
        else
          TopFolder := '(Raiz)';

        ItemSize := Int64(Zip.FileInfos[I].UncompressedSize);
        IsDb := IsBackupDbExt(ExtractFileExt(SafeRel));

        if IsDb then
        begin
          TempFbk := TPath.Combine(TempDir, Format('val_%d_%s', [I, ExtractFileName(SafeRel)]));
          Zip.Read(I, EntryStream, Header);
          try
            OutStream := TFileStream.Create(TempFbk, fmCreate);
            try
              OutStream.CopyFrom(EntryStream, 0);
            finally
              OutStream.Free;
            end;
          finally
            EntryStream.Free;
          end;

          try
            if not TestRestoreSingleFbk(AGbakPath, TempFbk, TempDir, ADbUser, ADbPass, EntryInfo, EntryErr) then
            begin
              AMsg := Format('Backup INVÁLIDO no banco "%s": %s', [SafeRel, EntryErr]);
              Exit;
            end;
            Details := Details + sLineBreak + '• ' + SafeRel + ' ' + EntryInfo;
            Inc(TestedDbs);
            Inc(AReport.RestoredDbs);
            AppendRestoreItem(AReport, SafeRel, TopFolder, ItemSize, True);
          finally
            SafeRemoveFile(TempFbk);
          end;
        end
        else
        begin
          Inc(AReport.RestoredFiles);
          AppendRestoreItem(AReport, SafeRel, TopFolder, ItemSize, False);
        end;
      end;
    finally
      Zip.Free;
    end;

    if TestedDbs = 0 then
    begin
      AMsg := Format('ZIP íntegro (%d itens), mas nenhum banco (.fbk/.gbak) foi encontrado para verificação.', [EntryCount]);
      Exit(False);
    end;

    AMsg := Format(
      'Arquivo íntegro (%d itens) e %d banco(s) verificado(s) com sucesso:%s',
      [EntryCount, TestedDbs, Details]
    );
    Result := True;
  finally
    SafeRemoveDir(TempDir);
  end;
end;

function PerformRestore(
  const ASrcPath, ARootDir, AGbakPath, ADbUser, ADbPass: string;
  out AMsg: string
): Boolean;
var
  DummyReport: TRestoreReport;
begin
  Result := PerformRestoreEx(ASrcPath, ARootDir, AGbakPath, ADbUser, ADbPass, DummyReport, AMsg);
end;

function PerformRestoreEx(
  const ASrcPath, ARootDir, AGbakPath, ADbUser, ADbPass: string;
  out AReport: TRestoreReport;
  out AMsg: string
): Boolean;
var
  RootFull, TempRestoreDir, SafeRel, TargetFull, TopFolder, FirstSeg, RelDbPath, TargetDbFull: string;
  Ext, Err: string;
  Zip: TZipFile;
  I: Integer;
  FSize: Int64;
  EntryStream: TStream;
  OutStream: TFileStream;
  Header: TZipHeader;
  IsStructuredZip: Boolean;
begin
  Result := False;
  AMsg := '';
  AReport.SourceFile := ASrcPath;
  AReport.TargetRoot := ARootDir;
  AReport.RestoredDbs := 0;
  AReport.RestoredFiles := 0;
  AReport.TotalBytes := 0;
  SetLength(AReport.Items, 0);

  if (ASrcPath = '') or (ARootDir = '') or (AGbakPath = '') or (ADbUser = '') or (ADbPass = '') then
  begin
    AMsg := 'Arquivo de origem, pasta raiz, gbak.exe e credenciais devem estar preenchidos.';
    Exit;
  end;

  if not TFile.Exists(ASrcPath) then
  begin
    AMsg := 'Arquivo de origem não encontrado: ' + ASrcPath;
    Exit;
  end;

  if not TFile.Exists(AGbakPath) then
  begin
    AMsg := 'Utilitário gbak.exe não encontrado: ' + AGbakPath;
    Exit;
  end;

  RootFull := IncludeTrailingPathDelimiter(TPath.GetFullPath(ARootDir));
  AReport.TargetRoot := RootFull;
  Ext := LowerCase(ExtractFileExt(ASrcPath));

  if IsBackupDbExt(Ext) then
  begin
    TargetFull := TPath.Combine(TPath.Combine(RootFull, 'BD'), 'SYNDPONTO.FDB');
    if not RestoreSingleGbak(AGbakPath, ASrcPath, TargetFull, ADbUser, ADbPass, Err) then
    begin
      AMsg := Err;
      Exit;
    end;
    FSize := GetFileSizeBytes(TargetFull);
    AReport.RestoredDbs := 1;
    AppendRestoreItem(AReport, 'BD\SYNDPONTO.FDB', 'BD', FSize, True);
    AMsg := 'Restauração concluída com sucesso:' + sLineBreak + TargetFull;
    Exit(True);
  end;

  if Ext <> '.zip' then
  begin
    AMsg := 'Formato inválido. Selecione um arquivo .zip, .fbk ou .gbak.';
    Exit;
  end;

  CleanupOrphanRestoreDirs;
  TempRestoreDir := TPath.Combine(TPath.GetTempPath, Format('spu_restore_%d_%d', [GetCurrentProcessId, GetTickCount]));

  try
    TDirectory.CreateDirectory(TempRestoreDir);

    Zip := TZipFile.Create;
    try
      Zip.Open(ASrcPath, zmRead);

      IsStructuredZip := False;
      for I := 0 to Zip.FileCount - 1 do
      begin
        if not IsPathSafeRelative(Zip.FileNames[I], SafeRel) then
          Continue;
        FirstSeg := SafeRel.Split([PathDelim])[0];
        if SameText(FirstSeg, 'BD') or
           SameText(FirstSeg, 'ServidorNotaFiscal') or
           SameText(FirstSeg, 'Relatorio') or
           SameText(FirstSeg, 'RelatorioPersonalizado') or
           SameText(FirstSeg, 'CTeMDFe') then
        begin
          IsStructuredZip := True;
          Break;
        end;
      end;

      for I := 0 to Zip.FileCount - 1 do
      begin
        if Zip.FileNames[I].Replace('\', '/').EndsWith('/') then
          Continue;

        if not IsPathSafeRelative(Zip.FileNames[I], SafeRel) then
        begin
          AMsg := 'Arquivo ZIP inválido: contém caminho não permitido (proteção Zip Slip).';
          Exit;
        end;

        TopFolder := SafeRel.Split([PathDelim])[0];

        if IsStructuredZip then
        begin
          if SameText(TopFolder, 'Debug') or
             SameText(TopFolder, 'Historico') or
             SameText(TopFolder, LOGS_FOLDER_NAME) or
             SameText(TopFolder, 'historico_autobkp') or
             SameText(TopFolder, 'LogPdv') then
            Continue;
          // Ignora arquivo informativo solto na raiz (ex.: Versao_SyndPonto_*.txt)
          if (Pos(PathDelim, SafeRel) = 0) then
            Continue;

          if IsBackupDbExt(ExtractFileExt(SafeRel)) and
             (SameText(TopFolder, 'BD') or SameText(TopFolder, 'ServidorNotaFiscal')) then
          begin
            TargetFull := TPath.GetFullPath(TPath.Combine(TempRestoreDir, ExtractFileName(SafeRel)));
            Zip.Read(I, EntryStream, Header);
            try
              OutStream := TFileStream.Create(TargetFull, fmCreate);
              try
                OutStream.CopyFrom(EntryStream, 0);
              finally
                OutStream.Free;
              end;
            finally
              EntryStream.Free;
            end;

            RelDbPath := TPath.ChangeExtension(SafeRel, '.fdb');
            TargetDbFull := TPath.GetFullPath(TPath.Combine(RootFull, RelDbPath));
            if not RestoreSingleGbak(
              AGbakPath,
              TargetFull,
              TargetDbFull,
              ADbUser,
              ADbPass,
              Err
            ) then
            begin
              AMsg := Err;
              Exit;
            end;
            SafeRemoveFile(TargetFull);
            FSize := GetFileSizeBytes(TargetDbFull);
            Inc(AReport.RestoredDbs);
            AppendRestoreItem(AReport, RelDbPath, TopFolder, FSize, True);
          end
          else
          begin
            TargetFull := TPath.GetFullPath(TPath.Combine(RootFull, SafeRel));
            if not TargetFull.StartsWith(RootFull, True) then
            begin
              AMsg := 'Arquivo ZIP inválido: destino fora da pasta do sistema.';
              Exit;
            end;
            if not TDirectory.Exists(ExtractFileDir(TargetFull)) then
              TDirectory.CreateDirectory(ExtractFileDir(TargetFull));

            Zip.Read(I, EntryStream, Header);
            try
              OutStream := TFileStream.Create(TargetFull, fmCreate);
              try
                OutStream.CopyFrom(EntryStream, 0);
              finally
                OutStream.Free;
              end;
            finally
              EntryStream.Free;
            end;
            FSize := GetFileSizeBytes(TargetFull);
            Inc(AReport.RestoredFiles);
            AppendRestoreItem(AReport, SafeRel, TopFolder, FSize, False);
          end;
        end
        else
        begin
          if IsBackupDbExt(ExtractFileExt(SafeRel)) then
          begin
            TargetFull := TPath.GetFullPath(TPath.Combine(TempRestoreDir, ExtractFileName(SafeRel)));
            Zip.Read(I, EntryStream, Header);
            try
              OutStream := TFileStream.Create(TargetFull, fmCreate);
              try
                OutStream.CopyFrom(EntryStream, 0);
              finally
                OutStream.Free;
              end;
            finally
              EntryStream.Free;
            end;

            TargetDbFull := TPath.Combine(TPath.Combine(RootFull, 'BD'), 'SYNDPONTO.FDB');
            if not RestoreSingleGbak(
              AGbakPath,
              TargetFull,
              TargetDbFull,
              ADbUser,
              ADbPass,
              Err
            ) then
            begin
              AMsg := Err;
              Exit;
            end;
            FSize := GetFileSizeBytes(TargetDbFull);
            Inc(AReport.RestoredDbs);
            AppendRestoreItem(AReport, 'BD\SYNDPONTO.FDB', 'BD', FSize, True);
            Break;
          end;
        end;
      end;
    finally
      Zip.Free;
    end;

    if (AReport.RestoredDbs = 0) and (AReport.RestoredFiles = 0) then
    begin
      AMsg := 'Nenhum arquivo válido encontrado dentro do ZIP para restaurar.';
      Exit;
    end;

    AMsg := Format(
      'Restauração concluída com sucesso em %s!%sBancos restaurados: %d  |  Arquivos restaurados: %d',
      [RootFull, sLineBreak, AReport.RestoredDbs, AReport.RestoredFiles]
    );
    Result := True;
  finally
    SafeRemoveDir(TempRestoreDir);
  end;
end;

end.
