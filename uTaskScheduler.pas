unit uTaskScheduler;

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.Generics.Collections;

function GetMainTaskName(const APrefix: string): string;
function IsServiceActive(const APrefix: string): Boolean;
function BuildTaskXml(
  const ACommandPath, AArguments, AWorkingDir, ADaysXml: string;
  const ASelectedTimes: TArray<string>
): string;
function ApplyWindowsSchedule(
  const APrefix: string;
  const ADaysXml: string;
  const ASelectedTimes: TArray<string>;
  out AError: string
): Boolean;
procedure RemoveWindowsSchedules(const APrefix: string);

implementation

uses
  uLogger,
  uProcessRunner;

const
  SYSTEM_SID = 'S-1-5-18';

function XmlEscape(const S: string): string;
begin
  Result := S.Replace('&', '&amp;')
             .Replace('<', '&lt;')
             .Replace('>', '&gt;')
             .Replace('"', '&quot;')
             .Replace('''', '&apos;');
end;

function GetMainTaskName(const APrefix: string): string;
begin
  Result := APrefix + '_AutoBackup';
end;

function GetLegacyTaskNames(const APrefix: string): TArray<string>;
var
  I: Integer;
begin
  SetLength(Result, 27);
  for I := 0 to 23 do
    Result[I] := Format('%s_%.2d00', [APrefix, I]);
  Result[24] := APrefix + '_1';
  Result[25] := APrefix + '_2';
  Result[26] := APrefix + '_3';
end;

function BuildTaskXml(
  const ACommandPath, AArguments, AWorkingDir, ADaysXml: string;
  const ASelectedTimes: TArray<string>
): string;
var
  NowIso, TodayStr, T, Triggers: string;
begin
  NowIso := FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', Now);
  TodayStr := FormatDateTime('yyyy-mm-dd', Now);
  Triggers := '';

  for T in ASelectedTimes do
  begin
    if (Length(T) = 5) and (Pos(':', T) = 3) then
    begin
      if Triggers <> '' then
        Triggers := Triggers + sLineBreak;
      Triggers := Triggers +
        '    <CalendarTrigger>' + sLineBreak +
        Format('      <StartBoundary>%sT%s:00</StartBoundary>', [TodayStr, XmlEscape(T)]) + sLineBreak +
        '      <Enabled>true</Enabled>' + sLineBreak +
        '      <ScheduleByWeek>' + sLineBreak +
        '        <DaysOfWeek>' + sLineBreak +
        '          ' + ADaysXml + sLineBreak +
        '        </DaysOfWeek>' + sLineBreak +
        '        <WeeksInterval>1</WeeksInterval>' + sLineBreak +
        '      </ScheduleByWeek>' + sLineBreak +
        '    </CalendarTrigger>';
    end;
  end;

  Result :=
    '<?xml version="1.0" encoding="UTF-16"?>' + sLineBreak +
    '<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">' + sLineBreak +
    '  <RegistrationInfo>' + sLineBreak +
    Format('    <Date>%s</Date>', [NowIso]) + sLineBreak +
    '    <Description>Rotina automática do Automatize Backup</Description>' + sLineBreak +
    '  </RegistrationInfo>' + sLineBreak +
    '  <Triggers>' + sLineBreak +
    Triggers + sLineBreak +
    '  </Triggers>' + sLineBreak +
    '  <Principals>' + sLineBreak +
    '    <Principal id="Author">' + sLineBreak +
    Format('      <UserId>%s</UserId>', [SYSTEM_SID]) + sLineBreak +
    '      <RunLevel>HighestAvailable</RunLevel>' + sLineBreak +
    '    </Principal>' + sLineBreak +
    '  </Principals>' + sLineBreak +
    '  <Settings>' + sLineBreak +
    '    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>' + sLineBreak +
    '    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>' + sLineBreak +
    '    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>' + sLineBreak +
    '    <AllowHardTerminate>true</AllowHardTerminate>' + sLineBreak +
    '    <StartWhenAvailable>false</StartWhenAvailable>' + sLineBreak +
    '    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>' + sLineBreak +
    '    <IdleSettings>' + sLineBreak +
    '      <StopOnIdleEnd>false</StopOnIdleEnd>' + sLineBreak +
    '      <RestartOnIdle>false</RestartOnIdle>' + sLineBreak +
    '    </IdleSettings>' + sLineBreak +
    '    <AllowStartOnDemand>true</AllowStartOnDemand>' + sLineBreak +
    '    <Enabled>true</Enabled>' + sLineBreak +
    '    <Hidden>false</Hidden>' + sLineBreak +
    '    <RunOnlyIfIdle>false</RunOnlyIfIdle>' + sLineBreak +
    '    <WakeToRun>false</WakeToRun>' + sLineBreak +
    '    <ExecutionTimeLimit>PT2H</ExecutionTimeLimit>' + sLineBreak +
    '    <Priority>7</Priority>' + sLineBreak +
    '  </Settings>' + sLineBreak +
    '  <Actions Context="Author">' + sLineBreak +
    '    <Exec>' + sLineBreak +
    Format('      <Command>%s</Command>', [XmlEscape(ACommandPath)]) + sLineBreak +
    Format('      <Arguments>%s</Arguments>', [XmlEscape(AArguments)]) + sLineBreak +
    Format('      <WorkingDirectory>%s</WorkingDirectory>', [XmlEscape(AWorkingDir)]) + sLineBreak +
    '    </Exec>' + sLineBreak +
    '  </Actions>' + sLineBreak +
    '</Task>' + sLineBreak;
end;

function IsServiceActive(const APrefix: string): Boolean;
var
  OutText, ErrText, Line, FirstCol: string;
  RC: DWORD;
  TimedOut: Boolean;
  Lines: TStringList;
  Targets: TDictionary<string, Byte>;
  LegacyName: string;
  I, QuoteEnd: Integer;
begin
  Result := False;
  RC := RunProcessBounded('schtasks /query /fo CSV /nh', nil, 15000, OutText, ErrText, TimedOut, True);
  if TimedOut or (RC <> 0) or (Trim(OutText) = '') then
    Exit;

  Targets := TDictionary<string, Byte>.Create;
  Lines := TStringList.Create;
  try
    Targets.AddOrSetValue(LowerCase(GetMainTaskName(APrefix)), 1);
    for LegacyName in GetLegacyTaskNames(APrefix) do
      Targets.AddOrSetValue(LowerCase(LegacyName), 1);

    Lines.Text := OutText;
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[I]);
      if Line = '' then
        Continue;
      if Line.StartsWith('"') then
      begin
        QuoteEnd := Pos('"', Copy(Line, 2, MaxInt));
        if QuoteEnd > 0 then
          FirstCol := Copy(Line, 2, QuoteEnd - 1)
        else
          FirstCol := Copy(Line, 2, MaxInt);
      end
      else
        FirstCol := Line.Split([','])[0];

      FirstCol := LowerCase(Trim(FirstCol).TrimLeft(['\']));
      if Targets.ContainsKey(FirstCol) then
        Exit(True);
    end;
  finally
    Lines.Free;
    Targets.Free;
  end;
end;

procedure RemoveWindowsSchedules(const APrefix: string);
var
  Names: TArray<string>;
  Name, OutText, ErrText: string;
  TimedOut: Boolean;
begin
  Names := [GetMainTaskName(APrefix)] + GetLegacyTaskNames(APrefix);
  for Name in Names do
    RunProcessBounded(
      Format('schtasks /delete /tn "%s" /f', [Name]),
      nil,
      15000,
      OutText,
      ErrText,
      TimedOut,
      True
    );
end;

function ApplyWindowsSchedule(
  const APrefix: string;
  const ADaysXml: string;
  const ASelectedTimes: TArray<string>;
  out AError: string
): Boolean;
var
  TaskName, ExePath, WorkingDir, XmlText, XmlPath, OutText, ErrText, ErrLow: string;
  RC: DWORD;
  TimedOut: Boolean;
begin
  Result := False;
  AError := '';

  RemoveWindowsSchedules(APrefix);

  ExePath := ParamStr(0);
  WorkingDir := ExcludeTrailingPathDelimiter(ExtractFilePath(ExePath));
  TaskName := GetMainTaskName(APrefix);
  XmlText := BuildTaskXml(ExePath, '--background', WorkingDir, ADaysXml, ASelectedTimes);

  XmlPath := TPath.Combine(TPath.GetTempPath, Format('autobkp_task_%d.xml', [GetCurrentProcessId]));
  try
    TFile.WriteAllText(XmlPath, XmlText, TEncoding.Unicode);

    RC := RunProcessBounded(
      Format('schtasks /create /tn "%s" /xml "%s" /f', [TaskName, XmlPath]),
      nil,
      30000,
      OutText,
      ErrText,
      TimedOut,
      True
    );
    if TimedOut then
    begin
      AError := 'Tempo limite ao registrar a tarefa no Windows.';
      Exit;
    end;
    if RC <> 0 then
    begin
      ErrLow := LowerCase(ErrText);
      if (Pos('acesso negado', ErrLow) > 0) or (Pos('access is denied', ErrLow) > 0) then
        AError := 'Para agendar o backup como SYSTEM, execute este programa como Administrador.'
      else
        AError := 'Não foi possível criar a tarefa no Windows:' + sLineBreak + Trim(ErrText);
      LogEvent('Erro ao criar tarefa ' + TaskName + ': ' + Trim(ErrText), 'ERRO');
      Exit;
    end;

    LogEvent(Format('Tarefa única "%s" agendada (%d horários, IgnoreNew, limite 2h).', [TaskName, Length(ASelectedTimes)]), 'INFO');
    Result := True;
  finally
    if TFile.Exists(XmlPath) then
      try
        TFile.Delete(XmlPath);
      except
      end;
  end;
end;

end.
