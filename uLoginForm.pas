unit uLoginForm;

{
  Diálogo de autenticação por Senha do Dia criado 100% por código (sem .dfm).
  Reutilizado na abertura do aplicativo e na confirmação da restauração.
}

interface

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.UITypes,
  Vcl.Graphics,
  Vcl.Controls,
  Vcl.Forms,
  Vcl.StdCtrls,
  Vcl.ExtCtrls,
  Vcl.Dialogs;

type
  TLoginForm = class(TForm)
  private
    FLblPrompt: TLabel;
    FEdtPassword: TEdit;
    FLblMsg: TLabel;
    FBtnOk: TButton;
    FBtnCancel: TButton;
    FRetryTimer: TTimer;
    FAttempts: Integer;
    FMaxAttempts: Integer;
    FAuthenticated: Boolean;
    FLogContext: string;
    procedure OnConfirmClick(Sender: TObject);
    procedure OnCancelClick(Sender: TObject);
    procedure OnRetryTimer(Sender: TObject);
  protected
    procedure CreateParams(var Params: TCreateParams); override;
  public
    constructor CreateDialog(
      const ATitle, APrompt, ALogContext: string;
      AMaxAttempts: Integer = 3
    );
    class function Execute(
      const ATitle, APrompt, ALogContext: string;
      AMaxAttempts: Integer = 3
    ): Boolean;
  end;

implementation

uses
  uDailyPassword,
  uLogger;

const
  CLR_BRAND_DARK = $00683C15; // #153C68
  CLR_BRAND      = $00B26C25; // #256CB2
  CLR_BG         = $00F5F2EE; // #EEF2F5
  CLR_RED        = $003A3AD1;

constructor TLoginForm.CreateDialog(
  const ATitle, APrompt, ALogContext: string;
  AMaxAttempts: Integer
);
var
  Hdr, Accent, Card: TPanel;
  LblBrand: TLabel;
  LblCredit: TLabel;
begin
  inherited CreateNew(nil);
  FMaxAttempts := AMaxAttempts;
  FAttempts := 0;
  FAuthenticated := False;
  FLogContext := ALogContext;

  Caption := ATitle;
  BorderStyle := bsDialog;
  Position := poScreenCenter;
  FormStyle := fsStayOnTop;
  ClientWidth := 400;
  ClientHeight := 260;
  Color := CLR_BG;
  Font.Name := 'Segoe UI';
  Font.Size := 9;
  if not Application.Icon.Empty then
    Icon.Assign(Application.Icon);

  Hdr := TPanel.Create(Self);
  Hdr.Parent := Self;
  Hdr.Left := 0; Hdr.Top := 0; Hdr.Width := ClientWidth; Hdr.Height := 52;
  Hdr.BevelOuter := bvNone;
  Hdr.ParentBackground := False;
  Hdr.Color := CLR_BRAND_DARK;

  Accent := TPanel.Create(Hdr);
  Accent.Parent := Hdr;
  Accent.Left := 0; Accent.Top := 49; Accent.Width := ClientWidth; Accent.Height := 3;
  Accent.BevelOuter := bvNone;
  Accent.ParentBackground := False;
  Accent.Color := CLR_BRAND;

  LblBrand := TLabel.Create(Hdr);
  LblBrand.Parent := Hdr;
  LblBrand.Left := 20; LblBrand.Top := 12; LblBrand.Width := ClientWidth - 40; LblBrand.Height := 26;
  LblBrand.AutoSize := False;
  LblBrand.Alignment := taCenter;
  LblBrand.Layout := tlCenter;
  LblBrand.Font.Size := 12;
  LblBrand.Font.Style := [fsBold];
  LblBrand.Font.Color := clWhite;
  LblBrand.Caption := 'Acesso Restrito';

  Card := TPanel.Create(Self);
  Card.Parent := Self;
  Card.Left := 20; Card.Top := 68; Card.Width := ClientWidth - 40; Card.Height := 152;
  Card.BevelOuter := bvNone;
  Card.BevelInner := bvNone;
  Card.BevelKind := bkFlat;
  Card.BorderStyle := bsNone;
  Card.ParentBackground := False;
  Card.Color := clWhite;

  FLblPrompt := TLabel.Create(Card);
  FLblPrompt.Parent := Card;
  FLblPrompt.Left := 16; FLblPrompt.Top := 14;
  FLblPrompt.Width := Card.Width - 32; FLblPrompt.Height := 24;
  FLblPrompt.AutoSize := False;
  FLblPrompt.Alignment := taCenter;
  FLblPrompt.Layout := tlCenter;
  FLblPrompt.Font.Style := [fsBold];
  FLblPrompt.Font.Size := 10;
  FLblPrompt.Font.Color := $002D221B;
  FLblPrompt.Caption := APrompt;

  FEdtPassword := TEdit.Create(Card);
  FEdtPassword.Parent := Card;
  FEdtPassword.Left := 45; FEdtPassword.Top := 46;
  FEdtPassword.Width := Card.Width - 90; FEdtPassword.Height := 28;
  FEdtPassword.Font.Size := 11;
  FEdtPassword.PasswordChar := '*';
  FEdtPassword.Alignment := taCenter;

  FLblMsg := TLabel.Create(Card);
  FLblMsg.Parent := Card;
  FLblMsg.Left := 16; FLblMsg.Top := 80;
  FLblMsg.Width := Card.Width - 32; FLblMsg.Height := 20;
  FLblMsg.AutoSize := False;
  FLblMsg.Alignment := taCenter;
  FLblMsg.Layout := tlCenter;
  FLblMsg.Font.Color := CLR_RED;
  FLblMsg.Caption := '';

  FBtnOk := TButton.Create(Card);
  FBtnOk.Parent := Card;
  FBtnOk.Left := 58; FBtnOk.Top := 106;
  FBtnOk.Width := 116; FBtnOk.Height := 32;
  FBtnOk.Font.Style := [fsBold];
  FBtnOk.Caption := 'Confirmar';
  FBtnOk.Default := True;
  FBtnOk.OnClick := OnConfirmClick;

  FBtnCancel := TButton.Create(Card);
  FBtnCancel.Parent := Card;
  FBtnCancel.Left := 186; FBtnCancel.Top := 106;
  FBtnCancel.Width := 116; FBtnCancel.Height := 32;
  FBtnCancel.Caption := 'Cancelar';
  FBtnCancel.Cancel := True;
  FBtnCancel.OnClick := OnCancelClick;

  FRetryTimer := TTimer.Create(Self);
  FRetryTimer.Enabled := False;
  FRetryTimer.Interval := 1500;
  FRetryTimer.OnTimer := OnRetryTimer;

  LblCredit := TLabel.Create(Self);
  LblCredit.Parent := Self;
  LblCredit.Left := 20; LblCredit.Top := 230;
  LblCredit.Width := ClientWidth - 40; LblCredit.Height := 18;
  LblCredit.AutoSize := False;
  LblCredit.Alignment := taCenter;
  LblCredit.Layout := tlCenter;
  LblCredit.Font.Size := 8;
  LblCredit.Font.Color := $007C6D62;
  LblCredit.Caption := 'AutoBackup v1.0.6 (32 bits)  •  By: Wilquer Santos';

  ActiveControl := FEdtPassword;
end;

procedure TLoginForm.CreateParams(var Params: TCreateParams);
begin
  inherited CreateParams(Params);
  if Assigned(Application.MainForm) then
    Params.WndParent := Application.MainForm.Handle
  else
  begin
    Params.ExStyle := (Params.ExStyle or WS_EX_APPWINDOW) and (not WS_EX_TOOLWINDOW);
    Params.WndParent := 0;
  end;
end;

procedure TLoginForm.OnConfirmClick(Sender: TObject);
var
  Remaining: Integer;
begin
  if FRetryTimer.Enabled then
    Exit;

  if ValidarSenhaDoDia(FEdtPassword.Text, False) then
  begin
    FAuthenticated := True;
    LogEvent(FLogContext + ': acesso liberado via senha do dia.', 'INFO');
    ModalResult := mrOk;
    Exit;
  end;

  Inc(FAttempts);
  FEdtPassword.Clear;
  LogEvent(Format('%s: senha do dia inválida (tentativa %d/%d).', [FLogContext, FAttempts, FMaxAttempts]), 'WARN');

  if FAttempts >= FMaxAttempts then
  begin
    MessageDlg('Número máximo de tentativas excedido.', mtError, [mbOK], 0);
    ModalResult := mrCancel;
    Exit;
  end;

  Remaining := FMaxAttempts - FAttempts;
  FLblMsg.Caption := Format('Senha incorreta. Tentativas restantes: %d.', [Remaining]);
  FEdtPassword.Enabled := False;
  FBtnOk.Enabled := False;
  FRetryTimer.Enabled := True;
end;

procedure TLoginForm.OnCancelClick(Sender: TObject);
begin
  FAuthenticated := False;
  ModalResult := mrCancel;
end;

procedure TLoginForm.OnRetryTimer(Sender: TObject);
begin
  FRetryTimer.Enabled := False;
  FEdtPassword.Enabled := True;
  FBtnOk.Enabled := True;
  if FEdtPassword.CanFocus then
    FEdtPassword.SetFocus;
end;

class function TLoginForm.Execute(
  const ATitle, APrompt, ALogContext: string;
  AMaxAttempts: Integer
): Boolean;
var
  Frm: TLoginForm;
begin
  Frm := TLoginForm.CreateDialog(ATitle, APrompt, ALogContext, AMaxAttempts);
  try
    Result := (Frm.ShowModal = mrOk) and Frm.FAuthenticated;
  finally
    Frm.Free;
  end;
end;

end.
