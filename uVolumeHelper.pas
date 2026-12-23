unit uVolumeHelper;

(*
  Gerenciamento de unidade externa conforme SyndataBackupConfig / SyndataBackupService:
  - Identificação via GetDriveTypeW e mountvol X: /L.
  - DRIVE_FIXED: desmonta com mountvol X: /d e remonta com mountvol X: \\?\Volume{...}.
  - DRIVE_REMOVABLE / DRIVE_CDROM: IOCTLs via CreateFileW('\\.\X:').
*)

interface

uses
  Winapi.Windows,
  System.SysUtils;

function GetDriveLetterFromPath(const APath: string): string;
function GetDriveTypeName(const APath: string): string;
function GetVolumeGuidForDrive(const ADriveLetter: string): string;
function MountExternalDrive(
  const ADriveLetter, ATipoDrive, AVolumeGuid: string;
  out AError: string
): Boolean;
function UnmountExternalDrive(
  const ADriveLetter, ATipoDrive: string;
  out AError: string
): Boolean;

implementation

uses
  uLogger,
  uProcessRunner;

const
  FSCTL_LOCK_VOLUME            = $00090018;
  FSCTL_DISMOUNT_VOLUME        = $00090020;
  IOCTL_STORAGE_MEDIA_REMOVAL  = $002D4804;
  IOCTL_STORAGE_EJECT_MEDIA    = $002D4808;
  IOCTL_STORAGE_LOAD_MEDIA     = $002D480C;

type
  TPreventMediaRemoval = packed record
    PreventMediaRemoval: ByteBool;
  end;

function GetDriveLetterFromPath(const APath: string): string;
var
  S: string;
begin
  S := Trim(APath);
  if (Length(S) >= 2) and (S[2] = ':') then
    Result := UpperCase(S[1]) + ':'
  else
    Result := '';
end;

function GetDriveTypeName(const APath: string): string;
var
  Letter, Root: string;
  DT: UINT;
begin
  Letter := GetDriveLetterFromPath(APath);
  if Letter = '' then
    Exit('DRIVE_UNKNOWN');
  Root := Letter + '\';
  DT := GetDriveTypeW(PChar(Root));
  case DT of
    DRIVE_REMOVABLE: Result := 'DRIVE_REMOVABLE';
    DRIVE_FIXED:     Result := 'DRIVE_FIXED';
    DRIVE_REMOTE:    Result := 'DRIVE_REMOTE';
    DRIVE_CDROM:     Result := 'DRIVE_CDROM';
    DRIVE_RAMDISK:   Result := 'DRIVE_RAMDISK';
  else
    Result := 'DRIVE_UNKNOWN';
  end;
end;

function GetVolumeGuidForDrive(const ADriveLetter: string): string;
var
  OutText, ErrText, Line: string;
  RC: DWORD;
  TimedOut: Boolean;
begin
  Result := '';
  if ADriveLetter = '' then
    Exit;

  RC := RunProcessBounded(
    Format('mountvol %s /L', [ADriveLetter]),
    nil,
    10000,
    OutText,
    ErrText,
    TimedOut,
    True
  );
  if TimedOut or (RC <> 0) then
    Exit;

  Line := Trim(OutText);
  if Pos('\\?\Volume{', Line) > 0 then
    Result := Trim(Copy(Line, Pos('\\?\Volume{', Line), MaxInt));
end;

function MountExternalDrive(
  const ADriveLetter, ATipoDrive, AVolumeGuid: string;
  out AError: string
): Boolean;
var
  OutText, ErrText: string;
  RC: DWORD;
  TimedOut: Boolean;
  H: THandle;
  BytesRet: DWORD;
begin
  Result := False;
  AError := '';

  if ADriveLetter = '' then
  begin
    AError := 'Letra de unidade inválida.';
    Exit;
  end;

  if SameText(ATipoDrive, 'DRIVE_FIXED') then
  begin
    if Trim(AVolumeGuid) = '' then
    begin
      AError := 'GUID do volume (NOME_VOLUME_UNIDADE) não informado.';
      Exit;
    end;
    RC := RunProcessBounded(
      Format('mountvol %s %s', [ADriveLetter, Trim(AVolumeGuid)]),
      nil,
      15000,
      OutText,
      ErrText,
      TimedOut,
      True
    );
    if TimedOut or (RC <> 0) then
    begin
      AError := 'Falha ao montar volume fixo: ' + Trim(OutText + ' ' + ErrText);
      Exit;
    end;
    LogEvent(Format('Unidade externa fixa %s montada.', [ADriveLetter]), 'INFO');
    Result := True;
  end
  else if SameText(ATipoDrive, 'DRIVE_REMOVABLE') or SameText(ATipoDrive, 'DRIVE_CDROM') then
  begin
    H := CreateFileW(
      PChar('\\.\' + ADriveLetter),
      GENERIC_READ or GENERIC_WRITE,
      FILE_SHARE_READ or FILE_SHARE_WRITE,
      nil,
      OPEN_EXISTING,
      0,
      0
    );
    if H = INVALID_HANDLE_VALUE then
    begin
      AError := 'Não foi possível abrir unidade removível: ' + SysErrorMessage(GetLastError);
      Exit;
    end;
    try
      BytesRet := 0;
      if not DeviceIoControl(H, IOCTL_STORAGE_LOAD_MEDIA, nil, 0, nil, 0, BytesRet, nil) then
        AError := 'Aviso IOCTL_STORAGE_LOAD_MEDIA: ' + SysErrorMessage(GetLastError);
      Result := True;
    finally
      CloseHandle(H);
    end;
  end
  else
  begin
    // Tipo desconhecido ou de rede: não força montagem
    Result := True;
  end;
end;

function UnmountExternalDrive(
  const ADriveLetter, ATipoDrive: string;
  out AError: string
): Boolean;
var
  OutText, ErrText: string;
  RC: DWORD;
  TimedOut: Boolean;
  H: THandle;
  BytesRet: DWORD;
  PMR: TPreventMediaRemoval;
begin
  Result := False;
  AError := '';

  if ADriveLetter = '' then
  begin
    AError := 'Letra de unidade inválida.';
    Exit;
  end;

  if SameText(ATipoDrive, 'DRIVE_FIXED') then
  begin
    RC := RunProcessBounded(
      Format('mountvol %s /d', [ADriveLetter]),
      nil,
      15000,
      OutText,
      ErrText,
      TimedOut,
      True
    );
    if TimedOut or (RC <> 0) then
    begin
      AError := 'Falha ao desmontar volume fixo: ' + Trim(OutText + ' ' + ErrText);
      Exit;
    end;
    LogEvent(Format('Unidade externa fixa %s desmontada.', [ADriveLetter]), 'INFO');
    Result := True;
  end
  else if SameText(ATipoDrive, 'DRIVE_REMOVABLE') or SameText(ATipoDrive, 'DRIVE_CDROM') then
  begin
    H := CreateFileW(
      PChar('\\.\' + ADriveLetter),
      GENERIC_READ or GENERIC_WRITE,
      FILE_SHARE_READ or FILE_SHARE_WRITE,
      nil,
      OPEN_EXISTING,
      0,
      0
    );
    if H = INVALID_HANDLE_VALUE then
    begin
      AError := 'Não foi possível abrir unidade removível: ' + SysErrorMessage(GetLastError);
      Exit;
    end;
    try
      BytesRet := 0;
      DeviceIoControl(H, FSCTL_LOCK_VOLUME, nil, 0, nil, 0, BytesRet, nil);
      DeviceIoControl(H, FSCTL_DISMOUNT_VOLUME, nil, 0, nil, 0, BytesRet, nil);
      PMR.PreventMediaRemoval := False;
      DeviceIoControl(H, IOCTL_STORAGE_MEDIA_REMOVAL, @PMR, SizeOf(PMR), nil, 0, BytesRet, nil);
      DeviceIoControl(H, IOCTL_STORAGE_EJECT_MEDIA, nil, 0, nil, 0, BytesRet, nil);
      LogEvent(Format('Unidade removível %s ejetada.', [ADriveLetter]), 'INFO');
      Result := True;
    finally
      CloseHandle(H);
    end;
  end
  else
    Result := True;
end;

end.
