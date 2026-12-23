unit uDailyPassword;

interface

uses
  System.SysUtils,
  System.DateUtils;

function GerarSenhaDoDia(const ADataReferencia: TDateTime; AOffsetDias: Integer = 0): string; overload;
function GerarSenhaDoDia(AOffsetDias: Integer = 0): string; overload;
function GerarSenhaDoDia(const ADataTexto: string; AOffsetDias: Integer = 0): string; overload;

function ValidarSenhaDoDia(
  const ASenhaDigitada: string;
  const ADataReferencia: TDateTime;
  AAceitarOntem: Boolean = False
): Boolean; overload;

function ValidarSenhaDoDia(
  const ASenhaDigitada: string;
  AAceitarOntem: Boolean = False
): Boolean; overload;

implementation

function ConstantTimeEquals(const A, B: string): Boolean;
var
  I, MaxLen: Integer;
  Diff: Cardinal;
  CA, CB: Word;
begin
  if Length(A) > Length(B) then
    MaxLen := Length(A)
  else
    MaxLen := Length(B);

  Diff := Cardinal(Length(A) xor Length(B));
  for I := 1 to MaxLen do
  begin
    if I <= Length(A) then CA := Ord(A[I]) else CA := 0;
    if I <= Length(B) then CB := Ord(B[I]) else CB := 0;
    Diff := Diff or Cardinal(CA xor CB);
  end;
  Result := Diff = 0;
end;

function ParseDataTexto(const ADataTexto: string): TDateTime;
var
  S: string;
  Parts: TArray<string>;
  Y, M, D: Word;
begin
  S := Trim(ADataTexto);
  if Pos('/', S) > 0 then
  begin
    Parts := S.Split(['/']);
    if Length(Parts) <> 3 then
      raise EConvertError.CreateFmt('Formato de data inválido: %s (use DD/MM/AAAA).', [ADataTexto]);
    D := StrToInt(Parts[0]);
    M := StrToInt(Parts[1]);
    Y := StrToInt(Parts[2]);
    Result := EncodeDate(Y, M, D);
  end
  else if Pos('-', S) > 0 then
  begin
    Parts := S.Split(['-']);
    if Length(Parts) <> 3 then
      raise EConvertError.CreateFmt('Formato de data inválido: %s (use AAAA-MM-DD).', [ADataTexto]);
    Y := StrToInt(Parts[0]);
    M := StrToInt(Parts[1]);
    D := StrToInt(Parts[2]);
    Result := EncodeDate(Y, M, D);
  end
  else
    raise EConvertError.CreateFmt(
      'Formato de data não reconhecido: %s. Use DD/MM/AAAA ou AAAA-MM-DD.', [ADataTexto]);
end;

function GerarSenhaDoDia(const ADataReferencia: TDateTime; AOffsetDias: Integer): string;
var
  Dt: TDateTime;
  Ano, Mes, Dia: Word;
  YY, DDMMYY, DivResultado, Base, Intermediario, SenhaFinal: Int64;
begin
  Dt := DateOf(ADataReferencia);
  if AOffsetDias <> 0 then
    Dt := IncDay(Dt, -AOffsetDias);

  DecodeDate(Dt, Ano, Mes, Dia);
  YY := Ano mod 100;
  DDMMYY := (Int64(Dia) * 10000) + (Int64(Mes) * 100) + YY;

  DivResultado := Int64(Ano) div (Int64(Mes) + Int64(Dia));
  Base := DivResultado + 424;
  Intermediario := Base * YY;
  SenhaFinal := Intermediario + DDMMYY;

  Result := IntToStr(SenhaFinal);
end;

function GerarSenhaDoDia(AOffsetDias: Integer): string;
begin
  Result := GerarSenhaDoDia(Date, AOffsetDias);
end;

function GerarSenhaDoDia(const ADataTexto: string; AOffsetDias: Integer): string;
begin
  Result := GerarSenhaDoDia(ParseDataTexto(ADataTexto), AOffsetDias);
end;

function ValidarSenhaDoDia(
  const ASenhaDigitada: string;
  const ADataReferencia: TDateTime;
  AAceitarOntem: Boolean
): Boolean;
var
  Informada, Esperada: string;
  Valido: Boolean;
begin
  Informada := Trim(ASenhaDigitada);
  if Informada = '' then
    Exit(False);

  Esperada := GerarSenhaDoDia(ADataReferencia, 0);
  Valido := ConstantTimeEquals(Informada, Esperada);

  if AAceitarOntem then
  begin
    Esperada := GerarSenhaDoDia(ADataReferencia, 1);
    Valido := Valido or ConstantTimeEquals(Informada, Esperada);
  end;

  Result := Valido;
end;

function ValidarSenhaDoDia(const ASenhaDigitada: string; AAceitarOntem: Boolean): Boolean;
begin
  Result := ValidarSenhaDoDia(ASenhaDigitada, Date, AAceitarOntem);
end;

end.
