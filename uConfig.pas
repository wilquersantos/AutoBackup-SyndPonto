unit uConfig;

{
  Gerenciamento dos arquivos de configuração e estado na pasta HistoricoAutoBKP:
    - HistoricoAutoBKP\BKPAGENDA.INI     ([SYNDATA], [DIAS], [HORARIOS], [TRANSMISSAO])
    - HistoricoAutoBKP\BKPAUTOMATICO.INI ([SYNDATA]: datas, sequencial, flags)
    - HistoricoAutoBKP\Message\backup-imediato.syn (IPC de disparo imediato)
  Mantém permissões normais do Windows na pasta (senha ACESSO protegida via Windows DPAPI).
}

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.IniFiles,
  System.RegularExpressions;

const
  BACKUP_FOLDERS: array[0..2] of string = ('BD', 'ServidorNotaFiscal', 'Relatorio');
  EXTRA_BACKUP_FOLDERS: array[0..1] of string = ('RelatorioPersonalizado', 'CTeMDFe');

  DAY_KEYS: array[0..6] of string = (
    'DOMINGO', 'SEGUNDA', 'TERCA', 'QUARTA', 'QUINTA', 'SEXTA', 'SABADO'
  );

type
  TAppConfig = record
    // [SYNDATA]
    DestPath: string;            // PASTABKP
    VolumeOption: string;        // VOLUME: 'UNICO', '20', '10', '5', '1'
    RetentionDays: Integer;      // DIASBKP (padrão 5)
    UnidadeBkp: string;          // UNIDADE_BKP: 'INTERNA' ou 'EXTERNA'
    IniciarBackupSeg: Integer;   // INICIAR_BACKUP (padrão 60)
    TipoDrive: string;           // TIPO_DRIVE
    NomeVolumeUnidade: string;   // NOME_VOLUME_UNIDADE (mountvol X: /L)
    NomeServico: string;         // NOME_SERVICO (sufixo)
    GbakPath: string;            // caminho gbak.exe (compatibilidade local)
    ExtraFolders: string;        // PASTAS_EXTRAS (separadas por ';')

    // [DIAS] e [HORARIOS]
    DiasMarcados: array[0..6] of Boolean;
    HorariosMarcados: array[0..23] of Boolean;

    // [TRANSMISSAO]
    RemoteEnabled: Boolean;      // ATIVO ('S'/'N')
    RemoteAttachBackup: Boolean; // ANEXAR_BACKUP ('S'/'N')
    RemoteUser: string;          // CONTA
    RemoteCopy: string;          // COPIA
    RemoteHost: string;          // HOST
    RemotePort: Integer;         // PORTA (25, 465 SSL, 587 TLS)
    RemoteSsl: Boolean;          // SSL ('S'/'N')
    RemoteTls: Boolean;          // TLS ('S'/'N')
    RemotePassPlain: string;     // ACESSO (salvo com Windows DPAPI)
    SupportContact: string;      // CONTATO_SUPORTE (exibido no alerta de corrupção)
  end;

  TAutoState = record
    DataUltimoBkp: string;          // DATA_ULTIMO_BKP
    DtHoraExecBackupAuto: string;   // DT_HORA_EXEC_BACKUP_AUTO
    DataUltimoBkpDropbox: string;   // DATA_ULTIMO_BKP_DROPBOX
    DataEnvioLogErro: string;       // DATA_ENVIO_LOG_ERRO
    BkpSequencial: Integer;         // BKP_SEQUENCIAL
    BackupAutoDesativado: Boolean;  // BACKUP_AUTO_DESATIVADO
    BackupDropboxDesativado: Boolean; // BACKUP_DROPBOX_DESATIVADO
    BackupDropboxForcado: Boolean;  // BACKUP_DROPBOX_FORCADO
  end;

  TStoredCredentials = record
    DbUser: string;
    DbPassPlain: string;
    DropboxAppKey: string;
    DropboxAppSecretPlain: string;
    DropboxRefreshTokenPlain: string;
    DropboxAccessTokenPlain: string;
  end;

function GetBkpDir: string;
function GetConfigFilePath: string;
function GetAutoStateFilePath: string;
function GetMessageDir: string;
function GetImmediateTriggerFile: string;
function GetDefaultSystemDir: string;
function DeriveServiceSuffix(const APath: string): string;
function GetFullServiceName(const ANomeServico: string): string;
function GetInstancePrefix: string;
function GetBackupFoldersSummary(const ARootDir: string): string;
function GetExtraFoldersList(const AExtraFolders: string): TArray<string>;
function NormalizeDayKey(const ADayName: string): string;
function DetectDefaultGbakPath(const ARootDir: string): string;
function NormalizeDestPath(const APath: string): string;
function DefaultConfig: TAppConfig;
function LoadAppConfig(out AMigratedPassword: Boolean): TAppConfig;
procedure SaveAppConfig(const ACfg: TAppConfig);
function LoadAutoState: TAutoState;
procedure SaveAutoState(const AState: TAutoState);
function LoadStoredCredentials: TStoredCredentials;
procedure SaveStoredCredentials(const ACreds: TStoredCredentials);
procedure ApplyRestrictedAcl(const ATargetPath: string; AIsDir: Boolean);
procedure TriggerImmediateBackupMarker;

implementation

uses
  uLogger,
  uDpapi,
  uProcessRunner;

const
  SYSTEM_SID = 'S-1-5-18';
  ADMINS_SID = 'S-1-5-32-544';

function GetDefaultSystemDir: string;
begin
  Result := GetSystemRootDir;
end;

function GetBkpDir: string;
begin
  Result := TPath.Combine(GetDefaultSystemDir, LOGS_FOLDER_NAME);
end;

function GetConfigFilePath: string;
begin
  Result := TPath.Combine(GetBkpDir, 'BKPAGENDA.INI');
end;

function GetAutoStateFilePath: string;
begin
  Result := TPath.Combine(GetBkpDir, 'BKPAUTOMATICO.INI');
end;

function GetMessageDir: string;
begin
  Result := TPath.Combine(GetBkpDir, 'Message');
end;

function GetImmediateTriggerFile: string;
begin
  Result := TPath.Combine(GetMessageDir, 'backup-imediato.syn');
end;

// Deriva sufixo padrão a partir do primeiro diretório após a letra do drive,
// removendo 'SYNDATA-', 'SYNDATA_' e 'SYNDATA' (mesma regra de SyndataBackupConfig).
function DeriveServiceSuffix(const APath: string): string;
var
  Clean, FirstDir: string;
  SlashPos: Integer;
begin
  Clean := Trim(APath);
  if (Length(Clean) >= 3) and (Clean[2] = ':') and (Clean[3] = '\') then
    Clean := Copy(Clean, 4, MaxInt);
  SlashPos := Pos('\', Clean);
  if SlashPos > 0 then
    FirstDir := Copy(Clean, 1, SlashPos - 1)
  else
    FirstDir := Clean;

  FirstDir := UpperCase(FirstDir);
  FirstDir := FirstDir.Replace('SYNDATA-', '')
                      .Replace('SYNDATA_', '')
                      .Replace('SYNDATA', '');
  FirstDir := TRegEx.Replace(FirstDir, '[^A-Z0-9_]', '');
  Result := FirstDir;
end;

function GetFullServiceName(const ANomeServico: string): string;
var
  Suffix: string;
begin
  Suffix := Trim(ANomeServico);
  if Suffix = '' then
    Result := 'SyndataBackup'
  else
    Result := 'SyndataBackup_' + Suffix;
end;

function GetInstancePrefix: string;
var
  Suffix: string;
begin
  Suffix := DeriveServiceSuffix(GetDefaultSystemDir);
  Result := GetFullServiceName(Suffix);
end;

function NormalizeDayKey(const ADayName: string): string;
begin
  Result := UpperCase(Trim(ADayName))
    .Replace('ÇÁ', 'CA')
    .Replace('Ç', 'C')
    .Replace('Á', 'A')
    .Replace('Ã', 'A')
    .Replace('É', 'E');
end;

function NormalizeDestPath(const APath: string): string;
var
  S: string;
  Idx: Integer;
begin
  S := ExcludeTrailingPathDelimiter(Trim(APath).Replace('/', '\'));
  Idx := Pos('\DROPBOX', UpperCase(S));
  if Idx > 0 then
    S := Copy(S, 1, Idx - 1);
  Result := ExcludeTrailingPathDelimiter(S);
end;

function IsOs64Bit: Boolean;
var
  SysInfo: TSystemInfo;
begin
  ZeroMemory(@SysInfo, SizeOf(SysInfo));
  GetNativeSystemInfo(SysInfo);
  // 9 = PROCESSOR_ARCHITECTURE_AMD64, 12 = PROCESSOR_ARCHITECTURE_ARM64
  Result := (SysInfo.wProcessorArchitecture = 9) or (SysInfo.wProcessorArchitecture = 12);
end;

function FindGbakInSubdirs(const ABaseDir, APreferToken, AExcludeToken: string): string;
var
  Dirs: TArray<string>;
  D, Candidate, Leaf: string;
begin
  Result := '';
  if not TDirectory.Exists(ABaseDir) then
    Exit;
  try
    Dirs := TDirectory.GetDirectories(ABaseDir);
    for D in Dirs do
    begin
      Leaf := LowerCase(ExtractFileName(D));
      if (AExcludeToken <> '') and (Pos(LowerCase(AExcludeToken), Leaf) > 0) then
        Continue;
      if (APreferToken <> '') and (Pos(LowerCase(APreferToken), Leaf) = 0) then
        Continue;
      Candidate := TPath.Combine(D, 'gbak.exe');
      if TFile.Exists(Candidate) then
        Exit(Candidate);
    end;
  except
  end;
end;

function DetectDefaultGbakPath(const ARootDir: string): string;
var
  FbRoot, Preferred, Fallback, Found: string;
  Is64: Boolean;
  Candidates: TArray<string>;
  C: string;
begin
  Is64 := IsOs64Bit;
  FbRoot := TPath.Combine(ARootDir, 'firebird');

  if Is64 then
  begin
    Preferred := TPath.Combine(FbRoot, 'Firebird-3.0.10_64\gbak.exe');
    Fallback  := TPath.Combine(FbRoot, 'Firebird-3.0.10_32\gbak.exe');
    if TFile.Exists(Preferred) then Exit(Preferred);
    Found := FindGbakInSubdirs(FbRoot, '64', '');
    if Found <> '' then Exit(Found);
    if TFile.Exists(Fallback) then Exit(Fallback);
    Found := FindGbakInSubdirs(FbRoot, '', '');
    if Found <> '' then Exit(Found);

    Candidates := [
      'C:\Program Files\Firebird\Firebird_3_0\gbak.exe',
      'C:\Program Files (x86)\Firebird\Firebird_3_0\gbak.exe'
    ];
    for C in Candidates do
      if TFile.Exists(C) then Exit(C);
    Found := FindGbakInSubdirs('C:\Program Files\Firebird', '', '');
    if Found <> '' then Exit(Found);
    Found := FindGbakInSubdirs('C:\Program Files (x86)\Firebird', '', '');
    if Found <> '' then Exit(Found);

    Result := Preferred;
  end
  else
  begin
    Preferred := TPath.Combine(FbRoot, 'Firebird-3.0.10_32\gbak.exe');
    if TFile.Exists(Preferred) then Exit(Preferred);
    Found := FindGbakInSubdirs(FbRoot, '32', '64');
    if Found <> '' then Exit(Found);
    Found := FindGbakInSubdirs(FbRoot, '', '64');
    if Found <> '' then Exit(Found);

    if TFile.Exists('C:\Program Files\Firebird\Firebird_3_0\gbak.exe') then
      Exit('C:\Program Files\Firebird\Firebird_3_0\gbak.exe');
    Found := FindGbakInSubdirs('C:\Program Files\Firebird', '', '64');
    if Found <> '' then Exit(Found);

    Result := Preferred;
  end;
end;

function GetBackupFoldersSummary(const ARootDir: string): string;
var
  FolderName, FullPath, Status: string;
begin
  Result := '';
  for FolderName in BACKUP_FOLDERS do
  begin
    FullPath := TPath.Combine(ARootDir, FolderName);
    if TDirectory.Exists(FullPath) then
      Status := 'OK'
    else
      Status := 'não encontrada';

    if Result <> '' then
      Result := Result + '  |  ';
    Result := Result + FolderName + ' (' + Status + ')';
  end;
end;

function GetExtraFoldersList(const AExtraFolders: string): TArray<string>;
var
  Parts: TArray<string>;
  Item, Clean: string;
  Count: Integer;
begin
  SetLength(Result, 0);
  if Trim(AExtraFolders) = '' then
    Exit;
  Parts := AExtraFolders.Split([';']);
  Count := 0;
  for Item in Parts do
  begin
    Clean := ExcludeTrailingPathDelimiter(Trim(Item));
    if Clean <> '' then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := Clean;
      Inc(Count);
    end;
  end;
end;

function DefaultConfig: TAppConfig;
var
  I: Integer;
  RootDir: string;
begin
  RootDir := GetDefaultSystemDir;
  Result.DestPath := '';
  Result.VolumeOption := 'UNICO';
  Result.RetentionDays := 5;
  Result.UnidadeBkp := 'INTERNA';
  Result.IniciarBackupSeg := 60;
  Result.TipoDrive := '';
  Result.NomeVolumeUnidade := '';
  Result.NomeServico := DeriveServiceSuffix(RootDir);
  Result.GbakPath := DetectDefaultGbakPath(RootDir);
  Result.ExtraFolders := '';

  for I := 0 to 6 do
    Result.DiasMarcados[I] := False;
  for I := 0 to 23 do
    Result.HorariosMarcados[I] := False;

  Result.RemoteEnabled := False;
  Result.RemoteAttachBackup := True;
  Result.RemoteUser := '';
  Result.RemoteCopy := '';
  Result.RemoteHost := '';
  Result.RemotePort := 587;
  Result.RemoteSsl := False;
  Result.RemoteTls := True;
  Result.RemotePassPlain := '';
  Result.SupportContact := '';
end;

procedure ApplyRestrictedAcl(const ATargetPath: string; AIsDir: Boolean);
begin
  // Mantém permissões normais herdadas do Windows para que o usuário possa
  // abrir e gerenciar HistoricoAutoBKP (logs e arquivos .INI).
  // Senhas continuam protegidas via Windows DPAPI (DPAPI:...).
end;

function LoadAppConfig(out AMigratedPassword: Boolean): TAppConfig;
var
  Ini: TMemIniFile;
  CfgPath, LegacyPath, RawPass, Key, Val: string;
  I: Integer;
begin
  AMigratedPassword := False;
  Result := DefaultConfig;

  CfgPath := GetConfigFilePath;
  if not TFile.Exists(CfgPath) then
  begin
    // Compatibilidade: lê BKP\BKPAGENDA.INI legado (sem travar a pasta) se existir
    LegacyPath := TPath.Combine(TPath.Combine(GetDefaultSystemDir, 'BKP'), 'BKPAGENDA.INI');
    if TFile.Exists(LegacyPath) then
      CfgPath := LegacyPath
    else
    begin
      // Compatibilidade: tenta ler AutoBkp\config.ini se BKPAGENDA.INI ainda não existir
      LegacyPath := TPath.Combine(TPath.Combine(GetAppDir, 'AutoBkp'), 'config.ini');
      if TFile.Exists(LegacyPath) then
      begin
        try
          Ini := TMemIniFile.Create(LegacyPath, TEncoding.UTF8);
          try
            Result.DestPath := NormalizeDestPath(Ini.ReadString('Settings', 'dest_path', ''));
            Result.GbakPath := Trim(Ini.ReadString('Settings', 'gbak_path', Result.GbakPath));
            Result.RetentionDays := Ini.ReadInteger('Settings', 'retention_days', 5);
            Result.RemoteHost := Trim(Ini.ReadString('Settings', 'remote_host', ''));
            Result.RemoteUser := Trim(Ini.ReadString('Settings', 'remote_user', ''));
            RawPass := Ini.ReadString('Settings', 'remote_pass', '');
            Result.RemotePassPlain := UnprotectSecret(RawPass, AMigratedPassword);
          finally
            Ini.Free;
          end;
        except
        end;
      end;
      Exit;
    end;
  end;

  try
    Ini := TMemIniFile.Create(CfgPath, TEncoding.UTF8);
    try
      // [SYNDATA]
      Result.DestPath := NormalizeDestPath(Ini.ReadString('SYNDATA', 'PASTABKP', ''));
      Result.VolumeOption := UpperCase(Trim(Ini.ReadString('SYNDATA', 'VOLUME', 'UNICO')));
      if Result.VolumeOption = '' then
        Result.VolumeOption := 'UNICO';
      Result.RetentionDays := Ini.ReadInteger('SYNDATA', 'DIASBKP', 5);
      if Result.RetentionDays < 0 then
        Result.RetentionDays := 0;
      Result.UnidadeBkp := UpperCase(Trim(Ini.ReadString('SYNDATA', 'UNIDADE_BKP', 'INTERNA')));
      if (Result.UnidadeBkp <> 'INTERNA') and (Result.UnidadeBkp <> 'EXTERNA') then
        Result.UnidadeBkp := 'INTERNA';
      Result.IniciarBackupSeg := Ini.ReadInteger('SYNDATA', 'INICIAR_BACKUP', 60);
      if Result.IniciarBackupSeg < 0 then
        Result.IniciarBackupSeg := 60;
      Result.TipoDrive := Trim(Ini.ReadString('SYNDATA', 'TIPO_DRIVE', ''));
      Result.NomeVolumeUnidade := Trim(Ini.ReadString('SYNDATA', 'NOME_VOLUME_UNIDADE', ''));
      Result.NomeServico := Trim(Ini.ReadString('SYNDATA', 'NOME_SERVICO', Result.NomeServico));
      Result.GbakPath := Trim(Ini.ReadString('SYNDATA', 'GBAK_PATH', Result.GbakPath));
      if (Result.GbakPath = '') or (not TFile.Exists(Result.GbakPath)) then
        Result.GbakPath := DetectDefaultGbakPath(GetDefaultSystemDir);
      Result.ExtraFolders := Trim(Ini.ReadString('SYNDATA', 'PASTAS_EXTRAS', ''));

      // [DIAS]
      for I := 0 to 6 do
      begin
        Val := UpperCase(Trim(Ini.ReadString('DIAS', DAY_KEYS[I], 'N')));
        Result.DiasMarcados[I] := (Val = 'S');
      end;

      // [HORARIOS]
      for I := 0 to 23 do
      begin
        Key := Format('H%.2d00', [I]);
        Val := UpperCase(Trim(Ini.ReadString('HORARIOS', Key, 'N')));
        Result.HorariosMarcados[I] := (Val = 'S');
      end;

      // [TRANSMISSAO]
      Result.RemoteUser := Trim(Ini.ReadString('TRANSMISSAO', 'CONTA', ''));
      Result.RemoteCopy := Trim(Ini.ReadString('TRANSMISSAO', 'COPIA', ''));
      Result.RemoteHost := Trim(Ini.ReadString('TRANSMISSAO', 'HOST', ''));
      Result.RemotePort := Ini.ReadInteger('TRANSMISSAO', 'PORTA', 587);
      Result.RemoteSsl := SameText(Trim(Ini.ReadString('TRANSMISSAO', 'SSL', 'N')), 'S');
      Result.RemoteTls := SameText(Trim(Ini.ReadString('TRANSMISSAO', 'TLS', 'N')), 'S');
      Val := UpperCase(Trim(Ini.ReadString('TRANSMISSAO', 'ATIVO', '')));
      if Val <> '' then
        Result.RemoteEnabled := (Val = 'S')
      else
        Result.RemoteEnabled := (Result.RemoteUser <> '') and (Result.RemoteHost <> '');
      Result.RemoteAttachBackup := not SameText(Trim(Ini.ReadString('TRANSMISSAO', 'ANEXAR_BACKUP', 'S')), 'N');
      Result.SupportContact := Trim(Ini.ReadString('TRANSMISSAO', 'CONTATO_SUPORTE', ''));
      RawPass := Ini.ReadString('TRANSMISSAO', 'ACESSO', '');
      Result.RemotePassPlain := UnprotectSecret(RawPass, AMigratedPassword);
    finally
      Ini.Free;
    end;

    if AMigratedPassword and (Result.RemotePassPlain <> '') then
    begin
      try
        SaveAppConfig(Result);
        LogEvent('Credencial ACESSO migrada automaticamente para proteção Windows DPAPI.', 'INFO');
      except
        on E: Exception do
          LogEvent('Aviso: falha ao migrar ACESSO para DPAPI: ' + E.Message, 'WARN');
      end;
    end;
  except
    on E: Exception do
    begin
      LogEvent('Erro ao ler BKPAGENDA.INI: ' + E.Message, 'ERRO');
      Result := DefaultConfig;
    end;
  end;
end;

procedure SaveAppConfig(const ACfg: TAppConfig);
var
  Ini: TMemIniFile;
  CfgDir, CfgPath, EncPass, Key: string;
  I, RetDays, InitSec: Integer;
begin
  CfgDir := GetBkpDir;
  if not TDirectory.Exists(CfgDir) then
    TDirectory.CreateDirectory(CfgDir);
  ApplyRestrictedAcl(CfgDir, True);

  CfgPath := GetConfigFilePath;
  RetDays := ACfg.RetentionDays;
  if RetDays < 0 then RetDays := 0;
  InitSec := ACfg.IniciarBackupSeg;
  if InitSec < 0 then InitSec := 60;

  if ACfg.RemotePassPlain <> '' then
    EncPass := ProtectSecret(ACfg.RemotePassPlain)
  else
    EncPass := '';

  Ini := TMemIniFile.Create(CfgPath, TEncoding.UTF8);
  try
    // [SYNDATA]
    Ini.WriteString('SYNDATA', 'PASTABKP', NormalizeDestPath(ACfg.DestPath));
    Ini.WriteString('SYNDATA', 'VOLUME', UpperCase(Trim(ACfg.VolumeOption)));
    Ini.WriteInteger('SYNDATA', 'DIASBKP', RetDays);
    Ini.WriteString('SYNDATA', 'UNIDADE_BKP', UpperCase(Trim(ACfg.UnidadeBkp)));
    Ini.WriteInteger('SYNDATA', 'INICIAR_BACKUP', InitSec);
    Ini.WriteString('SYNDATA', 'TIPO_DRIVE', Trim(ACfg.TipoDrive));
    Ini.WriteString('SYNDATA', 'NOME_VOLUME_UNIDADE', Trim(ACfg.NomeVolumeUnidade));
    Ini.WriteString('SYNDATA', 'NOME_SERVICO', Trim(ACfg.NomeServico));
    Ini.WriteString('SYNDATA', 'GBAK_PATH', Trim(ACfg.GbakPath));
    Ini.WriteString('SYNDATA', 'PASTAS_EXTRAS', Trim(ACfg.ExtraFolders));

    // Recria [DIAS] e [HORARIOS] (seguindo regra de btnConfirmarClick)
    Ini.EraseSection('DIAS');
    for I := 0 to 6 do
      if ACfg.DiasMarcados[I] then
        Ini.WriteString('DIAS', DAY_KEYS[I], 'S');

    Ini.EraseSection('HORARIOS');
    for I := 0 to 23 do
      if ACfg.HorariosMarcados[I] then
      begin
        Key := Format('H%.2d00', [I]);
        Ini.WriteString('HORARIOS', Key, 'S');
      end;

    // [TRANSMISSAO]
    if ACfg.RemoteEnabled then
      Ini.WriteString('TRANSMISSAO', 'ATIVO', 'S')
    else
      Ini.WriteString('TRANSMISSAO', 'ATIVO', 'N');
    if ACfg.RemoteAttachBackup then
      Ini.WriteString('TRANSMISSAO', 'ANEXAR_BACKUP', 'S')
    else
      Ini.WriteString('TRANSMISSAO', 'ANEXAR_BACKUP', 'N');
    Ini.WriteString('TRANSMISSAO', 'CONTA', Trim(ACfg.RemoteUser));
    Ini.WriteString('TRANSMISSAO', 'COPIA', Trim(ACfg.RemoteCopy));
    Ini.WriteString('TRANSMISSAO', 'HOST', Trim(ACfg.RemoteHost));
    Ini.WriteInteger('TRANSMISSAO', 'PORTA', ACfg.RemotePort);
    if ACfg.RemoteSsl then
      Ini.WriteString('TRANSMISSAO', 'SSL', 'S')
    else
      Ini.WriteString('TRANSMISSAO', 'SSL', 'N');
    if ACfg.RemoteTls then
      Ini.WriteString('TRANSMISSAO', 'TLS', 'S')
    else
      Ini.WriteString('TRANSMISSAO', 'TLS', 'N');
    Ini.WriteString('TRANSMISSAO', 'ACESSO', EncPass);
    Ini.WriteString('TRANSMISSAO', 'CONTATO_SUPORTE', Trim(ACfg.SupportContact));

    Ini.UpdateFile;
  finally
    Ini.Free;
  end;

  ApplyRestrictedAcl(CfgPath, False);
end;

function LoadAutoState: TAutoState;
var
  Ini: TMemIniFile;
  Path: string;
begin
  Result.DataUltimoBkp := '';
  Result.DtHoraExecBackupAuto := '';
  Result.DataUltimoBkpDropbox := '';
  Result.DataEnvioLogErro := '';
  Result.BkpSequencial := 0;
  Result.BackupAutoDesativado := False;
  Result.BackupDropboxDesativado := False;
  Result.BackupDropboxForcado := False;

  Path := GetAutoStateFilePath;
  if not TFile.Exists(Path) then
  begin
    Path := TPath.Combine(TPath.Combine(GetDefaultSystemDir, 'BKP'), 'BKPAUTOMATICO.INI');
    if not TFile.Exists(Path) then
      Exit;
  end;

  try
    Ini := TMemIniFile.Create(Path, TEncoding.UTF8);
    try
      Result.DataUltimoBkp := Trim(Ini.ReadString('SYNDATA', 'DATA_ULTIMO_BKP', ''));
      Result.DtHoraExecBackupAuto := Trim(Ini.ReadString('SYNDATA', 'DT_HORA_EXEC_BACKUP_AUTO', ''));
      Result.DataUltimoBkpDropbox := Trim(Ini.ReadString('SYNDATA', 'DATA_ULTIMO_BKP_DROPBOX', ''));
      Result.DataEnvioLogErro := Trim(Ini.ReadString('SYNDATA', 'DATA_ENVIO_LOG_ERRO', ''));
      Result.BkpSequencial := Ini.ReadInteger('SYNDATA', 'BKP_SEQUENCIAL', 0);
      Result.BackupAutoDesativado := SameText(Trim(Ini.ReadString('SYNDATA', 'BACKUP_AUTO_DESATIVADO', 'N')), 'S');
      Result.BackupDropboxDesativado := SameText(Trim(Ini.ReadString('SYNDATA', 'BACKUP_DROPBOX_DESATIVADO', 'N')), 'S');
      Result.BackupDropboxForcado := SameText(Trim(Ini.ReadString('SYNDATA', 'BACKUP_DROPBOX_FORCADO', 'N')), 'S');
    finally
      Ini.Free;
    end;
  except
    on E: Exception do
      LogEvent('Aviso: erro ao ler BKPAUTOMATICO.INI: ' + E.Message, 'WARN');
  end;
end;

procedure SaveAutoState(const AState: TAutoState);
var
  Ini: TMemIniFile;
  Dir, Path: string;
begin
  Dir := GetBkpDir;
  if not TDirectory.Exists(Dir) then
    TDirectory.CreateDirectory(Dir);

  Path := GetAutoStateFilePath;
  Ini := TMemIniFile.Create(Path, TEncoding.UTF8);
  try
    Ini.WriteString('SYNDATA', 'DATA_ULTIMO_BKP', AState.DataUltimoBkp);
    Ini.WriteString('SYNDATA', 'DT_HORA_EXEC_BACKUP_AUTO', AState.DtHoraExecBackupAuto);
    Ini.WriteString('SYNDATA', 'DATA_ULTIMO_BKP_DROPBOX', AState.DataUltimoBkpDropbox);
    Ini.WriteString('SYNDATA', 'DATA_ENVIO_LOG_ERRO', AState.DataEnvioLogErro);
    Ini.WriteInteger('SYNDATA', 'BKP_SEQUENCIAL', AState.BkpSequencial);
    if AState.BackupAutoDesativado then
      Ini.WriteString('SYNDATA', 'BACKUP_AUTO_DESATIVADO', 'S')
    else
      Ini.WriteString('SYNDATA', 'BACKUP_AUTO_DESATIVADO', 'N');
    if AState.BackupDropboxDesativado then
      Ini.WriteString('SYNDATA', 'BACKUP_DROPBOX_DESATIVADO', 'S')
    else
      Ini.WriteString('SYNDATA', 'BACKUP_DROPBOX_DESATIVADO', 'N');
    if AState.BackupDropboxForcado then
      Ini.WriteString('SYNDATA', 'BACKUP_DROPBOX_FORCADO', 'S')
    else
      Ini.WriteString('SYNDATA', 'BACKUP_DROPBOX_FORCADO', 'N');
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
end;

procedure TriggerImmediateBackupMarker;
var
  MsgDir, TriggerFile: string;
begin
  try
    MsgDir := GetMessageDir;
    if not TDirectory.Exists(MsgDir) then
      TDirectory.CreateDirectory(MsgDir);
    TriggerFile := GetImmediateTriggerFile;
    TFile.WriteAllText(TriggerFile, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now), TEncoding.UTF8);
  except
  end;
end;

function LoadStoredCredentials: TStoredCredentials;
var
  Ini: TMemIniFile;
  CfgPath: string;
  MigDummy: Boolean;
begin
  Result.DbUser := '';
  Result.DbPassPlain := '';
  Result.DropboxAppKey := '';
  Result.DropboxAppSecretPlain := '';
  Result.DropboxRefreshTokenPlain := '';
  Result.DropboxAccessTokenPlain := '';

  CfgPath := GetConfigFilePath;
  if not TFile.Exists(CfgPath) then
    Exit;

  try
    Ini := TMemIniFile.Create(CfgPath, TEncoding.UTF8);
    try
      Result.DbUser := Trim(Ini.ReadString('FIREBIRD', 'DB_USER', ''));
      Result.DbPassPlain := UnprotectSecret(Ini.ReadString('FIREBIRD', 'DB_PASS', ''), MigDummy);
      Result.DropboxAppKey := Trim(Ini.ReadString('DROPBOX', 'APP_KEY', ''));
      Result.DropboxAppSecretPlain := UnprotectSecret(Ini.ReadString('DROPBOX', 'APP_SECRET', ''), MigDummy);
      Result.DropboxRefreshTokenPlain := UnprotectSecret(Ini.ReadString('DROPBOX', 'REFRESH_TOKEN', ''), MigDummy);
      Result.DropboxAccessTokenPlain := UnprotectSecret(Ini.ReadString('DROPBOX', 'ACCESS_TOKEN', ''), MigDummy);
    finally
      Ini.Free;
    end;
  except
    on E: Exception do
      LogEvent('Aviso: falha ao ler credenciais em BKPAGENDA.INI: ' + E.Message, 'WARN');
  end;
end;

procedure SaveStoredCredentials(const ACreds: TStoredCredentials);
var
  Ini: TMemIniFile;
  CfgDir, CfgPath: string;
begin
  CfgDir := GetBkpDir;
  if not TDirectory.Exists(CfgDir) then
    TDirectory.CreateDirectory(CfgDir);
  ApplyRestrictedAcl(CfgDir, True);

  CfgPath := GetConfigFilePath;
  Ini := TMemIniFile.Create(CfgPath, TEncoding.UTF8);
  try
    Ini.WriteString('FIREBIRD', 'DB_USER', Trim(ACreds.DbUser));
    Ini.WriteString('FIREBIRD', 'DB_PASS', ProtectSecret(ACreds.DbPassPlain));
    Ini.WriteString('DROPBOX', 'APP_KEY', Trim(ACreds.DropboxAppKey));
    Ini.WriteString('DROPBOX', 'APP_SECRET', ProtectSecret(ACreds.DropboxAppSecretPlain));
    Ini.WriteString('DROPBOX', 'REFRESH_TOKEN', ProtectSecret(ACreds.DropboxRefreshTokenPlain));
    Ini.WriteString('DROPBOX', 'ACCESS_TOKEN', ProtectSecret(ACreds.DropboxAccessTokenPlain));
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;

  ApplyRestrictedAcl(CfgPath, False);
end;

end.
