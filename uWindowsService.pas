unit uWindowsService;

{
  Serviço Windows nativo (Winapi.WinSvc) embutido no próprio executável (--service),
  permitindo apenas 1 arquivo .exe standalone na máquina do cliente (Win32 e Win64).

  - Nome padrão do serviço: AutoBackupSyndPonto (editável pelo usuário).
  - Descrição no services.msc: Serviço automático de backup e proteção do banco de dados do sistema SyndPonto.
  - Monitora HistoricoAutoBKP\BKPAGENDA.INI a cada 15 segundos (dias/horários alteram sem reiniciar).
  - Executa RunBackgroundJob (headless, Mutex, DPAPI/embutido, SMTP) no horário marcado.
  - Também aceita disparo imediato via arquivo BKP\Message\backup-imediato.syn.
}

interface

uses
  Winapi.Windows,
  Winapi.WinSvc,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.SyncObjs,
  System.IniFiles,
  System.DateUtils,
  System.RegularExpressions,
  uServiceManager;

const
  DEFAULT_BACKUP_SERVICE_NAME = 'AutoBackupSyndPonto';
  DEFAULT_BACKUP_SERVICE_DISPLAY = 'AutoBackup SyndPonto';
  DEFAULT_BACKUP_SERVICE_DESC =
    'Serviço automático de backup e proteção do banco de dados do sistema SyndPonto.';

function ValidateBackupServiceName(const AName: string; out AError: string): Boolean;
function GetBackupServiceDisplayName(const AServiceName: string): string;
function LoadBackupServiceName: string;
procedure SaveBackupServiceName(const AServiceName: string);

function QueryBackupServiceState(const AServiceName: string): TServiceRunState;
function InstallAndStartBackupService(const AServiceName: string; out AMessage: string): Boolean;
function StopBackupService(const AServiceName: string; out AMessage: string): Boolean;
function UninstallBackupService(const AServiceName: string; out AMessage: string): Boolean;

// Ponto de entrada chamado por SyndPontoUtils.dpr quando iniciado com --service
procedure RunWindowsBackupService;

implementation

uses
  uLogger,
  uConfig,
  uProcessRunner,
  uBackgroundJob,
  uTaskScheduler;

const
  POLL_INTERVAL_MS = 15000;

var
  GServiceName: string = DEFAULT_BACKUP_SERVICE_NAME;
  GStatusHandle: SERVICE_STATUS_HANDLE = 0;
  GServiceStatus: SERVICE_STATUS;
  GStopEvent: TEvent = nil;
  GWorkerRunning: Integer = 0;

function ValidateBackupServiceName(const AName: string; out AError: string): Boolean;
var
  S: string;
begin
  Result := False;
  AError := '';
  S := Trim(AName);
  if S = '' then
  begin
    AError := 'Informe um nome para o serviço Windows (ex.: AutoBackupSyndPonto).';
    Exit;
  end;
  if not TRegEx.IsMatch(S, '^[A-Za-z0-9_-]{1,64}$') then
  begin
    AError := 'O nome do serviço deve conter apenas letras, números, "_" ou "-" (sem espaços, até 64 caracteres).';
    Exit;
  end;
  Result := True;
end;

function GetBackupServiceDisplayName(const AServiceName: string): string;
var
  S: string;
begin
  S := Trim(AServiceName);
  if SameText(S, DEFAULT_BACKUP_SERVICE_NAME) or (S = '') then
    Result := DEFAULT_BACKUP_SERVICE_DISPLAY
  else
    Result := S;
end;

function LoadBackupServiceName: string;
var
  CfgPath, S: string;
  Ini: TMemIniFile;
begin
  Result := DEFAULT_BACKUP_SERVICE_NAME;
  CfgPath := GetConfigFilePath;
  if not TFile.Exists(CfgPath) then
    Exit;
  try
    Ini := TMemIniFile.Create(CfgPath, TEncoding.UTF8);
    try
      S := Trim(Ini.ReadString('SYNDATA', 'SERVICO_WINDOWS', ''));
      if (S <> '') and TRegEx.IsMatch(S, '^[A-Za-z0-9_-]{1,64}$') then
        Result := S;
    finally
      Ini.Free;
    end;
  except
    Result := DEFAULT_BACKUP_SERVICE_NAME;
  end;
end;

procedure SaveBackupServiceName(const AServiceName: string);
var
  BkpDir, CfgPath, CleanName: string;
  Ini: TMemIniFile;
begin
  CleanName := Trim(AServiceName);
  if CleanName = '' then
    CleanName := DEFAULT_BACKUP_SERVICE_NAME;

  BkpDir := GetBkpDir;
  if not TDirectory.Exists(BkpDir) then
    TDirectory.CreateDirectory(BkpDir);

  CfgPath := GetConfigFilePath;
  Ini := TMemIniFile.Create(CfgPath, TEncoding.UTF8);
  try
    Ini.WriteString('SYNDATA', 'SERVICO_WINDOWS', CleanName);
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
  ApplyRestrictedAcl(CfgPath, False);
end;

function QueryBackupServiceState(const AServiceName: string): TServiceRunState;
begin
  Result := QueryServiceState(Trim(AServiceName));
end;

function WaitForBackupServiceState(
  const AServiceName: string;
  ATarget: TServiceRunState;
  AMaxSeconds: Integer
): Boolean;
var
  I: Integer;
begin
  for I := 1 to AMaxSeconds do
  begin
    if QueryServiceState(AServiceName) = ATarget then
      Exit(True);
    Sleep(1000);
  end;
  Result := (QueryServiceState(AServiceName) = ATarget);
end;

function ConfigureServiceMetadataAndRecovery(
  const AServiceName, ABinPath, ADisplayName: string;
  out AError: string
): Boolean;
var
  OutText, ErrText: string;
  TimedOut: Boolean;
  RC: DWORD;
begin
  Result := False;
  AError := '';

  RC := RunProcessBounded(
    Format(
      'sc config "%s" binPath= "%s" start= auto obj= LocalSystem DisplayName= "%s"',
      [AServiceName, ABinPath, ADisplayName]
    ),
    nil, 15000, OutText, ErrText, TimedOut, True
  );
  if TimedOut or (RC <> 0) then
  begin
    AError := Format('Falha ao configurar o serviço "%s": %s %s', [AServiceName, Trim(OutText), Trim(ErrText)]);
    Exit;
  end;

  RunProcessBounded(
    Format('sc description "%s" "%s"', [AServiceName, DEFAULT_BACKUP_SERVICE_DESC]),
    nil, 10000, OutText, ErrText, TimedOut, True
  );

  RunProcessBounded(
    Format('sc failure "%s" reset= 86400 actions= restart/60000/restart/60000/restart/120000', [AServiceName]),
    nil, 10000, OutText, ErrText, TimedOut, True
  );

  Result := True;
end;

function InstallAndStartBackupService(const AServiceName: string; out AMessage: string): Boolean;
var
  CleanName, ExePath, BinPath, DisplayName, OutText, ErrText, Err: string;
  TimedOut: Boolean;
  RC: DWORD;
  State: TServiceRunState;
begin
  Result := False;
  AMessage := '';
  CleanName := Trim(AServiceName);

  if not ValidateBackupServiceName(CleanName, Err) then
  begin
    AMessage := Err;
    Exit;
  end;

  ExePath := ParamStr(0);
  // Aspas escapadas exigidas pelo sc.exe quando o caminho possui espaços
  BinPath := Format('\"%s\" --service \"%s\"', [ExePath, CleanName]);
  DisplayName := GetBackupServiceDisplayName(CleanName);

  // Remove tarefas antigas do Agendador para evitar backup duplicado
  try
    RemoveWindowsSchedules(GetInstancePrefix);
  except
  end;

  State := QueryServiceState(CleanName);
  if State = srsNotInstalled then
  begin
    RC := RunProcessBounded(
      Format(
        'sc create "%s" binPath= "%s" start= auto obj= LocalSystem DisplayName= "%s"',
        [CleanName, BinPath, DisplayName]
      ),
      nil, 20000, OutText, ErrText, TimedOut, True
    );
    if TimedOut or (RC <> 0) then
    begin
      AMessage := Format('Falha ao criar o serviço "%s": %s %s', [CleanName, Trim(OutText), Trim(ErrText)]);
      Exit;
    end;
  end;

  if not ConfigureServiceMetadataAndRecovery(CleanName, BinPath, DisplayName, Err) then
  begin
    AMessage := Err;
    Exit;
  end;

  SaveBackupServiceName(CleanName);

  if QueryServiceState(CleanName) = srsRunning then
  begin
    AMessage := Format('Serviço "%s" atualizado e já está em execução.', [CleanName]);
    LogEvent(AMessage, 'INFO');
    Exit(True);
  end;

  RunProcessBounded(Format('sc start "%s"', [CleanName]), nil, 20000, OutText, ErrText, TimedOut, True);
  if WaitForBackupServiceState(CleanName, srsRunning, 10) then
  begin
    AMessage := Format('Serviço Windows "%s" instalado e iniciado com sucesso!', [CleanName]);
    LogEvent(AMessage, 'INFO');
    Result := True;
  end
  else
    AMessage := Format('Serviço "%s" criado, mas falhou ao iniciar: %s %s', [CleanName, Trim(OutText), Trim(ErrText)]);
end;

function StopBackupService(const AServiceName: string; out AMessage: string): Boolean;
var
  CleanName, OutText, ErrText: string;
  TimedOut: Boolean;
  State: TServiceRunState;
begin
  Result := False;
  AMessage := '';
  CleanName := Trim(AServiceName);

  State := QueryServiceState(CleanName);
  if State = srsNotInstalled then
  begin
    AMessage := Format('O serviço "%s" não está instalado no Windows.', [CleanName]);
    Exit(True);
  end;
  if State = srsStopped then
  begin
    AMessage := Format('O serviço "%s" já está parado.', [CleanName]);
    Exit(True);
  end;

  RunProcessBounded(Format('sc stop "%s"', [CleanName]), nil, 20000, OutText, ErrText, TimedOut, True);
  if WaitForBackupServiceState(CleanName, srsStopped, 15) then
  begin
    AMessage := Format('Serviço "%s" parado com sucesso.', [CleanName]);
    LogEvent(AMessage, 'INFO');
    Result := True;
  end
  else
    AMessage := Format('Não foi possível parar o serviço "%s": %s %s', [CleanName, Trim(OutText), Trim(ErrText)]);
end;

function UninstallBackupService(const AServiceName: string; out AMessage: string): Boolean;
var
  CleanName, OutText, ErrText, StopMsg: string;
  TimedOut: Boolean;
begin
  Result := False;
  AMessage := '';
  CleanName := Trim(AServiceName);

  if QueryServiceState(CleanName) = srsNotInstalled then
  begin
    AMessage := Format('O serviço "%s" não está instalado.', [CleanName]);
    Exit(True);
  end;

  if QueryServiceState(CleanName) = srsRunning then
    StopBackupService(CleanName, StopMsg);

  RunProcessBounded(Format('sc delete "%s"', [CleanName]), nil, 15000, OutText, ErrText, TimedOut, True);
  if WaitForBackupServiceState(CleanName, srsNotInstalled, 8) then
  begin
    AMessage := Format('Serviço "%s" removido do Windows com sucesso.', [CleanName]);
    LogEvent(AMessage, 'INFO');
    Result := True;
  end
  else
    AMessage := Format('Falha ao remover o serviço "%s": %s %s', [CleanName, Trim(OutText), Trim(ErrText)]);
end;

{ ====== Runtime do Serviço Windows (SCM) ====== }

procedure ReportStatus(ACurrentState, AWin32ExitCode, AWaitHintMs: DWORD);
begin
  if GStatusHandle = 0 then
    Exit;

  GServiceStatus.dwServiceType := SERVICE_WIN32_OWN_PROCESS;
  GServiceStatus.dwCurrentState := ACurrentState;
  GServiceStatus.dwWin32ExitCode := AWin32ExitCode;
  GServiceStatus.dwServiceSpecificExitCode := 0;
  GServiceStatus.dwWaitHint := AWaitHintMs;

  if ACurrentState = SERVICE_START_PENDING then
    GServiceStatus.dwControlsAccepted := 0
  else
    GServiceStatus.dwControlsAccepted := SERVICE_ACCEPT_STOP or SERVICE_ACCEPT_SHUTDOWN;

  if (ACurrentState = SERVICE_RUNNING) or (ACurrentState = SERVICE_STOPPED) then
    GServiceStatus.dwCheckPoint := 0
  else
    Inc(GServiceStatus.dwCheckPoint);

  SetServiceStatus(GStatusHandle, GServiceStatus);
end;

procedure ServiceCtrlHandler(dwControl: DWORD); stdcall;
begin
  case dwControl of
    SERVICE_CONTROL_STOP,
    SERVICE_CONTROL_SHUTDOWN:
      begin
        ReportStatus(SERVICE_STOP_PENDING, NO_ERROR, 15000);
        if GStopEvent <> nil then
          GStopEvent.SetEvent;
      end;
    SERVICE_CONTROL_INTERROGATE:
      SetServiceStatus(GStatusHandle, GServiceStatus);
  end;
end;

procedure LaunchBackupWorker;
begin
  if InterlockedCompareExchange(GWorkerRunning, 1, 0) <> 0 then
    Exit;

  TThread.CreateAnonymousThread(
    procedure
    begin
      try
        RunBackgroundJob;
      except
        on E: Exception do
          LogEvent('Exceção no serviço de backup: ' + E.Message, 'ERRO');
      end;
      InterlockedExchange(GWorkerRunning, 0);
    end
  ).Start;
end;

procedure ConsumeImmediateTriggerIfExists(out ATriggered: Boolean);
var
  TrigFile: string;
begin
  ATriggered := False;
  TrigFile := GetImmediateTriggerFile;
  if TFile.Exists(TrigFile) then
  begin
    try
      TFile.Delete(TrigFile);
      ATriggered := True;
    except
    end;
  end;
end;

procedure ServiceMain(dwNumServicesArgs: DWORD; lpServiceArgVectors: PLPWSTR); stdcall;
var
  Cfg: TAppConfig;
  Migrated, Triggered: Boolean;
  LastSlot, CurSlot: string;
  DayIdx, HourIdx, WaitMs, I: Integer;
  NowDt: TDateTime;
begin
  ZeroMemory(@GServiceStatus, SizeOf(GServiceStatus));
  GStatusHandle := RegisterServiceCtrlHandlerW(PWideChar(GServiceName), @ServiceCtrlHandler);
  if GStatusHandle = 0 then
    Exit;

  ReportStatus(SERVICE_START_PENDING, NO_ERROR, 10000);
  GStopEvent := TEvent.Create(nil, True, False, '');
  try
    ReportStatus(SERVICE_RUNNING, NO_ERROR, 0);
    LogEvent(Format('Serviço Windows "%s" iniciado.', [GServiceName]), 'INFO');

    // Atraso inicial configurável (IniciarBackupSeg) ao subir o Windows
    Cfg := LoadAppConfig(Migrated);
    if Cfg.IniciarBackupSeg > 0 then
    begin
      WaitMs := Cfg.IniciarBackupSeg * 1000;
      if GStopEvent.WaitFor(WaitMs) = wrSignaled then
        Exit;
    end;

    LastSlot := '';
    while GStopEvent.WaitFor(POLL_INTERVAL_MS) = wrTimeout do
    begin
      try
        // 1. Disparo imediato por arquivo IPC (BKP\Message\backup-imediato.syn)
        ConsumeImmediateTriggerIfExists(Triggered);
        if Triggered then
        begin
          LogEvent('Gatilho imediato recebido pelo serviço Windows.', 'INFO');
          LaunchBackupWorker;
          Continue;
        end;

        // 2. Recarrega HistoricoAutoBKP\BKPAGENDA.INI dinamicamente (sem reiniciar o serviço)
        Cfg := LoadAppConfig(Migrated);
        NowDt := Now;
        DayIdx := DayOfWeek(NowDt) - 1;   // Delphi: 1=Domingo..7=Sábado -> 0..6
        HourIdx := HourOf(NowDt);         // 0..23
        if (DayIdx < 0) or (DayIdx > 6) or (HourIdx < 0) or (HourIdx > 23) then
          Continue;

        if Cfg.DiasMarcados[DayIdx] and Cfg.HorariosMarcados[HourIdx] then
        begin
          CurSlot := FormatDateTime('yyyymmdd_hh', NowDt);
          if CurSlot <> LastSlot then
          begin
            LastSlot := CurSlot;
            LogEvent(Format('Horário agendado atingido (%s) — iniciando backup automático.', [FormatDateTime('dd/mm/yyyy hh:nn', NowDt)]), 'INFO');
            LaunchBackupWorker;
          end;
        end;
      except
        on E: Exception do
          LogEvent('Aviso no loop do serviço Windows: ' + E.Message, 'WARN');
      end;
    end;

    // Aguarda encerramento suave de worker se estiver rodando (até 10 s)
    for I := 1 to 20 do
    begin
      if InterlockedCompareExchange(GWorkerRunning, 0, 0) = 0 then
        Break;
      Sleep(500);
    end;

    LogEvent(Format('Serviço Windows "%s" parado.', [GServiceName]), 'INFO');
  finally
    ReportStatus(SERVICE_STOPPED, NO_ERROR, 0);
    FreeAndNil(GStopEvent);
  end;
end;

function ReadServiceNameFromCmdLine: string;
var
  I: Integer;
  Arg: string;
begin
  Result := '';
  for I := 1 to ParamCount - 1 do
  begin
    Arg := LowerCase(ParamStr(I));
    if (Arg = '--service') or (Arg = '-service') or (Arg = '/service') then
    begin
      Result := Trim(ParamStr(I + 1));
      Exit;
    end;
  end;
end;

procedure RunWindowsBackupService;
var
  Table: array[0..1] of SERVICE_TABLE_ENTRYW;
  CmdName: string;
begin
  CmdName := ReadServiceNameFromCmdLine;
  if CmdName <> '' then
    GServiceName := CmdName
  else
    GServiceName := LoadBackupServiceName;

  ZeroMemory(@Table, SizeOf(Table));
  Table[0].lpServiceName := PWideChar(GServiceName);
  Table[0].lpServiceProc := @ServiceMain;
  Table[1].lpServiceName := nil;
  Table[1].lpServiceProc := nil;

  if not StartServiceCtrlDispatcherW(LPSERVICE_TABLE_ENTRYW(@Table[0])) then
    LogEvent(Format('Falha em StartServiceCtrlDispatcherW para "%s": %s', [GServiceName, SysErrorMessage(GetLastError)]), 'ERRO');
end;

end.
