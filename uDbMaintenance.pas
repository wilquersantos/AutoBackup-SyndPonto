unit uDbMaintenance;

{
  Rotinas de diagnóstico e manutenção Firebird 3.0 voltadas ao SyndPonto (BD\SYNDPONTO.FDB):
    - Status (gstat -header)
    - Backup manual (.fbk via service_mgr ou arquivo direto, verificando tamanho > 0)
    - Restore manual (.fbk via gbak -R -C)
    - Backup / Restore Com Manutenção:
        cópia de segurança -> gfix -shut single -> -tw all -> -k -> -v -full -i
        -> (-mend se detectar erros) -> -online normal -> gbak -backup -> gbak -R -C
        (renomeia para _COM_ERRO_NAO_UTILIZAR caso o restore falhe)
  Credenciais sempre passadas via variáveis de ambiente ISC_USER / ISC_PASSWORD.
}

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.StrUtils,
  System.IOUtils;

type
  TProgressProc = reference to procedure(const ALine: string);

function GetDefaultSyndPontoDbPath(const ARootDir: string): string;

function RunGstatHeader(
  const AFdbPath, AGbakPath, ADbUser, ADbPass: string;
  out AOutput: string
): Boolean;

function RunManualFbkBackup(
  const AFdbPath, ABkOutDir, AGbakPath: string;
  AFirebirdPort: Integer;
  const ADbUser, ADbPass: string;
  AVerbose: Boolean;
  AOnProgress: TProgressProc;
  out AOutFbk: string;
  out AError: string
): Boolean;

function RunManualFbkRestore(
  const AFbkPath, ADestFdb, AGbakPath: string;
  AFirebirdPort: Integer;
  const ADbUser, ADbPass: string;
  AVerbose: Boolean;
  AOnProgress: TProgressProc;
  out AError: string
): Boolean;

function RunBackupRestoreWithMaintenance(
  const AFdbPath, ABkOutDir, AGbakPath: string;
  AFirebirdPort: Integer;
  const ADbUser, ADbPass: string;
  AVerbose: Boolean;
  AOnProgress: TProgressProc;
  out AError: string
): Boolean;

implementation

uses
  uLogger,
  uProcessRunner;

const
  MAINT_TIMEOUT_MS = 30 * 60 * 1000;
  GSTAT_TIMEOUT_MS = 2 * 60 * 1000;
  CORRUPT_MARKERS: array[0..7] of string = (
    'database file appears corrupt',
    'wrong page type',
    'checksum error',
    'consistency check',
    'can''t continue after bugcheck',
    'is of wrong type',
    'not a data page',
    'error accessing blob'
  );

procedure Emit(const AOnProgress: TProgressProc; const ALine: string);
begin
  LogEvent(ALine, 'INFO');
  if Assigned(AOnProgress) then
    AOnProgress(ALine);
end;

function GetDefaultSyndPontoDbPath(const ARootDir: string): string;
begin
  Result := TPath.Combine(TPath.Combine(ARootDir, 'BD'), 'SYNDPONTO.FDB');
end;

function GetToolPath(const AGbakPath, AToolName: string): string;
begin
  Result := TPath.Combine(ExtractFileDir(AGbakPath), AToolName);
end;

function HasErrorSignal(const AText: string): Boolean;
var
  Low, M: string;
begin
  Low := LowerCase(AText);
  if (Pos('gbak: error:', Low) > 0) or
     (Pos('exiting before completion due to errors', Low) > 0) then
    Exit(True);
  for M in CORRUPT_MARKERS do
    if Pos(M, Low) > 0 then
      Exit(True);
  Result := False;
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

function RunGstatHeader(
  const AFdbPath, AGbakPath, ADbUser, ADbPass: string;
  out AOutput: string
): Boolean;
var
  GstatPath, OutText, ErrText: string;
  RC: DWORD;
  TimedOut: Boolean;
begin
  Result := False;
  AOutput := '';
  if not TFile.Exists(AFdbPath) then
  begin
    AOutput := 'Banco de dados não encontrado: ' + AFdbPath;
    Exit;
  end;
  GstatPath := GetToolPath(AGbakPath, 'gstat.exe');
  if not TFile.Exists(GstatPath) then
  begin
    AOutput := 'Utilitário gstat.exe não encontrado em: ' + ExtractFileDir(AGbakPath);
    Exit;
  end;

  RC := RunProcessBounded(
    Format('"%s" -header "%s"', [GstatPath, AFdbPath]),
    BuildFirebirdEnv(ADbUser, ADbPass),
    GSTAT_TIMEOUT_MS,
    OutText,
    ErrText,
    TimedOut,
    True
  );
  if TimedOut then
  begin
    AOutput := 'Tempo limite atingido ao executar gstat -header.';
    Exit;
  end;
  AOutput := Trim(OutText);
  if Trim(ErrText) <> '' then
    AOutput := AOutput + sLineBreak + Trim(ErrText);
  Result := (RC = 0);
end;

function RunManualFbkBackup(
  const AFdbPath, ABkOutDir, AGbakPath: string;
  AFirebirdPort: Integer;
  const ADbUser, ADbPass: string;
  AVerbose: Boolean;
  AOnProgress: TProgressProc;
  out AOutFbk: string;
  out AError: string
): Boolean;
var
  Stamp, BaseName, Flags, Cmd, OutText, ErrText: string;
  RC: DWORD;
  TimedOut: Boolean;
  FbkSize: Int64;
begin
  Result := False;
  AOutFbk := '';
  AError := '';

  if not TFile.Exists(AFdbPath) then
  begin
    AError := 'Banco de dados não encontrado: ' + AFdbPath;
    Exit;
  end;
  if not TFile.Exists(AGbakPath) then
  begin
    AError := 'Utilitário gbak.exe não encontrado: ' + AGbakPath;
    Exit;
  end;

  if not TDirectory.Exists(ABkOutDir) then
    TDirectory.CreateDirectory(ABkOutDir);

  Stamp := FormatDateTime('dd_mm_yyyy_hh_nn_ss', Now);
  BaseName := TPath.GetFileNameWithoutExtension(AFdbPath);
  AOutFbk := TPath.Combine(ABkOutDir, Format('%s_%s.FBK', [BaseName, Stamp]));

  Flags := IfThen(AVerbose, '-backup -g -VERBINT 100 -Z', '-backup -g -Z');
  Cmd := Format('"%s" %s -se localhost/%d:service_mgr "%s" "%s"', [
    AGbakPath, Flags, AFirebirdPort, AFdbPath, AOutFbk
  ]);

  Emit(AOnProgress, '### Realizando o Backup (.fbk) ###');
  Emit(AOnProgress, 'Origem: ' + AFdbPath);
  Emit(AOnProgress, 'Destino: ' + AOutFbk);

  RC := RunProcessBounded(
    Cmd,
    BuildFirebirdEnv(ADbUser, ADbPass),
    MAINT_TIMEOUT_MS,
    OutText,
    ErrText,
    TimedOut,
    True
  );

  if AVerbose and (Trim(OutText) <> '') then
    Emit(AOnProgress, Trim(OutText));

  if TimedOut then
  begin
    AError := 'Tempo limite excedido ao executar gbak.';
    Exit;
  end;

  if HasErrorSignal(OutText + ' ' + ErrText) or (RC <> 0) then
  begin
    AError := Format('Falha no gbak (código %d): %s', [RC, Trim(ErrText + ' ' + OutText)]);
    Exit;
  end;

  FbkSize := GetFileSizeBytes(AOutFbk);
  if (not TFile.Exists(AOutFbk)) or (FbkSize = 0) then
  begin
    AError := 'O arquivo .fbk não foi criado ou está vazio (0 bytes).';
    Exit;
  end;

  Emit(AOnProgress, Format('Backup criado com sucesso (%.2f MB): %s', [FbkSize / (1024 * 1024), AOutFbk]));
  Result := True;
end;

function RunManualFbkRestore(
  const AFbkPath, ADestFdb, AGbakPath: string;
  AFirebirdPort: Integer;
  const ADbUser, ADbPass: string;
  AVerbose: Boolean;
  AOnProgress: TProgressProc;
  out AError: string
): Boolean;
var
  Flags, Cmd, OutText, ErrText: string;
  RC: DWORD;
  TimedOut: Boolean;
begin
  Result := False;
  AError := '';

  if not TFile.Exists(AFbkPath) then
  begin
    AError := 'Arquivo .fbk não encontrado: ' + AFbkPath;
    Exit;
  end;
  if not TFile.Exists(AGbakPath) then
  begin
    AError := 'Utilitário gbak.exe não encontrado: ' + AGbakPath;
    Exit;
  end;

  Flags := IfThen(AVerbose, '-rep -VERBINT 100 -Z', '-rep -Z');
  Cmd := Format('"%s" %s -se localhost/%d:service_mgr "%s" "%s"', [
    AGbakPath, Flags, AFirebirdPort, AFbkPath, ADestFdb
  ]);

  Emit(AOnProgress, '### Realizando a Restauração ###');
  Emit(AOnProgress, 'Origem: ' + AFbkPath);
  Emit(AOnProgress, 'Destino: ' + ADestFdb);

  RC := RunProcessBounded(
    Cmd,
    BuildFirebirdEnv(ADbUser, ADbPass),
    MAINT_TIMEOUT_MS,
    OutText,
    ErrText,
    TimedOut,
    True
  );

  if AVerbose and (Trim(OutText) <> '') then
    Emit(AOnProgress, Trim(OutText));

  if TimedOut then
  begin
    AError := 'Tempo limite excedido ao restaurar com gbak.';
    Exit;
  end;

  if HasErrorSignal(OutText + ' ' + ErrText) or (RC <> 0) then
  begin
    AError := Format('Falha na restauração (código %d): %s', [RC, Trim(ErrText + ' ' + OutText)]);
    Exit;
  end;

  Emit(AOnProgress, '### Restauração Finalizada com sucesso ###');
  Result := True;
end;

function RunGfixStep(
  const AGfixPath, AArgs, ADbUser, ADbPass, AStepLabel: string;
  AOnProgress: TProgressProc;
  out ACombinedOut: string
): Boolean;
var
  OutText, ErrText: string;
  RC: DWORD;
  TimedOut: Boolean;
begin
  Emit(AOnProgress, '### ' + AStepLabel + ' ###');
  RC := RunProcessBounded(
    Format('"%s" %s', [AGfixPath, AArgs]),
    BuildFirebirdEnv(ADbUser, ADbPass),
    MAINT_TIMEOUT_MS,
    OutText,
    ErrText,
    TimedOut,
    True
  );
  ACombinedOut := Trim(OutText + ' ' + ErrText);
  if (ACombinedOut <> '') then
    Emit(AOnProgress, ACombinedOut);
  Result := (not TimedOut) and (RC = 0);
end;

function RunBackupRestoreWithMaintenance(
  const AFdbPath, ABkOutDir, AGbakPath: string;
  AFirebirdPort: Integer;
  const ADbUser, ADbPass: string;
  AVerbose: Boolean;
  AOnProgress: TProgressProc;
  out AError: string
): Boolean;
var
  GfixPath, Stamp, SafetyCopy, OutFbk, StepOut, BrokenPath, RestoreErr: string;
begin
  Result := False;
  AError := '';

  if not TFile.Exists(AFdbPath) then
  begin
    AError := 'Banco de dados não encontrado: ' + AFdbPath;
    Exit;
  end;

  GfixPath := GetToolPath(AGbakPath, 'gfix.exe');
  if not TFile.Exists(GfixPath) then
  begin
    AError := 'Utilitário gfix.exe não encontrado em: ' + ExtractFileDir(AGbakPath);
    Exit;
  end;

  Stamp := FormatDateTime('dd_mm_yyyy_hh_nn_ss', Now);
  SafetyCopy := TPath.Combine(
    ExtractFileDir(AFdbPath),
    Format('%s_BACKUP_%s.FDB', [TPath.GetFileNameWithoutExtension(AFdbPath), Stamp])
  );

  Emit(AOnProgress, 'Criando cópia de segurança antes da manutenção: ' + SafetyCopy);
  if not CopyFileW(PChar(AFdbPath), PChar(SafetyCopy), False) then
  begin
    AError := Format('Não foi possível criar cópia de segurança "%s": %s', [SafetyCopy, SysErrorMessage(GetLastError)]);
    Exit;
  end;

  // Sequência gfix alinhada ao SyndataUtils.exe (com credenciais em env, nunca na CLI)
  RunGfixStep(GfixPath, Format('-shut single -force 0 "%s"', [AFdbPath]), ADbUser, ADbPass, 'Manutenção - Etapa 1/6 (shutdown single)', AOnProgress, StepOut);
  try
    RunGfixStep(GfixPath, Format('-tw all "%s"', [AFdbPath]), ADbUser, ADbPass, 'Manutenção - Etapa 2/6 (gfix -tw all)', AOnProgress, StepOut);
    RunGfixStep(GfixPath, Format('-k "%s"', [AFdbPath]), ADbUser, ADbPass, 'Manutenção - Etapa 3/6 (gfix -k)', AOnProgress, StepOut);
    RunGfixStep(GfixPath, Format('-v -full -i "%s"', [AFdbPath]), ADbUser, ADbPass, 'Manutenção - Etapa 4/6 (gfix -v -full -i)', AOnProgress, StepOut);

    if (Pos('errors:', LowerCase(StepOut)) > 0) or HasErrorSignal(StepOut) then
      RunGfixStep(GfixPath, Format('-mend -full -i "%s"', [AFdbPath]), ADbUser, ADbPass, 'Manutenção - Etapa 5/6 (gfix -mend -full -i)', AOnProgress, StepOut)
    else
      Emit(AOnProgress, 'Etapa 5/6 (gfix -mend): nenhum erro estrutural detectado.');
  finally
    RunGfixStep(GfixPath, Format('-online normal "%s"', [AFdbPath]), ADbUser, ADbPass, 'Manutenção - Etapa 6/6 (online normal)', AOnProgress, StepOut);
  end;

  if not RunManualFbkBackup(AFdbPath, ABkOutDir, AGbakPath, AFirebirdPort, ADbUser, ADbPass, AVerbose, AOnProgress, OutFbk, AError) then
  begin
    AError := 'Backup após manutenção falhou. Cópia de segurança mantida em: ' + SafetyCopy + sLineBreak + AError;
    Exit;
  end;

  if not RunManualFbkRestore(OutFbk, AFdbPath, AGbakPath, AFirebirdPort, ADbUser, ADbPass, AVerbose, AOnProgress, RestoreErr) then
  begin
    BrokenPath := TPath.Combine(
      ExtractFileDir(AFdbPath),
      Format('%s_COM_ERRO_NAO_UTILIZAR_%s.FDB', [TPath.GetFileNameWithoutExtension(AFdbPath), Stamp])
    );
    try
      if TFile.Exists(AFdbPath) then
        TFile.Move(AFdbPath, BrokenPath);
    except
    end;
    AError := Format(
      'ATENÇÃO: falha na restauração. O arquivo pode conter erros (%s).%sRestaure manualmente a cópia de segurança:%s%s%sDetalhes: %s',
      [BrokenPath, sLineBreak, sLineBreak, SafetyCopy, sLineBreak, RestoreErr]
    );
    Exit;
  end;

  Emit(AOnProgress, '### Backup / Restore Com Manutenção finalizado ###');
  Result := True;
end;

end.
