unit uServiceManager;

{
  Gerenciador de serviços Windows e diagnóstico de portas para o ecossistema SyndPonto:
    1. Firebird 3.0 (32/64 bits, porta padrão 3041, instsvc.exe + firebird.conf)
    2. Serviço SyndPonto (WebServiceSyndPontoSRV.exe, porta padrão 8383)
    3. SyndPonto AFD/AEJ (PrjDDServicos.exe / DDServicos)
    4. Serviço de Backup (tarefa agendada --background via uTaskScheduler)

  Configurações:
    - Grava/lê SyndPontoUtils.ini (sempre em texto limpo UTF-8).
    - Lê Config.ini apenas em modo somente-leitura (exibe endereço/porta do servidor se legível).
    - Se CUPOM.DLL estiver em formato INI texto plano, permite leitura/sincronização opcional;
      nunca sobrescreve arquivos binários/criptografados.
}

interface

uses
  Winapi.Windows,
  Winapi.WinSvc,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.IniFiles,
  System.RegularExpressions;

const
  DEFAULT_FB_SERVICE_NAME = 'Firebird_SYNDATA';
  DEFAULT_FB_PORT = 3041;

  DEFAULT_SYNDPONTO_SERVICE_PREFIX = 'SrvWebServiceSyndPonto';
  DEFAULT_SYNDPONTO_EXE = 'WebServiceSyndPontoSRV.exe';
  DEFAULT_SYNDPONTO_PORT = 8383;

  DEFAULT_AFD_SERVICE_NAME = 'DDServicos';
  DEFAULT_AFD_EXE = 'PrjDDServicos.exe';

type
  TServiceRunState = (
    srsNotInstalled,
    srsStopped,
    srsRunning,
    srsPending,
    srsUnknown
  );

  TServiceSettings = record
    FirebirdServiceName: string;
    FirebirdPort: Integer;
    FirebirdArch: string;          // '32' ou '64'
    SyndPontoServiceSuffix: string;
    SyndPontoPort: Integer;
    AfdServiceName: string;
  end;

  TPortStatus = record
    Port: Integer;
    InUse: Boolean;
    Pid: string;
    ProcessName: string;
  end;

function GetUtilsIniPath: string;
function DefaultServiceSettings: TServiceSettings;
function LoadServiceSettings: TServiceSettings;
procedure SaveServiceSettings(const ASettings: TServiceSettings);

function GetFullSyndPontoServiceName(const ASuffix: string): string;
function IsValidServiceSuffix(const ASuffix: string): Boolean;
function ValidatePortText(const AText: string; out APort: Integer; out AError: string): Boolean;

function QueryServiceState(const AServiceName: string): TServiceRunState;
function ServiceStateToText(AState: TServiceRunState): string;

function ResolveFirebirdDir(const ARootDir, AArch: string): string;
function DetectFirebirdArchConflicts(const ARootDir, ATargetArch: string): string;
function ReadFirebirdConfPort(const AFirebirdDir: string; out APort: Integer): Boolean;
function UpdateFirebirdConfPort(const AFirebirdDir: string; ANewPort: Integer; out AError: string): Boolean;

function CheckTcpPort(APort: Integer): TPortStatus;
function ReadClientConfigSummary(const ARootDir: string): string;
function IsPlainTextIniFile(const AFilePath: string): Boolean;
procedure TrySyncPlainCupomDll(const ARootDir: string; const ASettings: TServiceSettings);

// Operações Firebird
function InstallFirebirdService(
  const ARootDir, AServiceName, AArch: string;
  APort: Integer;
  out AMessage: string
): Boolean;
function StartFirebirdService(const ARootDir, AServiceName, AArch: string; out AMessage: string): Boolean;
function StopFirebirdService(const ARootDir, AServiceName, AArch: string; out AMessage: string): Boolean;
function UninstallFirebirdService(const ARootDir, AServiceName, AArch: string; out AMessage: string): Boolean;

// Operações genéricas para executáveis de serviço Syndata (/install /silent, sc.exe)
function InstallGenericService(
  const AExePath, AServiceName, ADepends: string;
  out AMessage: string
): Boolean;
function StartGenericService(const AServiceName: string; out AMessage: string): Boolean;
function StopGenericService(const AServiceName, AExeName: string; out AMessage: string): Boolean;
function UninstallGenericService(const AExePath, AServiceName, AExeName: string; out AMessage: string): Boolean;

implementation

uses
  uLogger,
  uConfig,
  uProcessRunner;

function GetUtilsIniPath: string;
begin
  Result := TPath.Combine(GetDefaultSystemDir, 'SyndPontoUtils.ini');
end;

function DefaultServiceSettings: TServiceSettings;
begin
  Result.FirebirdServiceName := DEFAULT_FB_SERVICE_NAME;
  Result.FirebirdPort := DEFAULT_FB_PORT;
  Result.FirebirdArch := '64';
  Result.SyndPontoServiceSuffix := '';
  Result.SyndPontoPort := DEFAULT_SYNDPONTO_PORT;
  Result.AfdServiceName := DEFAULT_AFD_SERVICE_NAME;
end;

function IsPlainTextIniFile(const AFilePath: string): Boolean;
var
  FS: TFileStream;
  Buf: TBytes;
  I, ReadLen: Integer;
begin
  Result := False;
  if not TFile.Exists(AFilePath) then
    Exit;
  try
    FS := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
    try
      if (FS.Size = 0) or (FS.Size > 256 * 1024) then
        Exit;
      if FS.Size > 512 then
        ReadLen := 512
      else
        ReadLen := Integer(FS.Size);
      SetLength(Buf, ReadLen);
      FS.ReadBuffer(Buf[0], ReadLen);
    finally
      FS.Free;
    end;
    for I := 0 to High(Buf) do
    begin
      if (Buf[I] < 32) and (Buf[I] <> 9) and (Buf[I] <> 10) and (Buf[I] <> 13) then
        Exit(False);
    end;
    Result := Pos('[', TEncoding.ASCII.GetString(Buf)) > 0;
  except
    Result := False;
  end;
end;

function LoadServiceSettings: TServiceSettings;
var
  IniPath, CupomPath: string;
  Ini: TMemIniFile;
  S: string;
  P: Integer;
begin
  Result := DefaultServiceSettings;
  IniPath := GetUtilsIniPath;
  if TFile.Exists(IniPath) then
  begin
    Ini := TMemIniFile.Create(IniPath, TEncoding.UTF8);
    try
      S := Trim(Ini.ReadString('FIREBIRD', 'NomeServicoFirebird', Result.FirebirdServiceName));
      if S <> '' then
        Result.FirebirdServiceName := S;
      P := Ini.ReadInteger('FIREBIRD', 'Porta', Result.FirebirdPort);
      if (P >= 1) and (P <= 65535) then
        Result.FirebirdPort := P;
      S := Trim(Ini.ReadString('FIREBIRD', 'ArquiteturaFirebird', Result.FirebirdArch));
      if (S = '32') or (S = '64') then
        Result.FirebirdArch := S;

      Result.SyndPontoServiceSuffix := Trim(Ini.ReadString('ServidorSyndPonto', 'NomeServico', ''));
      P := Ini.ReadInteger('ServidorSyndPonto', 'PortaServidor', Result.SyndPontoPort);
      if (P >= 1) and (P <= 65535) then
        Result.SyndPontoPort := P;

      S := Trim(Ini.ReadString('AFD', 'NomeServico', Result.AfdServiceName));
      if S <> '' then
        Result.AfdServiceName := S;
    finally
      Ini.Free;
    end;
    Exit;
  end;

  // Fallback somente-leitura se CUPOM.DLL estiver em formato INI texto plano
  CupomPath := TPath.Combine(GetDefaultSystemDir, 'CUPOM.DLL');
  if IsPlainTextIniFile(CupomPath) then
  begin
    Ini := TMemIniFile.Create(CupomPath, TEncoding.ANSI);
    try
      S := Trim(Ini.ReadString('FIREBIRD', 'NomeServicoFirebird', Result.FirebirdServiceName));
      if S <> '' then
        Result.FirebirdServiceName := S;
      P := Ini.ReadInteger('FIREBIRD', 'Porta', Result.FirebirdPort);
      if (P >= 1) and (P <= 65535) then
        Result.FirebirdPort := P;
      S := Trim(Ini.ReadString('FIREBIRD', 'ArquiteturaFirebird', Result.FirebirdArch));
      if (S = '32') or (S = '64') then
        Result.FirebirdArch := S;

      Result.SyndPontoServiceSuffix := Trim(Ini.ReadString('ServidorSyndPonto', 'NomeServico', ''));
      P := Ini.ReadInteger('ServidorSyndPonto', 'PortaServidor', Result.SyndPontoPort);
      if (P >= 1) and (P <= 65535) then
        Result.SyndPontoPort := P;
    finally
      Ini.Free;
    end;
  end;
end;

procedure SaveServiceSettings(const ASettings: TServiceSettings);
var
  Ini: TMemIniFile;
begin
  Ini := TMemIniFile.Create(GetUtilsIniPath, TEncoding.UTF8);
  try
    Ini.WriteString('FIREBIRD', 'NomeServicoFirebird', Trim(ASettings.FirebirdServiceName));
    Ini.WriteInteger('FIREBIRD', 'Porta', ASettings.FirebirdPort);
    Ini.WriteString('FIREBIRD', 'ArquiteturaFirebird', ASettings.FirebirdArch);
    Ini.WriteString('ServidorSyndPonto', 'NomeServico', Trim(ASettings.SyndPontoServiceSuffix));
    Ini.WriteInteger('ServidorSyndPonto', 'PortaServidor', ASettings.SyndPontoPort);
    Ini.WriteString('AFD', 'NomeServico', Trim(ASettings.AfdServiceName));
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;

  TrySyncPlainCupomDll(GetDefaultSystemDir, ASettings);
end;

procedure TrySyncPlainCupomDll(const ARootDir: string; const ASettings: TServiceSettings);
var
  CupomPath: string;
  Ini: TMemIniFile;
begin
  CupomPath := TPath.Combine(ARootDir, 'CUPOM.DLL');
  // Segurança: só escreve se CUPOM.DLL já for um INI texto plano válido
  if not IsPlainTextIniFile(CupomPath) then
    Exit;

  try
    Ini := TMemIniFile.Create(CupomPath, TEncoding.ANSI);
    try
      Ini.WriteString('FIREBIRD', 'NomeServicoFirebird', Trim(ASettings.FirebirdServiceName));
      Ini.WriteInteger('FIREBIRD', 'Porta', ASettings.FirebirdPort);
      Ini.WriteString('FIREBIRD', 'ArquiteturaFirebird', ASettings.FirebirdArch);
      Ini.WriteString('ServidorSyndPonto', 'NomeServico', Trim(ASettings.SyndPontoServiceSuffix));
      Ini.WriteInteger('ServidorSyndPonto', 'PortaServidor', ASettings.SyndPontoPort);
      Ini.UpdateFile;
    finally
      Ini.Free;
    end;
    LogEvent('Configurações sincronizadas com CUPOM.DLL (formato INI texto plano).', 'INFO');
  except
    on E: Exception do
      LogEvent('Aviso: falha ao sincronizar CUPOM.DLL: ' + E.Message, 'WARN');
  end;
end;

function GetFullSyndPontoServiceName(const ASuffix: string): string;
var
  S: string;
begin
  S := Trim(ASuffix);
  if S = '' then
    Result := DEFAULT_SYNDPONTO_SERVICE_PREFIX
  else
    Result := DEFAULT_SYNDPONTO_SERVICE_PREFIX + '_' + S;
end;

function IsValidServiceSuffix(const ASuffix: string): Boolean;
var
  S: string;
begin
  S := Trim(ASuffix);
  if S = '' then
    Exit(True);
  Result := TRegEx.IsMatch(S, '^[A-Za-z_][A-Za-z0-9_]*$');
end;

function ValidatePortText(const AText: string; out APort: Integer; out AError: string): Boolean;
var
  S: string;
begin
  Result := False;
  APort := 0;
  AError := '';
  S := Trim(AText);
  if not TryStrToInt(S, APort) or (APort < 1) or (APort > 65535) then
  begin
    AError := 'A porta informada é inválida. Informe um número entre 1 e 65535.';
    Exit;
  end;
  Result := True;
end;

function QueryServiceState(const AServiceName: string): TServiceRunState;
var
  Scm, Svc: SC_HANDLE;
  Status: TServiceStatus;
begin
  Result := srsNotInstalled;
  if Trim(AServiceName) = '' then
    Exit;

  Scm := OpenSCManagerW(nil, nil, SC_MANAGER_CONNECT);
  if Scm = 0 then
    Exit(srsUnknown);
  try
    Svc := OpenServiceW(Scm, PWideChar(AServiceName), SERVICE_QUERY_STATUS);
    if Svc = 0 then
    begin
      if GetLastError = ERROR_SERVICE_DOES_NOT_EXIST then
        Exit(srsNotInstalled)
      else
        Exit(srsUnknown);
    end;
    try
      ZeroMemory(@Status, SizeOf(Status));
      if not QueryServiceStatus(Svc, Status) then
        Exit(srsUnknown);
      case Status.dwCurrentState of
        SERVICE_RUNNING:
          Result := srsRunning;
        SERVICE_STOPPED:
          Result := srsStopped;
        SERVICE_START_PENDING,
        SERVICE_STOP_PENDING,
        SERVICE_CONTINUE_PENDING,
        SERVICE_PAUSE_PENDING:
          Result := srsPending;
      else
        Result := srsUnknown;
      end;
    finally
      CloseServiceHandle(Svc);
    end;
  finally
    CloseServiceHandle(Scm);
  end;
end;

function ServiceStateToText(AState: TServiceRunState): string;
begin
  case AState of
    srsNotInstalled: Result := 'Não instalado';
    srsStopped:      Result := 'Parado';
    srsRunning:      Result := 'Em execução';
    srsPending:      Result := 'Em transição';
  else
    Result := 'Desconhecido';
  end;
end;

function ResolveFirebirdDir(const ARootDir, AArch: string): string;
var
  Candidates: TArray<string>;
  C, Full: string;
begin
  if AArch = '32' then
    Candidates := [
      'Firebird\Firebird-3.0.10_32',
      'Firebird\Firebird3.0',
      'Firebird\Firebird-3.0.4',
      'Firebird\Firebird-3.0.10_64'
    ]
  else
    Candidates := [
      'Firebird\Firebird-3.0.10_64',
      'Firebird\Firebird3.0',
      'Firebird\Firebird-3.0.4',
      'Firebird\Firebird-3.0.10_32'
    ];

  for C in Candidates do
  begin
    Full := TPath.Combine(ARootDir, C);
    if TFile.Exists(TPath.Combine(Full, 'firebird.exe')) or
       TFile.Exists(TPath.Combine(Full, 'instsvc.exe')) then
      Exit(Full);
  end;
  Result := TPath.Combine(ARootDir, Candidates[0]);
end;

function DetectFirebirdArchConflicts(const ARootDir, ATargetArch: string): string;
var
  OtherDir: string;
begin
  Result := '';
  if ATargetArch = '64' then
    OtherDir := TPath.Combine(ARootDir, 'Firebird\Firebird-3.0.10_32\firebird.exe')
  else
    OtherDir := TPath.Combine(ARootDir, 'Firebird\Firebird-3.0.10_64\firebird.exe');

  if TFile.Exists(OtherDir) then
    Result := ExtractFileDir(OtherDir);
end;

function ReadFirebirdConfPort(const AFirebirdDir: string; out APort: Integer): Boolean;
var
  ConfPath, Line: string;
  Lines: TStringList;
  M: TMatch;
begin
  Result := False;
  APort := DEFAULT_FB_PORT;
  ConfPath := TPath.Combine(AFirebirdDir, 'firebird.conf');
  if not TFile.Exists(ConfPath) then
    Exit;

  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(ConfPath, TEncoding.ANSI);
    for Line in Lines do
    begin
      M := TRegEx.Match(Line, '^\s*RemoteServicePort\s*=\s*(\d+)', [roIgnoreCase]);
      if M.Success then
      begin
        if TryStrToInt(M.Groups[1].Value, APort) then
          Exit(True);
      end;
    end;
  finally
    Lines.Free;
  end;
end;

function UpdateFirebirdConfPort(const AFirebirdDir: string; ANewPort: Integer; out AError: string): Boolean;
var
  ConfPath: string;
  Lines: TStringList;
  I: Integer;
  Found: Boolean;
begin
  Result := False;
  AError := '';
  ConfPath := TPath.Combine(AFirebirdDir, 'firebird.conf');
  if not TFile.Exists(ConfPath) then
  begin
    AError := 'Arquivo firebird.conf não encontrado em: ' + AFirebirdDir;
    Exit;
  end;

  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(ConfPath, TEncoding.ANSI);
      Found := False;
      for I := 0 to Lines.Count - 1 do
      begin
        if TRegEx.IsMatch(Lines[I], '^\s*#?\s*RemoteServicePort\s*=', [roIgnoreCase]) then
        begin
          Lines[I] := Format('RemoteServicePort = %d', [ANewPort]);
          Found := True;
          Break;
        end;
      end;
      if not Found then
        Lines.Add(Format('RemoteServicePort = %d', [ANewPort]));

      try
        TFile.Copy(ConfPath, ConfPath + '.bak', True);
      except
      end;
      Lines.SaveToFile(ConfPath, TEncoding.ANSI);
      Result := True;
    except
      on E: Exception do
        AError := 'Erro ao atualizar firebird.conf: ' + E.Message;
    end;
  finally
    Lines.Free;
  end;
end;

function LookupProcessNameByPid(const APid: string): string;
var
  OutText, ErrText, Line: string;
  TimedOut: Boolean;
  M: TMatch;
begin
  Result := '';
  if (APid = '') or (APid = '0') then
    Exit;
  if RunProcessBounded(
       Format('tasklist /fi "PID eq %s" /fo csv /nh', [APid]),
       nil, 5000, OutText, ErrText, TimedOut, True
     ) = 0 then
  begin
    for Line in OutText.Split([#13, #10]) do
    begin
      M := TRegEx.Match(Line, '^"([^"]+)"');
      if M.Success then
        Exit(M.Groups[1].Value);
    end;
  end;
end;

function CheckTcpPort(APort: Integer): TPortStatus;
var
  OutText, ErrText, Line, LocalAddr: string;
  TimedOut: Boolean;
  M: TMatch;
  Pattern: string;
begin
  Result.Port := APort;
  Result.InUse := False;
  Result.Pid := '';
  Result.ProcessName := '';
  if (APort < 1) or (APort > 65535) then
    Exit;

  if RunProcessBounded('netstat -ano -p tcp', nil, 8000, OutText, ErrText, TimedOut, True) <> 0 then
    Exit;

  Pattern := Format('^\s*TCP\s+(\S+:%d)\s+\S+\s+LISTENING\s+(\d+)\s*$', [APort]);
  for Line in OutText.Split([#13, #10]) do
  begin
    M := TRegEx.Match(Line, Pattern, [roIgnoreCase]);
    if M.Success then
    begin
      LocalAddr := M.Groups[1].Value;
      if LocalAddr.EndsWith(':' + IntToStr(APort)) then
      begin
        Result.InUse := True;
        Result.Pid := M.Groups[2].Value;
        Result.ProcessName := LookupProcessNameByPid(Result.Pid);
        Exit;
      end;
    end;
  end;
end;

function ReadClientConfigSummary(const ARootDir: string): string;
var
  CfgPath, Host, Port, SvcPath: string;
  Ini: TMemIniFile;
begin
  Result := '';
  CfgPath := TPath.Combine(ARootDir, 'Config.ini');
  if not TFile.Exists(CfgPath) then
    Exit('Config.ini: não encontrado na pasta do sistema.');
  if not IsPlainTextIniFile(CfgPath) then
    Exit('Config.ini: presente (formato não-texto/protegido; mantido intacto).');

  Ini := TMemIniFile.Create(CfgPath, TEncoding.ANSI);
  try
    Host := Trim(Ini.ReadString('CONFIG', 'IP', Ini.ReadString('FIREBIRD', 'Host', Ini.ReadString('CONEXAO', 'IP', ''))));
    Port := Trim(Ini.ReadString('CONFIG', 'Porta', Ini.ReadString('FIREBIRD', 'Porta', Ini.ReadString('CONEXAO', 'Porta', ''))));
    SvcPath := Trim(Ini.ReadString('CONFIG', 'CaminhoAplicacao', Ini.ReadString('CONFIG', 'Servidor', '')));
    if (Host = '') and (Port = '') and (SvcPath = '') then
      Result := 'Config.ini: presente (lido em modo somente-leitura).'
    else
      Result := Format('Config.ini (somente leitura) — IP/Servidor: %s | Porta: %s', [Host, Port]);
  finally
    Ini.Free;
  end;
end;

function WaitForServiceState(const AServiceName: string; ATarget: TServiceRunState; AMaxSeconds: Integer): Boolean;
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

function ConfigureScRecovery(const AServiceName, ADepends: string): Boolean;
var
  OutText, ErrText: string;
  TimedOut: Boolean;
begin
  RunProcessBounded(
    Format('sc config "%s" start= auto', [AServiceName]),
    nil, 10000, OutText, ErrText, TimedOut, True
  );
  if Trim(ADepends) <> '' then
    RunProcessBounded(
      Format('sc config "%s" depend= %s', [AServiceName, ADepends]),
      nil, 10000, OutText, ErrText, TimedOut, True
    );
  Result := RunProcessBounded(
    Format('sc failure "%s" reset= 86400 actions= restart/60000/restart/60000/restart/120000', [AServiceName]),
    nil, 10000, OutText, ErrText, TimedOut, True
  ) = 0;
end;

function InstallFirebirdService(
  const ARootDir, AServiceName, AArch: string;
  APort: Integer;
  out AMessage: string
): Boolean;
var
  FbDir, InstSvc, OutText, ErrText, ConfErr: string;
  RC: DWORD;
  TimedOut: Boolean;
begin
  Result := False;
  AMessage := '';
  FbDir := ResolveFirebirdDir(ARootDir, AArch);
  InstSvc := TPath.Combine(FbDir, 'instsvc.exe');
  if not TFile.Exists(InstSvc) then
  begin
    AMessage := 'instsvc.exe não encontrado em: ' + FbDir;
    Exit;
  end;

  if not UpdateFirebirdConfPort(FbDir, APort, ConfErr) then
  begin
    AMessage := ConfErr;
    Exit;
  end;

  RC := RunProcessBounded(
    Format('"%s" i -a -z -n "%s"', [InstSvc, AServiceName]),
    nil, 30000, OutText, ErrText, TimedOut, True
  );
  if TimedOut or (RC <> 0) then
  begin
    AMessage := Format('Falha ao instalar serviço Firebird "%s": %s %s', [AServiceName, OutText, ErrText]);
    Exit;
  end;

  ConfigureScRecovery(AServiceName, '');
  LogEvent(Format('Serviço Firebird "%s" instalado (%s bits, porta %d).', [AServiceName, AArch, APort]), 'INFO');
  Result := StartFirebirdService(ARootDir, AServiceName, AArch, AMessage);
  if Result then
    AMessage := Format('Firebird "%s" instalado e iniciado na porta %d.', [AServiceName, APort]);
end;

function StartFirebirdService(const ARootDir, AServiceName, AArch: string; out AMessage: string): Boolean;
var
  InstSvc, OutText, ErrText: string;
  TimedOut: Boolean;
begin
  InstSvc := TPath.Combine(ResolveFirebirdDir(ARootDir, AArch), 'instsvc.exe');
  if TFile.Exists(InstSvc) then
    RunProcessBounded(Format('"%s" sta -n "%s"', [InstSvc, AServiceName]), nil, 20000, OutText, ErrText, TimedOut, True)
  else
    RunProcessBounded(Format('sc start "%s"', [AServiceName]), nil, 20000, OutText, ErrText, TimedOut, True);

  Result := WaitForServiceState(AServiceName, srsRunning, 8);
  if Result then
  begin
    AMessage := Format('Serviço "%s" iniciado com sucesso.', [AServiceName]);
    LogEvent(AMessage, 'INFO');
  end
  else
    AMessage := Format('Falha ao iniciar serviço "%s". %s %s', [AServiceName, Trim(OutText), Trim(ErrText)]);
end;

function StopFirebirdService(const ARootDir, AServiceName, AArch: string; out AMessage: string): Boolean;
var
  InstSvc, OutText, ErrText: string;
  TimedOut: Boolean;
begin
  InstSvc := TPath.Combine(ResolveFirebirdDir(ARootDir, AArch), 'instsvc.exe');
  if TFile.Exists(InstSvc) then
    RunProcessBounded(Format('"%s" sto -n "%s"', [InstSvc, AServiceName]), nil, 20000, OutText, ErrText, TimedOut, True)
  else
    RunProcessBounded(Format('sc stop "%s"', [AServiceName]), nil, 20000, OutText, ErrText, TimedOut, True);

  Result := WaitForServiceState(AServiceName, srsStopped, 8);
  if Result then
  begin
    AMessage := Format('Serviço "%s" parado com sucesso.', [AServiceName]);
    LogEvent(AMessage, 'INFO');
  end
  else
    AMessage := Format('Não foi possível parar o serviço "%s". Verifique processos dependentes. %s %s', [AServiceName, Trim(OutText), Trim(ErrText)]);
end;

function UninstallFirebirdService(const ARootDir, AServiceName, AArch: string; out AMessage: string): Boolean;
var
  InstSvc, OutText, ErrText: string;
  TimedOut: Boolean;
begin
  if QueryServiceState(AServiceName) = srsRunning then
    StopFirebirdService(ARootDir, AServiceName, AArch, AMessage);

  InstSvc := TPath.Combine(ResolveFirebirdDir(ARootDir, AArch), 'instsvc.exe');
  if TFile.Exists(InstSvc) then
    RunProcessBounded(Format('"%s" r -z -n "%s"', [InstSvc, AServiceName]), nil, 20000, OutText, ErrText, TimedOut, True)
  else
    RunProcessBounded(Format('sc delete "%s"', [AServiceName]), nil, 20000, OutText, ErrText, TimedOut, True);

  Result := WaitForServiceState(AServiceName, srsNotInstalled, 6);
  if Result then
  begin
    AMessage := Format('Serviço "%s" desinstalado com sucesso.', [AServiceName]);
    LogEvent(AMessage, 'INFO');
  end
  else
    AMessage := Format('Falha ao desinstalar serviço "%s". %s %s', [AServiceName, Trim(OutText), Trim(ErrText)]);
end;

function InstallGenericService(
  const AExePath, AServiceName, ADepends: string;
  out AMessage: string
): Boolean;
var
  OutText, ErrText: string;
  TimedOut: Boolean;
begin
  Result := False;
  AMessage := '';
  if not TFile.Exists(AExePath) then
  begin
    AMessage := 'Executável não encontrado: ' + AExePath;
    Exit;
  end;
  if QueryServiceState(AServiceName) <> srsNotInstalled then
  begin
    AMessage := Format('Já existe um serviço instalado com o nome "%s". Informe outro nome.', [AServiceName]);
    Exit;
  end;

  RunProcessBounded(
    Format('"%s" /install /silent', [AExePath]),
    nil, 30000, OutText, ErrText, TimedOut, True
  );
  if not WaitForServiceState(AServiceName, srsStopped, 6) and
     (QueryServiceState(AServiceName) <> srsRunning) then
  begin
    AMessage := Format('Falha ao instalar o serviço "%s". %s %s', [AServiceName, Trim(OutText), Trim(ErrText)]);
    Exit;
  end;

  ConfigureScRecovery(AServiceName, ADepends);
  Result := StartGenericService(AServiceName, AMessage);
  if Result then
    AMessage := Format('Serviço "%s" instalado e iniciado com sucesso.', [AServiceName]);
end;

function StartGenericService(const AServiceName: string; out AMessage: string): Boolean;
var
  OutText, ErrText: string;
  TimedOut: Boolean;
begin
  RunProcessBounded(Format('sc start "%s"', [AServiceName]), nil, 20000, OutText, ErrText, TimedOut, True);
  Result := WaitForServiceState(AServiceName, srsRunning, 8);
  if Result then
  begin
    AMessage := Format('Serviço "%s" iniciado.', [AServiceName]);
    LogEvent(AMessage, 'INFO');
  end
  else
    AMessage := Format('Falha ao iniciar "%s". %s %s', [AServiceName, Trim(OutText), Trim(ErrText)]);
end;

function StopGenericService(const AServiceName, AExeName: string; out AMessage: string): Boolean;
var
  OutText, ErrText: string;
  TimedOut: Boolean;
begin
  RunProcessBounded(Format('sc stop "%s"', [AServiceName]), nil, 20000, OutText, ErrText, TimedOut, True);
  if WaitForServiceState(AServiceName, srsStopped, 6) then
  begin
    AMessage := Format('Serviço "%s" parado.', [AServiceName]);
    LogEvent(AMessage, 'INFO');
    Exit(True);
  end;

  if Trim(AExeName) <> '' then
  begin
    LogEvent(Format('Fallback taskkill para "%s" (%s).', [AServiceName, AExeName]), 'WARN');
    RunProcessBounded(Format('cmd /c taskkill /f /im "%s"', [AExeName]), nil, 10000, OutText, ErrText, TimedOut, True);
  end;

  Result := WaitForServiceState(AServiceName, srsStopped, 5) or (QueryServiceState(AServiceName) = srsNotInstalled);
  if Result then
    AMessage := Format('Serviço "%s" parado.', [AServiceName])
  else
    AMessage := Format('Falha ao parar o serviço "%s". %s %s', [AServiceName, Trim(OutText), Trim(ErrText)]);
end;

function UninstallGenericService(const AExePath, AServiceName, AExeName: string; out AMessage: string): Boolean;
var
  OutText, ErrText: string;
  TimedOut: Boolean;
begin
  if QueryServiceState(AServiceName) = srsRunning then
    StopGenericService(AServiceName, AExeName, AMessage);

  if TFile.Exists(AExePath) then
    RunProcessBounded(Format('"%s" /uninstall /silent', [AExePath]), nil, 30000, OutText, ErrText, TimedOut, True)
  else
    RunProcessBounded(Format('sc delete "%s"', [AServiceName]), nil, 15000, OutText, ErrText, TimedOut, True);

  Result := WaitForServiceState(AServiceName, srsNotInstalled, 6);
  if Result then
  begin
    AMessage := Format('Serviço "%s" desinstalado.', [AServiceName]);
    LogEvent(AMessage, 'INFO');
  end
  else
    AMessage := Format('Falha ao desinstalar "%s". %s %s', [AServiceName, Trim(OutText), Trim(ErrText)]);
end;

end.
