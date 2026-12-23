unit uMutex;

interface

uses
  Winapi.Windows,
  System.SysUtils;

type
  TSingleInstanceLock = class
  private
    FHandle: THandle;
    FAcquired: Boolean;
    FErrorCode: string;
  public
    constructor Create(const AInstancePrefix: string);
    destructor Destroy; override;
    property Acquired: Boolean read FAcquired;
    property ErrorCode: string read FErrorCode;
  end;

implementation

const
  ERROR_ALREADY_EXISTS = 183;
  ERROR_ACCESS_DENIED = 5;

constructor TSingleInstanceLock.Create(const AInstancePrefix: string);
const
  Scopes: array[0..1] of string = ('Global', 'Local');
var
  I: Integer;
  MutexName: string;
  H: THandle;
  Err: DWORD;
begin
  inherited Create;
  FHandle := 0;
  FAcquired := False;
  FErrorCode := '';

  for I := Low(Scopes) to High(Scopes) do
  begin
    MutexName := Scopes[I] + '\AutomatizeBackup_' + AInstancePrefix;
    SetLastError(0);
    H := CreateMutexW(nil, False, PChar(MutexName));
    Err := GetLastError;
    if H <> 0 then
    begin
      if Err = ERROR_ALREADY_EXISTS then
      begin
        CloseHandle(H);
        FErrorCode := 'already_running';
        Exit;
      end;
      FHandle := H;
      FAcquired := True;
      Exit;
    end;

    if (Err = ERROR_ACCESS_DENIED) and (I = 0) then
      Continue;

    FErrorCode := 'winerror_' + IntToStr(Err);
    Exit;
  end;
end;

destructor TSingleInstanceLock.Destroy;
begin
  if FHandle <> 0 then
  begin
    CloseHandle(FHandle);
    FHandle := 0;
  end;
  inherited;
end;

end.
