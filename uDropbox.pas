unit uDropbox;

{
  Upload para Dropbox API v2 via System.Net.HttpClient (WinHTTP/SChannel nativo — ZERO DLLs OpenSSL).
  - Destinos padrão Syndata: /BackupClientes2025 (backups) e /SyndataUtils (logs de erro).
  - Chunks de 4 MB reutilizando um único buffer/stream (baixo pico de RAM).
  - Retry: até 3 tentativas imediatas + espera estendida em rate limit (HTTP 429 / TOO MANY REQUESTS).
  - Paginação completa mantendo os 3 backups mais recentes por empresa.
}

interface

uses
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.JSON,
  System.DateUtils,
  System.Generics.Collections,
  System.Generics.Defaults,
  System.Net.HttpClient,
  System.Net.URLClient,
  System.NetConsts;

const
  DROPBOX_FOLDER_BACKUPS = '/BackupSyndPonto';
  DROPBOX_FOLDER_LOGS    = '/BackupSyndPonto/Logs';
  DROPBOX_FOLDER_UPDATES = '/BackupSyndPonto/_Atualizacao';

function UploadToDropbox(
  const AFilePath: string;
  const ADbName: string;
  const ADestFolder: string;
  ACleanOld: Boolean;
  out AMsg: string
): Boolean;

function DownloadDropboxText(
  const ADropboxPath: string;
  out AText: string;
  out AError: string
): Boolean;

function DownloadFromDropbox(
  const ADropboxPath: string;
  const ALocalDestPath: string;
  out AError: string
): Boolean;

implementation

uses
  uSecrets,
  uLogger;

const
  DROPBOX_CHUNK_SIZE = 4 * 1024 * 1024; // 4 MB
  DROPBOX_MAX_RETRIES = 3;
  DROPBOX_RATE_LIMIT_MAX_RETRIES = 5;
  DROPBOX_CONN_TIMEOUT_MS = 30000;
  DROPBOX_RESP_TIMEOUT_MS = 120000;

type
  TDropboxFileItem = record
    Name: string;
    PathLower: string;
    ServerModified: TDateTime;
  end;

function CreateHttpClient: THTTPClient;
begin
  Result := THTTPClient.Create;
  Result.ConnectionTimeout := DROPBOX_CONN_TIMEOUT_MS;
  Result.ResponseTimeout := DROPBOX_RESP_TIMEOUT_MS;
  Result.ContentType := 'application/json';
end;

function ExchangeRefreshToken(
  const AAppKey, AAppSecret, ARefreshToken: string;
  out AAccessToken, AError: string
): Boolean;
var
  Http: THTTPClient;
  Form: TStringList;
  Resp: IHTTPResponse;
  Json: TJSONObject;
begin
  Result := False;
  AAccessToken := '';
  AError := '';

  Http := CreateHttpClient;
  Http.ContentType := 'application/x-www-form-urlencoded';
  Form := TStringList.Create;
  try
    Form.Add('grant_type=refresh_token');
    Form.Add('refresh_token=' + ARefreshToken);
    Form.Add('client_id=' + AAppKey);
    Form.Add('client_secret=' + AAppSecret);

    Resp := Http.Post('https://api.dropboxapi.com/oauth2/token', Form);
    if Resp.StatusCode <> 200 then
    begin
      AError := Format('HTTP %d ao renovar token Dropbox (%s).', [
        Resp.StatusCode,
        Copy(Trim(Resp.ContentAsString(TEncoding.UTF8)), 1, 200)
      ]);
      Exit;
    end;

    Json := TJSONObject.ParseJSONValue(Resp.ContentAsString(TEncoding.UTF8)) as TJSONObject;
    if Json = nil then
    begin
      AError := 'Resposta inválida ao renovar token Dropbox.';
      Exit;
    end;
    try
      if Json.TryGetValue<string>('access_token', AAccessToken) and (AAccessToken <> '') then
        Result := True
      else
        AError := 'access_token ausente na resposta do Dropbox.';
    finally
      Json.Free;
    end;
  finally
    Form.Free;
    Http.Free;
  end;
end;

function IsRateLimitResponse(AStatusCode: Integer; const ABody: string): Boolean;
begin
  Result := (AStatusCode = 429) or
            (Pos('TOO MANY REQUESTS', UpperCase(ABody)) > 0) or
            (Pos('TOO_MANY_WRITE_OPERATIONS', UpperCase(ABody)) > 0);
end;

function PostOctetStreamWithRetry(
  const AUrl, AAccessToken, ADropboxApiArg: string;
  AStream: TStream;
  out ARespBody: string;
  out AError: string
): Boolean;
var
  Attempt, MaxAttempts: Integer;
  Http: THTTPClient;
  Headers: TNetHeaders;
  Resp: IHTTPResponse;
  IsRateLim: Boolean;
begin
  Result := False;
  ARespBody := '';
  AError := '';
  MaxAttempts := DROPBOX_MAX_RETRIES;

  SetLength(Headers, 3);
  Headers[0] := TNameValuePair.Create('Authorization', 'Bearer ' + AAccessToken);
  Headers[1] := TNameValuePair.Create('Content-Type', 'application/octet-stream');
  Headers[2] := TNameValuePair.Create('Dropbox-API-Arg', ADropboxApiArg);

  Attempt := 0;
  while Attempt < MaxAttempts do
  begin
    Inc(Attempt);
    IsRateLim := False;
    Http := CreateHttpClient;
    try
      try
        AStream.Position := 0;
        Resp := Http.Post(AUrl, AStream, nil, Headers);
        ARespBody := Resp.ContentAsString(TEncoding.UTF8);
        if (Resp.StatusCode >= 200) and (Resp.StatusCode < 300) then
          Exit(True);
        IsRateLim := IsRateLimitResponse(Resp.StatusCode, ARespBody);
        AError := Format('HTTP %d: %s', [Resp.StatusCode, ARespBody]);
      except
        on E: Exception do
          AError := E.Message;
      end;
    finally
      Http.Free;
    end;

    if IsRateLim and (MaxAttempts < DROPBOX_RATE_LIMIT_MAX_RETRIES) then
      MaxAttempts := DROPBOX_RATE_LIMIT_MAX_RETRIES;

    if Attempt < MaxAttempts then
    begin
      LogEvent(Format('Falha transitória Dropbox (%d/%d): %s', [Attempt, MaxAttempts, AError]), 'WARN');
      if IsRateLim then
        Sleep(Attempt * 5000)
      else
        Sleep(Attempt * 2000);
    end;
  end;
end;

function PostJsonWithRetry(
  const AUrl, AAccessToken, AJsonBody: string;
  out ARespBody: string;
  out AError: string
): Boolean;
var
  Attempt, MaxAttempts: Integer;
  Http: THTTPClient;
  Headers: TNetHeaders;
  BodyStream: TStringStream;
  Resp: IHTTPResponse;
  IsRateLim: Boolean;
begin
  Result := False;
  ARespBody := '';
  AError := '';
  MaxAttempts := DROPBOX_MAX_RETRIES;

  SetLength(Headers, 2);
  Headers[0] := TNameValuePair.Create('Authorization', 'Bearer ' + AAccessToken);
  Headers[1] := TNameValuePair.Create('Content-Type', 'application/json');

  Attempt := 0;
  while Attempt < MaxAttempts do
  begin
    Inc(Attempt);
    IsRateLim := False;
    Http := CreateHttpClient;
    BodyStream := TStringStream.Create(AJsonBody, TEncoding.UTF8);
    try
      try
        Resp := Http.Post(AUrl, BodyStream, nil, Headers);
        ARespBody := Resp.ContentAsString(TEncoding.UTF8);
        if (Resp.StatusCode >= 200) and (Resp.StatusCode < 300) then
          Exit(True);
        IsRateLim := IsRateLimitResponse(Resp.StatusCode, ARespBody);
        AError := Format('HTTP %d: %s', [Resp.StatusCode, ARespBody]);
      except
        on E: Exception do
          AError := E.Message;
      end;
    finally
      BodyStream.Free;
      Http.Free;
    end;

    if IsRateLim and (MaxAttempts < DROPBOX_RATE_LIMIT_MAX_RETRIES) then
      MaxAttempts := DROPBOX_RATE_LIMIT_MAX_RETRIES;

    if Attempt < MaxAttempts then
    begin
      if IsRateLim then
        Sleep(Attempt * 5000)
      else
        Sleep(Attempt * 2000);
    end;
  end;
end;

function CleanupOldBackups(
  const AAccessToken, ADestFolder, ADbName: string;
  out AWarning: string
): Boolean;
var
  ListReq, ListResp, Cursor, DeleteReq, DeleteResp, Err: string;
  HasMore: Boolean;
  Json, EntryObj: TJSONObject;
  Entries: TJSONArray;
  I: Integer;
  Tag, EntryName, PathLower, ModStr, Url: string;
  Items: TList<TDropboxFileItem>;
  Item: TDropboxFileItem;
begin
  Result := False;
  AWarning := '';
  Items := TList<TDropboxFileItem>.Create;
  try
    Url := 'https://api.dropboxapi.com/2/files/list_folder';
    ListReq := Format('{"path":"%s","recursive":false}', [ADestFolder]);

    while True do
    begin
      if not PostJsonWithRetry(Url, AAccessToken, ListReq, ListResp, Err) then
      begin
        AWarning := Err;
        Exit;
      end;

      Json := TJSONObject.ParseJSONValue(ListResp) as TJSONObject;
      if Json = nil then
      begin
        AWarning := 'Resposta inválida em list_folder.';
        Exit;
      end;
      try
        Entries := Json.GetValue('entries') as TJSONArray;
        if Entries <> nil then
          for I := 0 to Entries.Count - 1 do
          begin
            EntryObj := Entries.Items[I] as TJSONObject;
            if EntryObj = nil then Continue;
            if (EntryObj.Values['.tag'] = nil) or (EntryObj.Values['.tag'].Value <> 'file') then Continue;
            if not EntryObj.TryGetValue<string>('name', EntryName) then Continue;
            if ADbName <> '' then
            begin
              if not EntryName.StartsWith(ADbName + '_') then Continue;
            end
            else if not LowerCase(EntryName).EndsWith('.zip') then
              Continue;

            Item.Name := EntryName;
            EntryObj.TryGetValue<string>('path_lower', PathLower);
            Item.PathLower := PathLower;
            Item.ServerModified := 0;
            if EntryObj.TryGetValue<string>('server_modified', ModStr) then
              try
                Item.ServerModified := ISO8601ToDate(ModStr, True);
              except
                Item.ServerModified := 0;
              end;
            Items.Add(Item);
          end;

        HasMore := False;
        Json.TryGetValue<Boolean>('has_more', HasMore);
        if not HasMore then
          Break;

        Cursor := '';
        Json.TryGetValue<string>('cursor', Cursor);
        Url := 'https://api.dropboxapi.com/2/files/list_folder/continue';
        ListReq := Format('{"cursor":"%s"}', [Cursor]);
      finally
        Json.Free;
      end;
    end;

    Items.Sort(TComparer<TDropboxFileItem>.Construct(
      function(const L, R: TDropboxFileItem): Integer
      begin
        if L.ServerModified > R.ServerModified then Result := -1
        else if L.ServerModified < R.ServerModified then Result := 1
        else Result := 0;
      end
    ));

    for I := 3 to Items.Count - 1 do
    begin
      DeleteReq := Format('{"path":"%s"}', [Items[I].PathLower]);
      if not PostJsonWithRetry(
        'https://api.dropboxapi.com/2/files/delete_v2',
        AAccessToken,
        DeleteReq,
        DeleteResp,
        Err
      ) then
        AWarning := 'Falha ao remover backup antigo no Dropbox: ' + Err;
    end;

    Result := AWarning = '';
  finally
    Items.Free;
  end;
end;

function UploadToDropbox(
  const AFilePath: string;
  const ADbName: string;
  const ADestFolder: string;
  ACleanOld: Boolean;
  out AMsg: string
): Boolean;
var
  AppKey, AppSecret, RefreshToken, AccessToken, Err: string;
  FileName, DropboxPath, ApiArg, RespBody, SessionId, Warn: string;
  FS: TFileStream;
  ChunkStream: TMemoryStream;
  Buffer: TBytes;
  FileSize, Offset: Int64;
  BytesRead: Integer;
  Json: TJSONObject;
begin
  Result := False;
  AMsg := '';

  if GetDropboxCredentials(AppKey, AppSecret, RefreshToken) then
  begin
    if not ExchangeRefreshToken(AppKey, AppSecret, RefreshToken, AccessToken, Err) then
    begin
      AMsg := 'Erro ao autenticar no Dropbox: ' + Err;
      Exit;
    end;
  end
  else if not GetDropboxAccessToken(AccessToken) then
  begin
    AMsg := 'Dropbox não configurado (informe OAuth ou Access Token na aba Credenciais / .env.developer).';
    Exit;
  end;

  FileName := ExtractFileName(AFilePath);
  DropboxPath := ADestFolder + '/' + FileName;

  FS := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
  ChunkStream := TMemoryStream.Create;
  try
    FileSize := FS.Size;
    SetLength(Buffer, DROPBOX_CHUNK_SIZE);

    if FileSize <= DROPBOX_CHUNK_SIZE then
    begin
      ChunkStream.Clear;
      if FileSize > 0 then
        ChunkStream.CopyFrom(FS, FileSize);
      ApiArg := Format('{"path":"%s","mode":"overwrite","mute":true}', [DropboxPath]);
      if not PostOctetStreamWithRetry(
        'https://content.dropboxapi.com/2/files/upload',
        AccessToken,
        ApiArg,
        ChunkStream,
        RespBody,
        Err
      ) then
      begin
        AMsg := 'Erro no upload para o Dropbox: ' + Err;
        Exit;
      end;
    end
    else
    begin
      BytesRead := FS.Read(Buffer[0], DROPBOX_CHUNK_SIZE);
      ChunkStream.Clear;
      ChunkStream.WriteBuffer(Buffer[0], BytesRead);
      Offset := BytesRead;

      if not PostOctetStreamWithRetry(
        'https://content.dropboxapi.com/2/files/upload_session/start',
        AccessToken,
        '{"close":false}',
        ChunkStream,
        RespBody,
        Err
      ) then
      begin
        AMsg := 'Erro ao iniciar sessão Dropbox: ' + Err;
        Exit;
      end;

      Json := TJSONObject.ParseJSONValue(RespBody) as TJSONObject;
      if (Json = nil) or not Json.TryGetValue<string>('session_id', SessionId) then
      begin
        Json.Free;
        AMsg := 'session_id ausente na resposta do Dropbox.';
        Exit;
      end;
      Json.Free;

      while Offset < FileSize do
      begin
        BytesRead := FS.Read(Buffer[0], DROPBOX_CHUNK_SIZE);
        if BytesRead <= 0 then
          Break;

        ChunkStream.Clear;
        ChunkStream.WriteBuffer(Buffer[0], BytesRead);

        if (Offset + BytesRead) >= FileSize then
        begin
          ApiArg := Format(
            '{"cursor":{"session_id":"%s","offset":%d},"commit":{"path":"%s","mode":"overwrite","mute":true}}',
            [SessionId, Offset, DropboxPath]
          );
          if not PostOctetStreamWithRetry(
            'https://content.dropboxapi.com/2/files/upload_session/finish',
            AccessToken,
            ApiArg,
            ChunkStream,
            RespBody,
            Err
          ) then
          begin
            AMsg := 'Erro ao finalizar upload Dropbox: ' + Err;
            Exit;
          end;
        end
        else
        begin
          ApiArg := Format('{"cursor":{"session_id":"%s","offset":%d},"close":false}', [SessionId, Offset]);
          if not PostOctetStreamWithRetry(
            'https://content.dropboxapi.com/2/files/upload_session/append_v2',
            AccessToken,
            ApiArg,
            ChunkStream,
            RespBody,
            Err
          ) then
          begin
            AMsg := 'Erro ao enviar parte para o Dropbox: ' + Err;
            Exit;
          end;
        end;

        Inc(Offset, BytesRead);
      end;
    end;
  finally
    ChunkStream.Free;
    FS.Free;
  end;

  if ACleanOld then
  begin
    try
      if CleanupOldBackups(AccessToken, ADestFolder, ADbName, Warn) then
        AMsg := Format('Enviado para Dropbox (%s), mantendo os 3 mais recentes.', [ADestFolder])
      else
        AMsg := Format('Enviado para Dropbox (%s). (Aviso na limpeza: %s)', [ADestFolder, Warn]);
    except
      on E: Exception do
        AMsg := Format('Enviado para Dropbox (%s). (Aviso na limpeza: %s)', [ADestFolder, E.Message]);
    end;
  end
  else
    AMsg := Format('Enviado para Dropbox (%s).', [ADestFolder]);

  Result := True;
end;

function AcquireDropboxAccessToken(out AAccessToken, AError: string): Boolean;
var
  AppKey, AppSecret, RefreshToken: string;
begin
  Result := False;
  AAccessToken := '';
  AError := '';

  if GetDropboxCredentials(AppKey, AppSecret, RefreshToken) then
  begin
    if not ExchangeRefreshToken(AppKey, AppSecret, RefreshToken, AAccessToken, AError) then
      AError := 'Erro ao autenticar no Dropbox: ' + AError
    else
      Result := True;
  end
  else if GetDropboxAccessToken(AAccessToken) then
    Result := True
  else
    AError := 'Dropbox não configurado.';
end;

function DownloadDropboxToStream(
  const ADropboxPath: string;
  AOutStream: TStream;
  out AError: string
): Boolean;
var
  AccessToken, ApiArg: string;
  Http: THTTPClient;
  EmptyReq: TMemoryStream;
  Headers: TNetHeaders;
  Resp: IHTTPResponse;
begin
  Result := False;
  AError := '';

  if not AcquireDropboxAccessToken(AccessToken, AError) then
    Exit;

  Http := CreateHttpClient;
  Http.ContentType := '';
  EmptyReq := TMemoryStream.Create;
  try
    try
      ApiArg := Format('{"path":"%s"}', [ADropboxPath]);
      SetLength(Headers, 2);
      Headers[0] := TNameValuePair.Create('Authorization', 'Bearer ' + AccessToken);
      Headers[1] := TNameValuePair.Create('Dropbox-API-Arg', ApiArg);

      Resp := Http.Post('https://content.dropboxapi.com/2/files/download', EmptyReq, AOutStream, Headers);
      if (Resp.StatusCode >= 200) and (Resp.StatusCode < 300) then
        Exit(True);

      if Resp.StatusCode = 409 then
        AError := 'Arquivo de atualização não encontrado no Dropbox.'
      else
        AError := Format('HTTP %d ao baixar do Dropbox.', [Resp.StatusCode]);
    except
      on E: Exception do
        AError := E.Message;
    end;
  finally
    EmptyReq.Free;
    Http.Free;
  end;
end;

function DownloadDropboxText(
  const ADropboxPath: string;
  out AText: string;
  out AError: string
): Boolean;
var
  Mem: TMemoryStream;
  Bytes: TBytes;
begin
  Result := False;
  AText := '';
  AError := '';

  Mem := TMemoryStream.Create;
  try
    if not DownloadDropboxToStream(ADropboxPath, Mem, AError) then
      Exit;
    if Mem.Size > 0 then
    begin
      SetLength(Bytes, Mem.Size);
      Mem.Position := 0;
      Mem.ReadBuffer(Bytes[0], Mem.Size);
      AText := TEncoding.UTF8.GetString(Bytes);
    end;
    Result := True;
  finally
    Mem.Free;
  end;
end;

function DownloadFromDropbox(
  const ADropboxPath: string;
  const ALocalDestPath: string;
  out AError: string
): Boolean;
var
  TempPart, DestDir: string;
  FS: TFileStream;
begin
  Result := False;
  AError := '';

  DestDir := ExtractFileDir(ALocalDestPath);
  if (DestDir <> '') and not TDirectory.Exists(DestDir) then
    TDirectory.CreateDirectory(DestDir);

  TempPart := ALocalDestPath + '.part';
  if TFile.Exists(TempPart) then
    TFile.Delete(TempPart);

  FS := TFileStream.Create(TempPart, fmCreate);
  try
    if not DownloadDropboxToStream(ADropboxPath, FS, AError) then
      Exit;
  finally
    FS.Free;
  end;

  if TFile.Exists(ALocalDestPath) then
    TFile.Delete(ALocalDestPath);
  TFile.Move(TempPart, ALocalDestPath);
  Result := True;
end;

end.
