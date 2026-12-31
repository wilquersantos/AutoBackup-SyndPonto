unit uRemoteSender;

{
  Envio remoto SMTP 100% standalone (ZERO DLLs OpenSSL externas):
  - Usa apenas recursos nativos do Windows (PowerShell + .NET Framework 4.x / SChannel):
      * STARTTLS (porta 587) e sem criptografia (porta 25): System.Net.Mail.SmtpClient
      * SSL implícito (porta 465): System.Net.Sockets.TcpClient + SslStream (TLS 1.2)
  - A senha SMTP trafega EXCLUSIVAMENTE via variável de ambiente (AUTOBKP_SMTP_PASS),
    nunca gravada em disco nem exposta na linha de comando.
  - Suporta envio de backup (com fatiamento streaming se necessário), teste de conexão,
    alerta genérico e alerta crítico de BACKUP CORROMPIDO orientando contato com o suporte.
}

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.Zip,
  System.JSON,
  System.Generics.Collections,
  uConfig;

const
  STREAM_BUFFER_SIZE = 1024 * 1024; // 1 MB
  MAX_SINGLE_ATTACHMENT_MB = 25;
  MAX_ALERT_ATTACHMENT_BYTES = 5 * 1024 * 1024;
  SMTP_TIMEOUT_MS = 60000;

function ProcessRemoteSend(
  const AFilePath: string;
  const AEmpresaLabel: string;
  const ACfg: TAppConfig;
  out AMsg: string
): Boolean;

function TestSmtpConnection(
  const ACfg: TAppConfig;
  out AMsg: string
): Boolean;

function SendAlertEmail(
  const ACfg: TAppConfig;
  const AEmpresaLabel: string;
  const AErrorMsg: string;
  const ALogFilePath: string;
  out AMsg: string
): Boolean;

function SendCorruptionAlertEmail(
  const ACfg: TAppConfig;
  const AEmpresaLabel: string;
  const ADetailMsg: string;
  const ALogFilePath: string;
  out AMsg: string
): Boolean;

implementation

uses
  uLogger,
  uProcessRunner;

function HasHeaderInjection(const S: string): Boolean;
begin
  Result := (Pos(#13, S) > 0) or (Pos(#10, S) > 0) or (Pos(#0, S) > 0);
end;

function GetFileSizeBytesLocal(const APath: string): Int64;
var
  Attr: TWin32FileAttributeData;
begin
  Result := 0;
  if not GetFileAttributesExW(PChar(APath), GetFileExInfoStandard, @Attr) then
    Exit;
  Result := (Int64(Attr.nFileSizeHigh) shl 32) or Int64(Attr.nFileSizeLow);
end;

procedure ValidateSmtpConfig(const ACfg: TAppConfig; out AHost, AUser, ACopy: string; out APort: Integer);
begin
  AHost := Trim(ACfg.RemoteHost);
  AUser := Trim(ACfg.RemoteUser);
  ACopy := Trim(ACfg.RemoteCopy);
  if (AHost = '') or HasHeaderInjection(AHost) then
    raise Exception.Create('Servidor SMTP inválido.');
  if (AUser = '') or HasHeaderInjection(AUser) then
    raise Exception.Create('Endereço de e-mail remetente inválido.');
  if (ACopy <> '') and HasHeaderInjection(ACopy) then
    raise Exception.Create('Endereço de cópia (destino adicional) inválido.');
  if ACfg.RemotePassPlain = '' then
    raise Exception.Create('Senha SMTP não informada.');
  if ACfg.RemotePort > 0 then
    APort := ACfg.RemotePort
  else if ACfg.RemoteSsl then
    APort := 465
  else if ACfg.RemoteTls then
    APort := 587
  else
    APort := 25;
  if SameText(AHost, 'smtp.gmail.com') and (not ACfg.RemoteSsl) and (not ACfg.RemoteTls) then
    raise Exception.Create('O servidor smtp.gmail.com exige SSL (porta 465) ou TLS (porta 587).');
end;

function ParseVolumeMB(const AVolumeOption: string): Integer;
var
  S: string;
begin
  S := UpperCase(Trim(AVolumeOption));
  if (S = '') or (S = 'UNICO') or (Pos('ÚNICO', S) > 0) then
    Exit(0);
  if S = '20' then Exit(20);
  if S = '10' then Exit(10);
  if S = '5' then Exit(5);
  if S = '1' then Exit(1);
  if Pos('20 MB', S) > 0 then Exit(20);
  if Pos('10 MB', S) > 0 then Exit(10);
  if Pos('5 MB', S) > 0 then Exit(5);
  if Pos('1 MB', S) > 0 then Exit(1);
  Result := 0;
end;

procedure CleanupParts(const AParts: TList<string>);
var
  P: string;
begin
  for P in AParts do
  begin
    try
      if (P <> '') and TFile.Exists(P) then
        TFile.Delete(P);
    except
    end;
  end;
end;

procedure SplitFileStreaming(
  const AFilePath: string;
  AChunkMB: Integer;
  const AAllParts: TList<string>;
  const ACreatedParts: TList<string>
);
var
  ChunkSize, BytesWritten, ToRead: Int64;
  BytesRead, PartNum: Integer;
  Src, Dst: TFileStream;
  Buf: TBytes;
  PartName: string;
begin
  ChunkSize := Int64(AChunkMB) * 1024 * 1024;
  if ChunkSize <= 0 then
  begin
    AAllParts.Add(AFilePath);
    Exit;
  end;

  Src := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
  try
    if Src.Size <= ChunkSize then
    begin
      AAllParts.Add(AFilePath);
      Exit;
    end;

    LogEvent(Format('Fatiando arquivo %s em partes de %d MB...', [ExtractFileName(AFilePath), AChunkMB]), 'INFO', 'SMTP_SPLIT');
    SetLength(Buf, STREAM_BUFFER_SIZE);
    PartNum := 1;

    while Src.Position < Src.Size do
    begin
      PartName := Format('%s.%.3d', [AFilePath, PartNum]);
      BytesWritten := 0;
      Dst := TFileStream.Create(PartName, fmCreate);
      try
        while (BytesWritten < ChunkSize) and (Src.Position < Src.Size) do
        begin
          ToRead := ChunkSize - BytesWritten;
          if ToRead > STREAM_BUFFER_SIZE then
            ToRead := STREAM_BUFFER_SIZE;
          BytesRead := Src.Read(Buf[0], Integer(ToRead));
          if BytesRead <= 0 then
            Break;
          Dst.WriteBuffer(Buf[0], BytesRead);
          Inc(BytesWritten, BytesRead);
        end;
      finally
        Dst.Free;
      end;

      if BytesWritten = 0 then
      begin
        if TFile.Exists(PartName) then
          TFile.Delete(PartName);
        Break;
      end;

      AAllParts.Add(PartName);
      ACreatedParts.Add(PartName);
      Inc(PartNum);
    end;
  finally
    Src.Free;
  end;
end;

function BuildPowerShellSmtpScript: string;
var
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create;
  try
    SB.AppendLine('param([string]$CfgFile)');
    SB.AppendLine('$ErrorActionPreference = "Stop"');
    SB.AppendLine('[Console]::OutputEncoding = [System.Text.Encoding]::UTF8');
    SB.AppendLine('[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12');
    SB.AppendLine('try {');
    SB.AppendLine('$raw = [System.IO.File]::ReadAllText($CfgFile, [System.Text.Encoding]::UTF8)');
    SB.AppendLine('$cfg = $raw | ConvertFrom-Json');
    SB.AppendLine('$pass = [Environment]::GetEnvironmentVariable("AUTOBKP_SMTP_PASS")');
    SB.AppendLine('if ([string]::IsNullOrEmpty($pass)) { throw "Senha SMTP ausente no ambiente." }');
    SB.AppendLine('$user = [string]$cfg.user');
    SB.AppendLine('$toList = @($user)');
    SB.AppendLine('if (-not [string]::IsNullOrWhiteSpace([string]$cfg.cc)) {');
    SB.AppendLine('  foreach ($a in ([string]$cfg.cc).Split(@(";", ","), [System.StringSplitOptions]::RemoveEmptyEntries)) {');
    SB.AppendLine('    $t = $a.Trim()');
    SB.AppendLine('    if ($t -ne "" -and ($toList -notcontains $t)) { $toList += $t }');
    SB.AppendLine('  }');
    SB.AppendLine('}');
    SB.AppendLine('if (-not [bool]$cfg.ssl) {');
    SB.AppendLine('  $msg = New-Object System.Net.Mail.MailMessage');
    SB.AppendLine('  try {');
    SB.AppendLine('    $msg.From = New-Object System.Net.Mail.MailAddress($user)');
    SB.AppendLine('    $msg.To.Add($user)');
    SB.AppendLine('    foreach ($rcpt in $toList) { if ($rcpt -ne $user) { $msg.CC.Add($rcpt) } }');
    SB.AppendLine('    $msg.Subject = [string]$cfg.subject');
    SB.AppendLine('    $msg.SubjectEncoding = [System.Text.Encoding]::UTF8');
    SB.AppendLine('    $msg.Body = [string]$cfg.body');
    SB.AppendLine('    $msg.BodyEncoding = [System.Text.Encoding]::UTF8');
    SB.AppendLine('    $msg.IsBodyHtml = $false');
    SB.AppendLine('    if ($cfg.attachments) {');
    SB.AppendLine('      foreach ($f in $cfg.attachments) {');
    SB.AppendLine('        if ($f -and [System.IO.File]::Exists([string]$f)) {');
    SB.AppendLine('          $msg.Attachments.Add((New-Object System.Net.Mail.Attachment([string]$f)))');
    SB.AppendLine('        }');
    SB.AppendLine('      }');
    SB.AppendLine('    }');
    SB.AppendLine('    $smtp = New-Object System.Net.Mail.SmtpClient([string]$cfg.host, [int]$cfg.port)');
    SB.AppendLine('    $smtp.Timeout = 45000');
    SB.AppendLine('    $smtp.EnableSsl = [bool]$cfg.tls');
    SB.AppendLine('    $smtp.UseDefaultCredentials = $false');
    SB.AppendLine('    $smtp.Credentials = New-Object System.Net.NetworkCredential($user, $pass)');
    SB.AppendLine('    $smtp.Send($msg)');
    SB.AppendLine('    $smtp.Dispose()');
    SB.AppendLine('  } finally { $msg.Dispose() }');
    SB.AppendLine('} else {');
    SB.AppendLine('  function Read-SmtpResp($r) {');
    SB.AppendLine('    $last = ""');
    SB.AppendLine('    while ($true) {');
    SB.AppendLine('      $line = $r.ReadLine()');
    SB.AppendLine('      if ($null -eq $line) { throw "Conexao encerrada pelo servidor SMTP." }');
    SB.AppendLine('      $last = $line');
    SB.AppendLine('      if ($line.Length -lt 4 -or $line[3] -ne "-") { break }');
    SB.AppendLine('    }');
    SB.AppendLine('    return $last');
    SB.AppendLine('  }');
    SB.AppendLine('  function Assert-Code($resp, [string[]]$ok) {');
    SB.AppendLine('    $code = if ($resp.Length -ge 3) { $resp.Substring(0, 3) } else { "" }');
    SB.AppendLine('    if ($ok -notcontains $code) { throw "Resposta SMTP inesperada: $resp" }');
    SB.AppendLine('  }');
    SB.AppendLine('  function Enc-Hdr([string]$s) {');
    SB.AppendLine('    $b = [System.Text.Encoding]::UTF8.GetBytes($s)');
    SB.AppendLine('    return "=?UTF-8?B?" + [Convert]::ToBase64String($b) + "?="');
    SB.AppendLine('  }');
    SB.AppendLine('  $tcp = New-Object System.Net.Sockets.TcpClient');
    SB.AppendLine('  $tcp.ReceiveTimeout = 45000');
    SB.AppendLine('  $tcp.SendTimeout = 45000');
    SB.AppendLine('  $tcp.Connect([string]$cfg.host, [int]$cfg.port)');
    SB.AppendLine('  $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false)');
    SB.AppendLine('  try {');
    SB.AppendLine('    $ssl.AuthenticateAsClient([string]$cfg.host, $null, [System.Security.Authentication.SslProtocols]::Tls12, $false)');
    SB.AppendLine('    $enc = New-Object System.Text.UTF8Encoding($false)');
    SB.AppendLine('    $reader = New-Object System.IO.StreamReader($ssl, $enc)');
    SB.AppendLine('    $writer = New-Object System.IO.StreamWriter($ssl, $enc)');
    SB.AppendLine('    $writer.NewLine = "`r`n"');
    SB.AppendLine('    $writer.AutoFlush = $true');
    SB.AppendLine('    Assert-Code (Read-SmtpResp $reader) @("220")');
    SB.AppendLine('    $writer.WriteLine("EHLO autobackup.local")');
    SB.AppendLine('    Assert-Code (Read-SmtpResp $reader) @("250")');
    SB.AppendLine('    $writer.WriteLine("AUTH LOGIN")');
    SB.AppendLine('    Assert-Code (Read-SmtpResp $reader) @("334")');
    SB.AppendLine('    $writer.WriteLine([Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($user)))');
    SB.AppendLine('    Assert-Code (Read-SmtpResp $reader) @("334")');
    SB.AppendLine('    $writer.WriteLine([Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($pass)))');
    SB.AppendLine('    Assert-Code (Read-SmtpResp $reader) @("235")');
    SB.AppendLine('    $writer.WriteLine("MAIL FROM:<$user>")');
    SB.AppendLine('    Assert-Code (Read-SmtpResp $reader) @("250")');
    SB.AppendLine('    foreach ($rcpt in $toList) {');
    SB.AppendLine('      $writer.WriteLine("RCPT TO:<$rcpt>")');
    SB.AppendLine('      Assert-Code (Read-SmtpResp $reader) @("250", "251")');
    SB.AppendLine('    }');
    SB.AppendLine('    $writer.WriteLine("DATA")');
    SB.AppendLine('    Assert-Code (Read-SmtpResp $reader) @("354")');
    SB.AppendLine('    $boundary = "====AutoBkp_" + [Guid]::NewGuid().ToString("N")');
    SB.AppendLine('    $writer.WriteLine("From: <$user>")');
    SB.AppendLine('    $writer.WriteLine("To: <$user>")');
    SB.AppendLine('    $ccOnly = @($toList | Where-Object { $_ -ne $user })');
    SB.AppendLine('    if ($ccOnly.Count -gt 0) { $writer.WriteLine("Cc: " + ($ccOnly -join ", ")) }');
    SB.AppendLine('    $writer.WriteLine("Date: " + [DateTime]::UtcNow.ToString("ddd, dd MMM yyyy HH:mm:ss +0000", [System.Globalization.CultureInfo]::InvariantCulture))');
    SB.AppendLine('    $writer.WriteLine("Subject: " + (Enc-Hdr ([string]$cfg.subject)))');
    SB.AppendLine('    $writer.WriteLine("MIME-Version: 1.0")');
    SB.AppendLine('    $writer.WriteLine("Content-Type: multipart/mixed; boundary=`"$boundary`"")');
    SB.AppendLine('    $writer.WriteLine("")');
    SB.AppendLine('    $writer.WriteLine("--$boundary")');
    SB.AppendLine('    $writer.WriteLine("Content-Type: text/plain; charset=UTF-8")');
    SB.AppendLine('    $writer.WriteLine("Content-Transfer-Encoding: base64")');
    SB.AppendLine('    $writer.WriteLine("")');
    SB.AppendLine('    $bodyB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes([string]$cfg.body), [System.Base64FormattingOptions]::InsertLineBreaks)');
    SB.AppendLine('    $writer.WriteLine($bodyB64)');
    SB.AppendLine('    if ($cfg.attachments) {');
    SB.AppendLine('      foreach ($f in $cfg.attachments) {');
    SB.AppendLine('        if ($f -and [System.IO.File]::Exists([string]$f)) {');
    SB.AppendLine('          $fn = [System.IO.Path]::GetFileName([string]$f)');
    SB.AppendLine('          $fnHdr = Enc-Hdr $fn');
    SB.AppendLine('          $writer.WriteLine("--$boundary")');
    SB.AppendLine('          $writer.WriteLine("Content-Type: application/octet-stream; name=`"$fnHdr`"")');
    SB.AppendLine('          $writer.WriteLine("Content-Transfer-Encoding: base64")');
    SB.AppendLine('          $writer.WriteLine("Content-Disposition: attachment; filename=`"$fnHdr`"")');
    SB.AppendLine('          $writer.WriteLine("")');
    SB.AppendLine('          $fb = [System.IO.File]::ReadAllBytes([string]$f)');
    SB.AppendLine('          $f64 = [Convert]::ToBase64String($fb, [System.Base64FormattingOptions]::InsertLineBreaks)');
    SB.AppendLine('          $writer.WriteLine($f64)');
    SB.AppendLine('        }');
    SB.AppendLine('      }');
    SB.AppendLine('    }');
    SB.AppendLine('    $writer.WriteLine("--$boundary--")');
    SB.AppendLine('    $writer.WriteLine(".")');
    SB.AppendLine('    Assert-Code (Read-SmtpResp $reader) @("250")');
    SB.AppendLine('    $writer.WriteLine("QUIT")');
    SB.AppendLine('  } finally {');
    SB.AppendLine('    $ssl.Dispose()');
    SB.AppendLine('    $tcp.Close()');
    SB.AppendLine('  }');
    SB.AppendLine('}');
    SB.AppendLine('Write-Output "SMTP_OK"');
    SB.AppendLine('} catch {');
    SB.AppendLine('  $em = $_.Exception.Message');
    SB.AppendLine('  if ($_.Exception.InnerException -and $_.Exception.InnerException.Message) { $em = $em + " | " + $_.Exception.InnerException.Message }');
    SB.AppendLine('  [Console]::Error.WriteLine($em)');
    SB.AppendLine('  exit 1');
    SB.AppendLine('}');
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function SendEmailNative(
  const ACfg: TAppConfig;
  const ASubject, ABody: string;
  const AAttachments: TArray<string>;
  out AError: string
): Boolean;
var
  Host, User, CopyAddr, TempPs, TempJson, CmdLine, OutText, ErrText: string;
  Port: Integer;
  Json: TJSONObject;
  Arr: TJSONArray;
  Env: TArray<TPair<string, string>>;
  RC: DWORD;
  TimedOut: Boolean;
  F: string;
begin
  Result := False;
  AError := '';
  TempPs := '';
  TempJson := '';

  try
    try
      ValidateSmtpConfig(ACfg, Host, User, CopyAddr, Port);

      TempPs := TPath.Combine(TPath.GetTempPath, Format('abk_smtp_%d_%d.ps1', [GetCurrentProcessId, GetTickCount]));
      TempJson := TPath.Combine(TPath.GetTempPath, Format('abk_smtp_%d_%d.json', [GetCurrentProcessId, GetTickCount]));

      Json := TJSONObject.Create;
      try
        Json.AddPair('host', Host);
        Json.AddPair('port', TJSONNumber.Create(Port));
        Json.AddPair('ssl', TJSONBool.Create(ACfg.RemoteSsl));
        Json.AddPair('tls', TJSONBool.Create(ACfg.RemoteTls));
        Json.AddPair('user', User);
        Json.AddPair('cc', CopyAddr);
        Json.AddPair('subject', ASubject);
        Json.AddPair('body', ABody);
        Arr := TJSONArray.Create;
        for F in AAttachments do
          if (F <> '') and TFile.Exists(F) then
            Arr.Add(F);
        Json.AddPair('attachments', Arr);
        TFile.WriteAllText(TempJson, Json.ToJSON, TEncoding.UTF8);
      finally
        Json.Free;
      end;

      TFile.WriteAllText(TempPs, BuildPowerShellSmtpScript, TEncoding.UTF8);

      SetLength(Env, 1);
      Env[0] := TPair<string, string>.Create('AUTOBKP_SMTP_PASS', ACfg.RemotePassPlain);

      CmdLine := Format(
        'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%s" -CfgFile "%s"',
        [TempPs, TempJson]
      );
      RC := RunProcessBounded(CmdLine, Env, SMTP_TIMEOUT_MS, OutText, ErrText, TimedOut, False);
      if TimedOut then
      begin
        AError := 'Tempo limite excedido ao conectar/enviar pelo servidor SMTP.';
        Exit;
      end;

      if (RC <> 0) or (Pos('SMTP_OK', OutText) = 0) then
      begin
        AError := Trim(ErrText);
        if AError = '' then
          AError := Trim(OutText);
        if AError = '' then
          AError := Format('Falha no envio SMTP (código %d).', [RC]);
        Exit;
      end;

      Result := True;
    except
      on E: Exception do
        AError := E.Message;
    end;
  finally
    try
      if (TempPs <> '') and TFile.Exists(TempPs) then
        TFile.Delete(TempPs);
    except
    end;
    try
      if (TempJson <> '') and TFile.Exists(TempJson) then
        TFile.Delete(TempJson);
    except
    end;
  end;
end;

function IsBlockedEmailExt(const AFileName: string): Boolean;
const
  BLOCKED: array[0..12] of string = (
    '.dll', '.exe', '.bat', '.cmd', '.ps1', '.vbs',
    '.js', '.msi', '.com', '.scr', '.jar', '.reg', '.sys'
  );
var
  Ext, B: string;
begin
  Ext := LowerCase(ExtractFileExt(AFileName));
  for B in BLOCKED do
    if Ext = B then
      Exit(True);
  Result := False;
end;

function PrepareEmailSafeZip(
  const ASrcZipPath: string;
  out ASafeZipPath: string;
  out AFilteredCount: Integer;
  out ACreatedTemp: Boolean
): Boolean;
var
  SrcZip, DstZip: TZipFile;
  I: Integer;
  HasBlocked: Boolean;
  EntryStream: TStream;
  Header: TZipHeader;
  BaseName: string;
begin
  Result := True;
  ASafeZipPath := ASrcZipPath;
  AFilteredCount := 0;
  ACreatedTemp := False;

  if not SameText(ExtractFileExt(ASrcZipPath), '.zip') then
    Exit;

  SrcZip := TZipFile.Create;
  try
    SrcZip.Open(ASrcZipPath, zmRead);
    HasBlocked := False;
    for I := 0 to SrcZip.FileCount - 1 do
    begin
      if IsBlockedEmailExt(SrcZip.FileNames[I]) then
      begin
        HasBlocked := True;
        Break;
      end;
    end;

    if not HasBlocked then
      Exit;

    BaseName := TPath.GetFileNameWithoutExtension(ASrcZipPath) + '_email.zip';
    ASafeZipPath := TPath.Combine(TPath.GetTempPath, BaseName);
    try
      if TFile.Exists(ASafeZipPath) then
        TFile.Delete(ASafeZipPath);
    except
    end;

    DstZip := TZipFile.Create;
    try
      DstZip.Open(ASafeZipPath, zmWrite);
      for I := 0 to SrcZip.FileCount - 1 do
      begin
        if SrcZip.FileNames[I].Replace('\', '/').EndsWith('/') then
          Continue;
        if IsBlockedEmailExt(SrcZip.FileNames[I]) then
        begin
          Inc(AFilteredCount);
          Continue;
        end;
        SrcZip.Read(I, EntryStream, Header);
        try
          var TempEntryFile := TPath.Combine(
            TPath.GetTempPath,
            Format('abk_e_%d_%d_%d.tmp', [GetCurrentProcessId, GetTickCount, I])
          );
          try
            var FSOut := TFileStream.Create(TempEntryFile, fmCreate);
            try
              FSOut.CopyFrom(EntryStream, 0);
            finally
              FSOut.Free;
            end;
            DstZip.Add(TempEntryFile, SrcZip.FileNames[I], zcDeflate);
          finally
            try
              if TFile.Exists(TempEntryFile) then
                TFile.Delete(TempEntryFile);
            except
            end;
          end;
        finally
          EntryStream.Free;
        end;
      end;
    finally
      DstZip.Free;
    end;

    ACreatedTemp := True;
    LogEvent(
      Format(
        'Anexo de e-mail sanitizado: %d arquivo(s) binário(s) (.dll/.exe/script) omitido(s) apenas no envio SMTP; backup completo mantido localmente.',
        [AFilteredCount]
      ),
      'INFO',
      'SMTP_SANITIZACAO'
    );
  finally
    SrcZip.Free;
  end;
end;

function FormatFriendlySmtpError(const ARawErr: string): string;
var
  Low: string;
begin
  Result := Trim(ARawErr);
  Low := LowerCase(Result);
  if (Pos('5.7.0', Low) > 0) or (Pos('potential security', Low) > 0) or (Pos('was blocked', Low) > 0) then
    Result := 'O provedor de e-mail bloqueou o anexo por política de segurança (5.7.0). ' +
              'Verifique se há arquivos bloqueados no backup. Detalhe: ' + Result;
end;

function ProcessRemoteSend(
  const AFilePath: string;
  const AEmpresaLabel: string;
  const ACfg: TAppConfig;
  out AMsg: string
): Boolean;
var
  DateLabel, SubjectText, BodyText, SendErr, AttachFile, FilteredNote: string;
  ChunkMB, I, FilteredCount: Integer;
  AllParts, CreatedParts: TList<string>;
  MaxBytes, FileSize: Int64;
  Atts: TArray<string>;
  CreatedSafeZip: Boolean;
begin
  Result := False;
  AMsg := '';
  AttachFile := AFilePath;
  FilteredCount := 0;
  CreatedSafeZip := False;
  FilteredNote := '';

  if not ACfg.RemoteEnabled then
  begin
    AMsg := 'Envio por e-mail desativado.';
    Exit;
  end;

  if not ACfg.RemoteAttachBackup then
  begin
    AMsg := 'Envio de anexo de backup por e-mail desativado (apenas alertas ativos).';
    Exit(True);
  end;

  if not TFile.Exists(AFilePath) then
  begin
    AMsg := 'Arquivo de backup não encontrado.';
    Exit;
  end;

  ChunkMB := ParseVolumeMB(ACfg.VolumeOption);
  AllParts := TList<string>.Create;
  CreatedParts := TList<string>.Create;
  try
    try
      PrepareEmailSafeZip(AFilePath, AttachFile, FilteredCount, CreatedSafeZip);
      if FilteredCount > 0 then
        FilteredNote := Format(' (sem %d binário(s) .dll/.exe bloqueados por e-mail)', [FilteredCount]);

      SplitFileStreaming(AttachFile, ChunkMB, AllParts, CreatedParts);

      MaxBytes := Int64(MAX_SINGLE_ATTACHMENT_MB) * 1024 * 1024;
      for I := 0 to AllParts.Count - 1 do
      begin
        FileSize := GetFileSizeBytesLocal(AllParts[I]);
        if FileSize > MaxBytes then
        begin
          AMsg := Format(
            'Arquivo/parte (%.1f MB) excede o limite seguro de %d MB para envio SMTP. Altere Volume (ex.: 20, 10 ou 5 MB).',
            [FileSize / (1024 * 1024), MAX_SINGLE_ATTACHMENT_MB]
          );
          LogEvent(AMsg, 'WARN', 'SMTP_LIMITE');
          Exit;
        end;
      end;

      DateLabel := FormatDateTime('dd/mm/yyyy hh:nn', Now);
      LogEvent(Format('Iniciando envio SMTP para %s (Servidor: %s:%d)', [ACfg.RemoteUser, ACfg.RemoteHost, ACfg.RemotePort]), 'INFO', 'SMTP_ENVIO');

      for I := 0 to AllParts.Count - 1 do
      begin
        if AllParts.Count = 1 then
          SubjectText := Format('%s - Segurança de Dados - arquivo único, %s', [AEmpresaLabel, DateLabel])
        else
          SubjectText := Format('%s - Segurança de Dados - parte %d/%d, %s', [AEmpresaLabel, I + 1, AllParts.Count, DateLabel]);

        BodyText :=
          'Backup automático realizado e verificado pelo AutoBackup SyndPonto.' + sLineBreak +
          Format('Empresa: %s%s', [AEmpresaLabel, sLineBreak]) +
          Format('Arquivo: %s%s', [ExtractFileName(AllParts[I]), sLineBreak]) +
          Format('Data/Hora: %s', [FormatDateTime('dd/mm/yyyy hh:nn:ss', Now)]);
        if FilteredCount > 0 then
          BodyText := BodyText + sLineBreak + sLineBreak +
            Format('Observação: %d arquivo(s) executável/DLL foram omitidos apenas deste anexo para evitar bloqueio do servidor de e-mail. O backup completo está salvo localmente.', [FilteredCount]);

        SetLength(Atts, 1);
        Atts[0] := AllParts[I];
        if not SendEmailNative(ACfg, SubjectText, BodyText, Atts, SendErr) then
        begin
          SendErr := FormatFriendlySmtpError(SendErr);
          LogEvent('Erro no envio SMTP: ' + SendErr, 'ERRO', 'SMTP_ERRO');
          AMsg := 'Erro SMTP: ' + SendErr;
          Exit;
        end;
      end;

      LogEvent(Format('Envio SMTP concluído (%d parte(s)) para %s%s.', [AllParts.Count, ACfg.RemoteUser, FilteredNote]), 'SUCESSO', 'SMTP_OK');
      AMsg := Format('Enviado por e-mail (%s) com sucesso%s.', [ACfg.RemoteUser, FilteredNote]);
      Result := True;
    except
      on E: Exception do
      begin
        LogEvent('Erro no envio SMTP: ' + E.Message, 'ERRO', 'SMTP_ERRO');
        AMsg := 'Erro SMTP: ' + E.Message;
      end;
    end;
  finally
    CleanupParts(CreatedParts);
    if CreatedSafeZip and (AttachFile <> '') and TFile.Exists(AttachFile) then
    begin
      try
        TFile.Delete(AttachFile);
      except
      end;
    end;
    CreatedParts.Free;
    AllParts.Free;
  end;
end;

function TestSmtpConnection(const ACfg: TAppConfig; out AMsg: string): Boolean;
var
  SendErr, Body: string;
  Atts: TArray<string>;
begin
  SetLength(Atts, 0);
  Body :=
    'Teste de configuração SMTP do AutoBackup SyndPonto realizado com sucesso!' + sLineBreak + sLineBreak +
    Format('Servidor: %s:%d%s', [Trim(ACfg.RemoteHost), ACfg.RemotePort, sLineBreak]) +
    Format('Data/Hora: %s', [FormatDateTime('dd/mm/yyyy hh:nn:ss', Now)]);

  Result := SendEmailNative(ACfg, '[AutoBackup] Teste de Configuração SMTP', Body, Atts, SendErr);
  if Result then
  begin
    AMsg := 'E-mail de teste enviado com sucesso! Verifique sua caixa de entrada.';
    LogEvent('Teste de envio SMTP concluído para ' + ACfg.RemoteUser, 'SUCESSO', 'SMTP_TESTE_OK');
  end
  else
  begin
    AMsg := 'Erro ao testar SMTP:' + sLineBreak + SendErr;
    LogEvent('Falha no teste SMTP: ' + SendErr, 'ERRO', 'SMTP_TESTE_ERRO');
  end;
end;

function SendAlertEmail(
  const ACfg: TAppConfig;
  const AEmpresaLabel: string;
  const AErrorMsg: string;
  const ALogFilePath: string;
  out AMsg: string
): Boolean;
var
  DateLabel, Subject, Body, SendErr: string;
  Atts: TArray<string>;
begin
  Result := False;
  AMsg := '';
  DateLabel := FormatDateTime('dd/mm/yyyy hh:nn', Now);
  Subject := Format('Aviso do AutoBackup — %s (%s)', [AEmpresaLabel, DateLabel]);
  Body :=
    'Olá!' + sLineBreak + sLineBreak +
    'Durante a rotina automática de backup do sistema SyndPonto, não foi possível ' +
    'concluir a cópia de segurança programada.' + sLineBreak + sLineBreak +
    'Fique tranquilo(a): os dados em uso no sistema não foram alterados.' + sLineBreak +
    'Por favor, entre em contato com o suporte técnico da empresa para uma rápida verificação.' + sLineBreak + sLineBreak +
    'O registro técnico para o suporte segue em anexo e também está salvo na pasta HistoricoAutoBKP\LOG.';

  if (ALogFilePath <> '') and TFile.Exists(ALogFilePath) and (GetFileSizeBytesLocal(ALogFilePath) <= MAX_ALERT_ATTACHMENT_BYTES) then
  begin
    SetLength(Atts, 1);
    Atts[0] := ALogFilePath;
  end
  else
    SetLength(Atts, 0);

  Result := SendEmailNative(ACfg, Subject, Body, Atts, SendErr);
  if Result then
  begin
    AMsg := 'Alerta enviado por e-mail.';
    LogEvent('E-mail de alerta enviado para ' + ACfg.RemoteUser, 'SUCESSO', 'SMTP_ALERTA_OK');
  end
  else
  begin
    AMsg := SendErr;
    LogEvent('Erro ao enviar alerta por e-mail: ' + SendErr, 'ERRO', 'SMTP_ALERTA_ERRO');
  end;
end;

function SendCorruptionAlertEmail(
  const ACfg: TAppConfig;
  const AEmpresaLabel: string;
  const ADetailMsg: string;
  const ALogFilePath: string;
  out AMsg: string
): Boolean;
var
  DateLabel, Subject, Body, SupportLine, SendErr: string;
  Atts: TArray<string>;
begin
  Result := False;
  AMsg := '';
  DateLabel := FormatDateTime('dd/mm/yyyy hh:nn', Now);
  SupportLine := Trim(ACfg.SupportContact);
  if SupportLine <> '' then
    SupportLine := 'Contato do suporte: ' + SupportLine + sLineBreak
  else
    SupportLine := '';

  Subject := Format('Aviso do AutoBackup — Verificação necessária (%s — %s)', [AEmpresaLabel, DateLabel]);
  Body :=
    'Olá!' + sLineBreak + sLineBreak +
    'Durante a conferência automática do backup do sistema SyndPonto, identificamos ' +
    'uma instabilidade que impediu a confirmação desta cópia de segurança.' + sLineBreak + sLineBreak +
    'Fique tranquilo(a): os dados em uso no sistema não foram alterados.' + sLineBreak + sLineBreak +
    'Para manter suas informações sempre protegidas, recomendamos entrar em contato ' +
    'com o suporte técnico da empresa para uma rápida verificação.' + sLineBreak +
    SupportLine + sLineBreak +
    Format('Empresa / Identificação : %s%s', [AEmpresaLabel, sLineBreak]) +
    Format('Data / Hora             : %s%s%s', [FormatDateTime('dd/mm/yyyy" - "hh:nn:ss', Now), sLineBreak, sLineBreak]) +
    'Obs.: O registro técnico para análise do suporte segue em anexo e também está ' +
    'disponível na pasta HistoricoAutoBKP\LOG no computador.';

  if (ALogFilePath <> '') and TFile.Exists(ALogFilePath) and (GetFileSizeBytesLocal(ALogFilePath) <= MAX_ALERT_ATTACHMENT_BYTES) then
  begin
    SetLength(Atts, 1);
    Atts[0] := ALogFilePath;
  end
  else
    SetLength(Atts, 0);

  Result := SendEmailNative(ACfg, Subject, Body, Atts, SendErr);
  if Result then
  begin
    AMsg := 'Aviso enviado para o e-mail configurado (' + ACfg.RemoteUser + ').';
    LogEvent('Aviso amigável de verificação enviado para ' + ACfg.RemoteUser, 'INFO', 'ALERTA_VERIFICACAO_OK');
  end
  else
  begin
    AMsg := 'Não foi possível enviar o aviso por e-mail no momento.';
    LogEvent('Falha ao enviar aviso de verificação por e-mail: ' + SendErr, 'ERRO', 'ALERTA_VERIFICACAO_ERRO');
  end;
end;

end.
