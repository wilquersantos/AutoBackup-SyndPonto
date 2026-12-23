unit uDpapi;

{
  Proteção de segredos locais via Windows DPAPI (sem DLLs externas).
  Ao GRAVAR: usa sempre Windows DPAPI (CRYPTPROTECT_LOCAL_MACHINE + entropia + ACL restrita).
  Ao LER: aceita DPAPI:, OBSC: (legado Python) e Base64 + deslocamento (i mod 7)
          legado de BKPAGENDA.INI ([TRANSMISSAO] ACESSO) para compatibilidade transparente.
}

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.NetEncoding;

const
  DPAPI_PREFIX = 'DPAPI:';
  OBSC_PREFIX = 'OBSC:';

function ProtectSecret(const APlaintext: string): string;
function UnprotectSecret(const AStored: string; out ANeedsMigration: Boolean): string;
function DecodeSyndataAcesso(const AEncoded: string): string;

implementation

const
  CRYPTPROTECT_UI_FORBIDDEN = $00000001;
  CRYPTPROTECT_LOCAL_MACHINE = $00000004;
  APP_ENTROPY = 'AutomatizeBackup::Config::v1';

type
  TDataBlob = record
    cbData: DWORD;
    pbData: PByte;
  end;
  PDataBlob = ^TDataBlob;

function CryptProtectData(
  pDataIn: PDataBlob;
  szDataDescr: LPCWSTR;
  pOptionalEntropy: PDataBlob;
  pvReserved: Pointer;
  pPromptStruct: Pointer;
  dwFlags: DWORD;
  pDataOut: PDataBlob
): BOOL; stdcall; external 'crypt32.dll' name 'CryptProtectData';

function CryptUnprotectData(
  pDataIn: PDataBlob;
  ppszDataDescr: PLPWSTR;
  pOptionalEntropy: PDataBlob;
  pvReserved: Pointer;
  pPromptStruct: Pointer;
  dwFlags: DWORD;
  pDataOut: PDataBlob
): BOOL; stdcall; external 'crypt32.dll' name 'CryptUnprotectData';

function ReverseStringSimple(const S: string): string;
var
  I, Len: Integer;
begin
  Len := Length(S);
  SetLength(Result, Len);
  for I := 1 to Len do
    Result[I] := S[Len - I + 1];
end;

// Compatibilidade de leitura com BKPAGENDA.INI ([TRANSMISSAO] ACESSO):
// decodifica Base64 RFC 4648 e soma (i mod 7) com i 1-based.
function DecodeSyndataAcesso(const AEncoded: string): string;
var
  RawBytes, OutBytes: TBytes;
  I, Val: Integer;
begin
  Result := '';
  if Trim(AEncoded) = '' then
    Exit;
  try
    RawBytes := TNetEncoding.Base64String.DecodeStringToBytes(Trim(AEncoded));
    if Length(RawBytes) = 0 then
      Exit;
    SetLength(OutBytes, Length(RawBytes));
    for I := 0 to High(RawBytes) do
    begin
      Val := Integer(RawBytes[I]) + ((I + 1) mod 7);
      OutBytes[I] := Byte(Val and $FF);
    end;
    Result := TEncoding.ANSI.GetString(OutBytes);
  except
    Result := '';
  end;
end;

function ProtectSecret(const APlaintext: string): string;
var
  PlainBytes, EntropyBytes, EncBytes: TBytes;
  InBlob, EntropyBlob, OutBlob: TDataBlob;
  B64: string;
begin
  if APlaintext = '' then
    Exit('');

  PlainBytes := TEncoding.UTF8.GetBytes(APlaintext);
  EntropyBytes := TEncoding.ASCII.GetBytes(APP_ENTROPY);

  InBlob.cbData := Length(PlainBytes);
  InBlob.pbData := @PlainBytes[0];

  EntropyBlob.cbData := Length(EntropyBytes);
  EntropyBlob.pbData := @EntropyBytes[0];

  FillChar(OutBlob, SizeOf(OutBlob), 0);

  if not CryptProtectData(
    @InBlob,
    'AutomatizeBackup',
    @EntropyBlob,
    nil,
    nil,
    CRYPTPROTECT_UI_FORBIDDEN or CRYPTPROTECT_LOCAL_MACHINE,
    @OutBlob
  ) then
    RaiseLastOSError;

  try
    SetLength(EncBytes, OutBlob.cbData);
    if OutBlob.cbData > 0 then
      Move(OutBlob.pbData^, EncBytes[0], OutBlob.cbData);
  finally
    if OutBlob.pbData <> nil then
      LocalFree(HLOCAL(OutBlob.pbData));
  end;

  B64 := TNetEncoding.Base64String.EncodeBytesToString(EncBytes);
  Result := DPAPI_PREFIX + B64;
end;

function UnprotectSecret(const AStored: string; out ANeedsMigration: Boolean): string;
var
  EncBytes, EntropyBytes, DecBytes: TBytes;
  InBlob, EntropyBlob, OutBlob: TDataBlob;
  LegacyB64, DecSyndata: string;
begin
  ANeedsMigration := False;
  if AStored = '' then
    Exit('');

  if AStored.StartsWith(DPAPI_PREFIX) then
  begin
    try
      EncBytes := TNetEncoding.Base64String.DecodeStringToBytes(
        AStored.Substring(Length(DPAPI_PREFIX))
      );
      if Length(EncBytes) = 0 then
        Exit('');

      EntropyBytes := TEncoding.ASCII.GetBytes(APP_ENTROPY);
      InBlob.cbData := Length(EncBytes);
      InBlob.pbData := @EncBytes[0];
      EntropyBlob.cbData := Length(EntropyBytes);
      EntropyBlob.pbData := @EntropyBytes[0];
      FillChar(OutBlob, SizeOf(OutBlob), 0);

      if not CryptUnprotectData(
        @InBlob,
        nil,
        @EntropyBlob,
        nil,
        nil,
        CRYPTPROTECT_UI_FORBIDDEN,
        @OutBlob
      ) then
        Exit('');

      try
        SetLength(DecBytes, OutBlob.cbData);
        if OutBlob.cbData > 0 then
          Move(OutBlob.pbData^, DecBytes[0], OutBlob.cbData);
        Result := TEncoding.UTF8.GetString(DecBytes);
      finally
        if OutBlob.pbData <> nil then
          LocalFree(HLOCAL(OutBlob.pbData));
      end;
    except
      Result := '';
    end;
    Exit;
  end;

  // Migração transparente do formato legado OBSC: (Base64 invertido)
  if AStored.StartsWith(OBSC_PREFIX) then
  begin
    try
      LegacyB64 := ReverseStringSimple(AStored.Substring(Length(OBSC_PREFIX)));
      DecBytes := TNetEncoding.Base64String.DecodeStringToBytes(LegacyB64);
      Result := TEncoding.UTF8.GetString(DecBytes);
      ANeedsMigration := True;
    except
      Result := '';
    end;
    Exit;
  end;

  // Migração transparente do formato legado BKPAGENDA.INI (Base64 + i mod 7)
  DecSyndata := DecodeSyndataAcesso(AStored);
  if DecSyndata <> '' then
  begin
    ANeedsMigration := True;
    Result := DecSyndata;
    Exit;
  end;

  // Texto puro legado
  ANeedsMigration := True;
  Result := AStored;
end;

end.
