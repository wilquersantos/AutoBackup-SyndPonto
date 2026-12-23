unit uGarbageCollector;

{
  Coleta de lixo baseada no UDmColetaDeLixo do relatório SyndataBackupService:
  limpa apenas arquivos antigos de logs/caches/temporários (NUNCA apaga .fdb nem notas/relatórios).
}

interface

uses
  System.SysUtils,
  System.IOUtils;

function RunGarbageCollector(const ARootDir: string; ARetentionDays: Integer): Integer;

implementation

uses
  uLogger;

const
  GC_DIRS: array[0..12] of string = (
    'Atualizacao\Backup',
    'Atualizacao\Log',
    'Debug',
    'Debug\Imagens',
    'Historico',
    'Java\apache-tomcat-8.5.35\logs',
    'ServidorNotaFiscal\Debug',
    'SrvImpressora\Log',
    'Temp',
    'BDCompare',
    'BD\BKMan',
    'ServidorNotaFiscal\BD\BKMan',
    'BKP\Debug'
  );

function RunGarbageCollector(const ARootDir: string; ARetentionDays: Integer): Integer;
var
  Days: Integer;
  Cutoff: TDateTime;
  RelDir, FullDir, FilePath, FirebirdLog: string;
  Files: TArray<string>;
begin
  Result := 0;
  Days := ARetentionDays;
  if Days < 1 then
    Days := 5;
  Cutoff := Now - Days;

  for RelDir in GC_DIRS do
  begin
    FullDir := TPath.Combine(ARootDir, RelDir);
    if not TDirectory.Exists(FullDir) then
      Continue;
    try
      Files := TDirectory.GetFiles(FullDir, '*', TSearchOption.soAllDirectories);
      for FilePath in Files do
      begin
        // Segurança: nunca apaga banco Firebird nem o log do dia atual
        if SameText(ExtractFileExt(FilePath), '.fdb') then
          Continue;
        if SameText(FilePath, GetLogFilePath) then
          Continue;

        try
          if TFile.GetLastWriteTime(FilePath) < Cutoff then
          begin
            TFile.Delete(FilePath);
            Inc(Result);
          end;
        except
          // Arquivo em uso ou sem permissão — ignora
        end;
      end;
    except
    end;
  end;

  FirebirdLog := TPath.Combine(ARootDir, 'firebird.log');
  if TFile.Exists(FirebirdLog) then
  begin
    try
      if TFile.GetLastWriteTime(FirebirdLog) < Cutoff then
      begin
        TFile.Delete(FirebirdLog);
        Inc(Result);
      end;
    except
    end;
  end;

  if Result > 0 then
    LogEvent(Format('Coleta de lixo concluída: %d arquivo(s) antigo(s) removido(s).', [Result]), 'INFO');
end;

end.
