program SyndPontoUtils;

{$R 'AppResource.res'}

uses
  Winapi.Windows,
  System.SysUtils,
  Vcl.Forms,
  Vcl.Dialogs,
  uDailyPassword in 'uDailyPassword.pas',
  uDpapi in 'uDpapi.pas',
  uLogger in 'uLogger.pas',
  uMutex in 'uMutex.pas',
  uSecrets in 'uSecrets.pas',
  uProcessRunner in 'uProcessRunner.pas',
  uConfig in 'uConfig.pas',
  uServiceManager in 'uServiceManager.pas',
  uDbMaintenance in 'uDbMaintenance.pas',
  uGarbageCollector in 'uGarbageCollector.pas',
  uVolumeHelper in 'uVolumeHelper.pas',
  uDropbox in 'uDropbox.pas',
  uRemoteSender in 'uRemoteSender.pas',
  uBackupEngine in 'uBackupEngine.pas',
  uTaskScheduler in 'uTaskScheduler.pas',
  uBackgroundJob in 'uBackgroundJob.pas',
  uWindowsService in 'uWindowsService.pas',
  uUpdater in 'uUpdater.pas',
  uLoginForm in 'uLoginForm.pas',
  uMainForm in 'uMainForm.pas';

function IsUserAnAdmin: BOOL; stdcall; external 'shell32.dll' name 'IsUserAnAdmin';

function HasCmdFlag(const AName: string): Boolean;
var
  I: Integer;
  Arg: string;
begin
  Result := False;
  for I := 1 to ParamCount do
  begin
    Arg := ParamStr(I);
    if SameText(Arg, '--' + AName) or
       SameText(Arg, '-' + AName) or
       SameText(Arg, '/' + AName) then
      Exit(True);
  end;
end;

var
  MainFrm: TMainForm;
  AppIconHandle: HICON;
begin
  // Caminho rápido para execução como Serviço Windows (--service / -service / /service):
  // não inicializa VCL, não abre janelas e NÃO exige Senha do Dia.
  // OBS: FindCmdLineSwitch não reconhece prefixo duplo ('--'), por isso usamos HasCmdFlag.
  if HasCmdFlag('service') then
  begin
    LogEvent('AutoBackup iniciado em modo Serviço Windows (--service).', 'INFO', 'INICIALIZACAO');
    RunWindowsBackupService;
    Exit;
  end;

  // Caminho rápido para execução via Agendador de Tarefas legado (--background / -background / /background):
  // não inicializa VCL, não abre janelas e NÃO exige Senha do Dia.
  if HasCmdFlag('background') then
  begin
    LogEvent('AutoBackup iniciado em modo segundo plano (--background).', 'INFO', 'INICIALIZACAO');
    RunBackgroundJob;
    Exit;
  end;

  if not IsUserAnAdmin then
  begin
    MessageBoxW(
      0,
      'O acesso de Administrador é necessário.' + sLineBreak + sLineBreak +
      'Clique com o botão direito no executável e selecione "Executar como administrador".',
      'Acesso Negado',
      MB_ICONERROR or MB_OK
    );
    Halt(1);
  end;

  LogEvent('AutoBackup interface gráfica iniciada.', 'INFO', 'INICIALIZACAO');

  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.ShowMainForm := True;
  Application.Title := 'AutoBackup';

  AppIconHandle := LoadImage(HInstance, 'MAINICON', IMAGE_ICON, 0, 0, LR_DEFAULTSIZE);
  if AppIconHandle <> 0 then
    Application.Icon.Handle := AppIconHandle;

  if not TLoginForm.Execute(
    'AutoBackup — Acesso Restrito',
    'Digite a senha do dia para abrir:',
    'Abertura da interface',
    3
  ) then
    Halt(0);

  Application.CreateForm(TMainForm, MainFrm);
  Application.Run;
end.
