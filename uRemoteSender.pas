unit uRemoteSender;

{
  Envio remoto SMTP seguindo estritamente o relatório SyndataBackupConfig / SyndataBackupService:
  - Suporta CONTA, COPIA (CC), HOST, PORTA (25, 465 SSL implícito, 587 TLS explícito), SSL, TLS, ACESSO.
  - VOLUME: 'UNICO', '20', '10', '5', '1' (MB).
  - Assuntos exatos:
      Único: "%s - Segurança de Dados - arquivo único, %s"
      Parte: "%s - Segurança de Dados - parte %d/%d, %s"
      Log:   "%s - Segurança de Dados - parte %d/%d Log, %s"
  - Fatiamento em streaming (1 MB), limpeza de temporários em try/finally, limite seguro 25 MB/anexo e timeout 30s.
}

interface

uses
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.Generics.Collections,
  IdSMTP,
  IdMessage,
  IdAttachmentFile,
  IdSSLOpenSSL,
  IdExplicitTLSClientServerBase,
  uConfig;

const
  STREAM_BUFFER_SIZE = 1024 * 1024; // 1 MB
  MAX_SINGLE_ATTACHMENT_MB = 25;
  SMTP_TIMEOUT_MS = 30000;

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

implementation

uses
  uLogger;

function HasHeaderInjection(const S: string): Boolean;
begin
  Result := (Pos(#13, S) > 0) or (Pos(#10, S) > 0) or (Pos(#0, S) > 0);
end;

procedure ValidateSmtpConfig(const ACfg: TAppConfig; out AHost, AUser, ACopy: string);
begin
  AHost := Trim(ACfg.RemoteHost);
  AUser := Trim(ACfg.RemoteUser);
  ACopy := Trim(ACfg.RemoteCopy);
  if (AHost = '') or HasHeaderInjection(AHost) then
    raise Exception.Create('Servidor SMTP inválido.');
  if (AUser = '') or HasHeaderInjection(AUser) then
    raise Exception.Create('Endereço de e-mail (CONTA) inválido.');
  if (ACopy <> '') and HasHeaderInjection(ACopy) then
    raise Exception.Create('Endereço de cópia (COPIA) inválido.');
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
      on E: Exception do
        LogEvent('Aviso: não foi possível remover parte temporária ' + ExtractFileName(P) + ': ' + E.Message, 'WARN');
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

    LogEvent(Format('Fatiando arquivo %s em partes de %d MB...', [ExtractFileName(AFilePath), AChunkMB]), 'INFO');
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

    LogEvent(Format('Arquivo fatiado em %d parte(s).', [AAllParts.Count]), 'INFO');
  finally
    Src.Free;
  end;
end;

function CreateConfiguredSmtp(
  const ACfg: TAppConfig;
  const AHost, AUser: string;
  out ASSL: TIdSSLIOHandlerSocketOpenSSL
): TIdSMTP;
begin
  Result := TIdSMTP.Create(nil);
  ASSL := nil;
  Result.Host := AHost;
  Result.Username := AUser;
  Result.Password := ACfg.RemotePassPlain;
  Result.ConnectTimeout := SMTP_TIMEOUT_MS;
  Result.ReadTimeout := SMTP_TIMEOUT_MS;

  if ACfg.RemoteSsl then
  begin
    ASSL := TIdSSLIOHandlerSocketOpenSSL.Create(Result);
    ASSL.SSLOptions.Method := sslvTLSv1_2;
    ASSL.SSLOptions.Mode := sslmClient;
    Result.IOHandler := ASSL;
    Result.UseTLS := utUseImplicitTLS;
    if ACfg.RemotePort > 0 then
      Result.Port := ACfg.RemotePort
    else
      Result.Port := 465;
  end
  else if ACfg.RemoteTls then
  begin
    ASSL := TIdSSLIOHandlerSocketOpenSSL.Create(Result);
    ASSL.SSLOptions.Method := sslvTLSv1_2;
    ASSL.SSLOptions.Mode := sslmClient;
    Result.IOHandler := ASSL;
    Result.UseTLS := utUseExplicitTLS;
    if ACfg.RemotePort > 0 then
      Result.Port := ACfg.RemotePort
    else
      Result.Port := 587;
  end
  else
  begin
    Result.UseTLS := utNoTLSSupport;
    if ACfg.RemotePort > 0 then
      Result.Port := ACfg.RemotePort
    else
      Result.Port := 25;
  end;
end;

function ProcessRemoteSend(
  const AFilePath: string;
  const AEmpresaLabel: string;
  const ACfg: TAppConfig;
  out AMsg: string
): Boolean;
var
  Host, User, CopyAddr, DateLabel, SubjectText: string;
  ChunkMB, I: Integer;
  AllParts, CreatedParts: TList<string>;
  MaxBytes, FileSize: Int64;
  SMTP: TIdSMTP;
  SSL: TIdSSLIOHandlerSocketOpenSSL;
  MailMsg: TIdMessage;
  FS: TFileStream;
begin
  Result := False;
  AMsg := '';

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
      ValidateSmtpConfig(ACfg, Host, User, CopyAddr);
      SplitFileStreaming(AFilePath, ChunkMB, AllParts, CreatedParts);

      MaxBytes := Int64(MAX_SINGLE_ATTACHMENT_MB) * 1024 * 1024;
      for I := 0 to AllParts.Count - 1 do
      begin
        FS := TFileStream.Create(AllParts[I], fmOpenRead or fmShareDenyNone);
        try
          FileSize := FS.Size;
        finally
          FS.Free;
        end;
        if FileSize > MaxBytes then
        begin
          AMsg := Format(
            'Arquivo/parte (%.1f MB) excede o limite seguro de %d MB para envio SMTP. Altere VOLUME (ex.: 20, 10 ou 5 MB).',
            [FileSize / (1024 * 1024), MAX_SINGLE_ATTACHMENT_MB]
          );
          LogEvent(AMsg, 'WARN');
          Exit;
        end;
      end;

      DateLabel := FormatDateTime('dd/mm/yyyy hh:nn', Now);
      LogEvent(Format('Iniciando envio SMTP para %s (Servidor: %s:%d)', [User, Host, ACfg.RemotePort]), 'INFO');

      SMTP := CreateConfiguredSmtp(ACfg, Host, User, SSL);
      try
        SMTP.Connect;
        try
          for I := 0 to AllParts.Count - 1 do
          begin
            MailMsg := TIdMessage.Create(nil);
            try
              MailMsg.From.Address := User;
              MailMsg.Recipients.EMailAddresses := User;
              if CopyAddr <> '' then
                MailMsg.CCList.EMailAddresses := CopyAddr;

              if AllParts.Count = 1 then
                SubjectText := Format('%s - Segurança de Dados - arquivo único, %s', [AEmpresaLabel, DateLabel])
              else
                SubjectText := Format('%s - Segurança de Dados - parte %d/%d, %s', [AEmpresaLabel, I + 1, AllParts.Count, DateLabel]);

              MailMsg.Subject := SubjectText;
              MailMsg.Body.Text :=
                'Backup automático realizado pelo sistema Syndata / Automatize Backup.' + sLineBreak +
                Format('Arquivo: %s', [ExtractFileName(AllParts[I])]);
              TIdAttachmentFile.Create(MailMsg.MessageParts, AllParts[I]);
              SMTP.Send(MailMsg);
              LogEvent(Format('Parte %d/%d enviada com sucesso por E-mail.', [I + 1, AllParts.Count]), 'INFO');
            finally
              MailMsg.Free;
            end;
          end;
        finally
          if SMTP.Connected then
            SMTP.Disconnect;
        end;
      finally
        SMTP.Free;
      end;

      LogEvent('Envio SMTP concluído com sucesso.', 'SUCESSO');
      AMsg := 'Enviado por E-mail com sucesso.';
      Result := True;
    except
      on E: Exception do
      begin
        LogEvent('Erro no envio SMTP: ' + E.Message, 'ERRO');
        AMsg := 'Erro SMTP: ' + E.Message;
      end;
    end;
  finally
    CleanupParts(CreatedParts);
    CreatedParts.Free;
    AllParts.Free;
  end;
end;

function TestSmtpConnection(const ACfg: TAppConfig; out AMsg: string): Boolean;
var
  Host, User, CopyAddr: string;
  SMTP: TIdSMTP;
  SSL: TIdSSLIOHandlerSocketOpenSSL;
  MailMsg: TIdMessage;
begin
  Result := False;
  AMsg := '';
  try
    ValidateSmtpConfig(ACfg, Host, User, CopyAddr);
    SMTP := CreateConfiguredSmtp(ACfg, Host, User, SSL);
    MailMsg := TIdMessage.Create(nil);
    try
      MailMsg.From.Address := User;
      MailMsg.Recipients.EMailAddresses := User;
      if CopyAddr <> '' then
        MailMsg.CCList.EMailAddresses := CopyAddr;
      MailMsg.Subject := '[Backup] Teste de Configuração SMTP';
      MailMsg.Body.Text := 'Teste de configuração SMTP concluído com sucesso!';

      SMTP.Connect;
      try
        SMTP.Send(MailMsg);
      finally
        if SMTP.Connected then
          SMTP.Disconnect;
      end;
      AMsg := 'E-mail de teste enviado com sucesso! Verifique sua caixa de entrada.';
      Result := True;
    finally
      MailMsg.Free;
      SMTP.Free;
    end;
  except
    on E: Exception do
      AMsg := 'Erro ao testar SMTP:' + sLineBreak + E.Message;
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
  Host, User, CopyAddr, DateLabel: string;
  SMTP: TIdSMTP;
  SSL: TIdSSLIOHandlerSocketOpenSSL;
  MailMsg: TIdMessage;
begin
  Result := False;
  AMsg := '';
  LogEvent('Iniciando envio de alerta de erro por E-mail para ' + ACfg.RemoteUser, 'INFO');
  try
    ValidateSmtpConfig(ACfg, Host, User, CopyAddr);
    DateLabel := FormatDateTime('dd/mm/yyyy hh:nn', Now);
    SMTP := CreateConfiguredSmtp(ACfg, Host, User, SSL);
    MailMsg := TIdMessage.Create(nil);
    try
      MailMsg.From.Address := User;
      MailMsg.Recipients.EMailAddresses := User;
      if CopyAddr <> '' then
        MailMsg.CCList.EMailAddresses := CopyAddr;
      MailMsg.Subject := Format('%s - Segurança de Dados - parte 1/1 Log, %s', [AEmpresaLabel, DateLabel]);
      MailMsg.Body.Text :=
        'Atenção: a rotina automática de backup encontrou uma falha.' + sLineBreak + sLineBreak +
        'Entre em contato com o suporte técnico para verificação.' + sLineBreak +
        'Consulte o arquivo Historico\Synd_Backup_*.log no servidor.';

      if (ALogFilePath <> '') and TFile.Exists(ALogFilePath) then
      begin
        try
          TIdAttachmentFile.Create(MailMsg.MessageParts, ALogFilePath);
        except
        end;
      end;

      SMTP.Connect;
      try
        SMTP.Send(MailMsg);
      finally
        if SMTP.Connected then
          SMTP.Disconnect;
      end;
      LogEvent('E-mail de alerta enviado com sucesso.', 'SUCESSO');
      AMsg := 'Alerta enviado.';
      Result := True;
    finally
      MailMsg.Free;
      SMTP.Free;
    end;
  except
    on E: Exception do
    begin
      LogEvent('Erro ao enviar alerta por e-mail: ' + E.Message, 'ERRO');
      AMsg := E.Message;
    end;
  end;
end;

end.
