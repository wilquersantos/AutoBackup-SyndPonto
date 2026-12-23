unit uSecrets;

{
  Carregamento de credenciais (Banco Firebird e Dropbox) em ordem de prioridade:
    1. BKP\BKPAGENDA.INI ([FIREBIRD] e [DROPBOX], protegidos com Windows DPAPI + ACL restrita).
    2. Credenciais embutidas no build (geradas localmente em uSecretsLocal.inc via embed_secrets.py).
    3. Variáveis de ambiente ou arquivo .env.developer / .env (uso em desenvolvimento).

  AVISO DE SEGURANÇA:
  Segredos embutidos em executável distribuído ao cliente dificultam leitura trivial
  (strings), mas não impedem engenharia reversa técnica por quem possuir o .exe.
}

interface

uses
  System.SysUtils,
  System.Classes,
  System.IOUtils;

function GetDbCredentials(out AUser, APass: string): Boolean;
function GetDropboxCredentials(out AAppKey, AAppSecret, ARefreshToken: string): Boolean;
function GetDropboxAccessToken(out AAccessToken: string): Boolean;

implementation

uses
  uLogger,
  uConfig;

{$I uSecretsLocal.inc}

function DecodeMasked(const AData: array of Byte; ALen: Integer; const AMask: array of Byte): string;
var
  Buf: TBytes;
  I, MaskLen: Integer;
begin
  Result := '';
  if ALen <= 0 then
    Exit;
  MaskLen := Length(AMask);
  if MaskLen <= 0 then
    Exit;
  SetLength(Buf, ALen);
  for I := 0 to ALen - 1 do
    Buf[I] := AData[I] xor AMask[I mod MaskLen];
  Result := TEncoding.UTF8.GetString(Buf);
end;

function ReadEnvFromFile(const AFilePath, AKey: string): string;
var
  Lines: TStringList;
  I, EqPos: Integer;
  Line, V: string;
begin
  Result := '';
  if not TFile.Exists(AFilePath) then
    Exit;

  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(AFilePath, TEncoding.UTF8);
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[I]);
      if (Line = '') or Line.StartsWith('#') then
        Continue;
      EqPos := Pos('=', Line);
      if EqPos <= 1 then
        Continue;
      if SameText(Trim(Copy(Line, 1, EqPos - 1)), AKey) then
      begin
        V := Trim(Copy(Line, EqPos + 1, MaxInt));
        if (Length(V) >= 2) and
           (((V[1] = '"') and (V[Length(V)] = '"')) or
            ((V[1] = '''') and (V[Length(V)] = ''''))) then
          V := Copy(V, 2, Length(V) - 2);
        Exit(V);
      end;
    end;
  finally
    Lines.Free;
  end;
end;

function ReadEnvValue(const AKey: string): string;
const
  EnvFiles: array[0..1] of string = ('.env.developer', '.env');
var
  Dirs: TArray<string>;
  DirPath, EnvName, Val: string;
begin
  Result := Trim(GetEnvironmentVariable(AKey));
  if Result <> '' then
    Exit;

  Dirs := [GetAppDir, GetSystemRootDir, ExtractFileDir(GetAppDir)];
  for DirPath in Dirs do
  begin
    if DirPath = '' then
      Continue;
    for EnvName in EnvFiles do
    begin
      Val := ReadEnvFromFile(TPath.Combine(DirPath, EnvName), AKey);
      if Val <> '' then
        Exit(Val);
    end;
  end;
  Result := '';
end;

function GetDbCredentials(out AUser, APass: string): Boolean;
var
  Stored: TStoredCredentials;
begin
  // 1. BKP\BKPAGENDA.INI (DPAPI — permite sobrescrever por cliente)
  Stored := LoadStoredCredentials;
  if (Stored.DbUser <> '') and (Stored.DbPassPlain <> '') then
  begin
    AUser := Stored.DbUser;
    APass := Stored.DbPassPlain;
    Exit(True);
  end;

  // 2. Credenciais embutidas no executável (uSecretsLocal.inc)
  AUser := DecodeMasked(EMB_DB_USER, EMB_DB_USER_LEN, EMB_MASK);
  APass := DecodeMasked(EMB_DB_PASS, EMB_DB_PASS_LEN, EMB_MASK);
  if (AUser <> '') and (APass <> '') then
    Exit(True);

  // 3. Ambiente / .env.developer / .env
  AUser := ReadEnvValue('DB_USER');
  APass := ReadEnvValue('DB_PASS');
  Result := (AUser <> '') and (APass <> '');
end;

function GetDropboxCredentials(out AAppKey, AAppSecret, ARefreshToken: string): Boolean;
var
  Stored: TStoredCredentials;
begin
  // 1. BKP\BKPAGENDA.INI (DPAPI)
  Stored := LoadStoredCredentials;
  if (Stored.DropboxAppKey <> '') and (Stored.DropboxAppSecretPlain <> '') and
     (Stored.DropboxRefreshTokenPlain <> '') then
  begin
    AAppKey := Stored.DropboxAppKey;
    AAppSecret := Stored.DropboxAppSecretPlain;
    ARefreshToken := Stored.DropboxRefreshTokenPlain;
    Exit(True);
  end;

  // 2. Credenciais embutidas no executável (uSecretsLocal.inc)
  AAppKey := DecodeMasked(EMB_DBX_KEY, EMB_DBX_KEY_LEN, EMB_MASK);
  AAppSecret := DecodeMasked(EMB_DBX_SECRET, EMB_DBX_SECRET_LEN, EMB_MASK);
  ARefreshToken := DecodeMasked(EMB_DBX_REFRESH, EMB_DBX_REFRESH_LEN, EMB_MASK);
  if (AAppKey <> '') and (AAppSecret <> '') and (ARefreshToken <> '') then
    Exit(True);

  // 3. Ambiente / .env.developer / .env
  AAppKey := ReadEnvValue('DROPBOX_APP_KEY');
  AAppSecret := ReadEnvValue('DROPBOX_APP_SECRET');
  ARefreshToken := ReadEnvValue('DROPBOX_REFRESH_TOKEN');
  Result := (AAppKey <> '') and (AAppSecret <> '') and (ARefreshToken <> '');
end;

function GetDropboxAccessToken(out AAccessToken: string): Boolean;
var
  Stored: TStoredCredentials;
begin
  // 1. BKP\BKPAGENDA.INI (DPAPI)
  Stored := LoadStoredCredentials;
  if Stored.DropboxAccessTokenPlain <> '' then
  begin
    AAccessToken := Stored.DropboxAccessTokenPlain;
    Exit(True);
  end;

  // 2. Token embutido (uSecretsLocal.inc)
  AAccessToken := DecodeMasked(EMB_DBX_TOKEN, EMB_DBX_TOKEN_LEN, EMB_MASK);
  if AAccessToken <> '' then
    Exit(True);

  // 3. Ambiente / .env.developer / .env
  AAccessToken := ReadEnvValue('DROPBOX_ACCESS_TOKEN');
  if AAccessToken = '' then
    AAccessToken := ReadEnvValue('DROPBOX_TOKEN');
  Result := AAccessToken <> '';
end;

end.
