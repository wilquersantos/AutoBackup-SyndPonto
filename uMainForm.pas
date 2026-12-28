unit uMainForm;

{
  AutoBackup — Interface limpa e direta de Backup e Restauração (VCL 100% por código).
  - Apenas 2 abas: Backup e Restauração.
  - Sem exibição de informações técnicas de Firebird, Agendador do Windows ou Unidade Interna/Externa.
}

interface

uses
  Winapi.Windows,
  Winapi.Messages,
  Winapi.ShellAPI,
  System.SysUtils,
  System.Classes,
  System.UITypes,
  System.IOUtils,
  System.Generics.Collections,
  Vcl.Graphics,
  Vcl.Controls,
  Vcl.Forms,
  Vcl.StdCtrls,
  Vcl.ExtCtrls,
  Vcl.Dialogs,
  Vcl.FileCtrl,
  Vcl.ComCtrls,
  uConfig,
  uBackupEngine;

const
  APP_VERSION = '1.0.5';
  APP_AUTHOR  = 'Wilquer Santos';

  // Paleta moderna (formato BGR Delphi: $00BBGGRR)
  CLR_BRAND_DARK   = $00683C15; // #153C68
  CLR_BRAND        = $00B26C25; // #256CB2
  CLR_BRAND_HOVER  = $0094561D; // #1D5694
  CLR_BRAND_SOFT   = $00FBF3EA; // #EAF3FB
  CLR_BG           = $00F5F2EE; // #EEF2F5
  CLR_CARD         = $00FFFFFF; // #FFFFFF
  CLR_BORDER       = $00E0D8D0; // #D0D8E0
  CLR_TEXT         = $002D221B; // #1B222D
  CLR_MUTED        = $007C6D62; // #626D7C
  CLR_GREEN        = $0042962E; // #2E9642
  CLR_GREEN_HOVER  = $00347A23; // #237A34
  CLR_RED          = $003A3AD1; // #D13A3A
  CLR_AMBER        = $00167BD1; // #D17B16
  CLR_AMBER_HOVER  = $001062A8; // #A86210
  CLR_NEUTRAL_BG   = $00F1ECE8; // #E8ECF1
  CLR_NEUTRAL_HOV  = $00E3DCD5; // #D5DCE3
  CLR_DISABLED_BG  = $00F4F1EE; // #EEF1F4
  CLR_DISABLED_FG  = $00B2A89E; // #9EA8B2

  DAY_NAMES: array[0..6] of string = (
    'Domingo', 'Segunda', 'Terça', 'Quarta', 'Quinta', 'Sexta', 'Sábado'
  );
  DAY_XML_TAGS: array[0..6] of string = (
    '<Sunday />', '<Monday />', '<Tuesday />', '<Wednesday />',
    '<Thursday />', '<Friday />', '<Saturday />'
  );

type
  TUiButton = class(TCustomControl)
  private
    FHover: Boolean;
    FPressed: Boolean;
    FBaseColor: TColor;
    FHoverColor: TColor;
    FBorderColor: TColor;
    FTextColor: TColor;
    FRadius: Integer;
    FIsTab: Boolean;
    FActiveTab: Boolean;
    FOnClick: TNotifyEvent;
    procedure CMMouseEnter(var Msg: TMessage); message CM_MOUSEENTER;
    procedure CMMouseLeave(var Msg: TMessage); message CM_MOUSELEAVE;
    procedure CMTextChanged(var Msg: TMessage); message CM_TEXTCHANGED;
    procedure SetActiveTab(AValue: Boolean);
  protected
    procedure Paint; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure SetEnabled(Value: Boolean); override;
  public
    constructor CreateStyled(
      AOwner: TComponent;
      AParent: TWinControl;
      ALeft, ATop, AWidth, AHeight: Integer;
      const ACaption: string;
      ABaseColor, AHoverColor, ATextColor, ABorderColor: TColor;
      ATag: Integer = 0
    );
    constructor CreateTab(
      AOwner: TComponent;
      AParent: TWinControl;
      ALeft, AWidth: Integer;
      const ACaption: string;
      ATag: Integer
    );
    property ActiveTab: Boolean read FActiveTab write SetActiveTab;
    property OnClick: TNotifyEvent read FOnClick write FOnClick;
    property Caption;
  end;

  TCardPanel = class(TCustomControl)
  private
    FAccentColor: TColor;
    FBorderColor: TColor;
    FHasAccent: Boolean;
    procedure SetAccentColor(AValue: TColor);
  protected
    procedure Paint; override;
  public
    constructor CreateCard(
      AOwner: TComponent;
      AParent: TWinControl;
      ALeft, ATop, AWidth, AHeight: Integer;
      AHasAccent: Boolean = False
    );
    property AccentColor: TColor read FAccentColor write SetAccentColor;
  end;

  TMainForm = class(TForm)
  private
    FCfg: TAppConfig;
    FBusy: Boolean;
    FUpdateCheckedOnce: Boolean;
    FActivePageIdx: Integer;

    // Cabeçalho
    FBtnCheckUpdate: TUiButton;

    // Navegação (3 abas: Backup, Restauração e E-mail SMTP)
    FTabButtons: array[0..2] of TUiButton;
    FPages: array[0..2] of TPanel;

    // Aba Backup
    FCardBkpSvc: TCardPanel;
    FLedBkpSvc: TShape;
    FLblBkpSvcState: TLabel;
    FEdtServiceName: TEdit;
    FBtnStartService: TUiButton;
    FBtnStopService: TUiButton;
    FBtnRemoveService: TUiButton;

    FLblFoldersInfo: TLabel;
    FBtnAddFolder: TUiButton;
    FBtnRemoveFolder: TUiButton;
    FEdtDestPath: TEdit;
    FBtnBrowseDest: TUiButton;
    FCmbVolume: TComboBox;
    FEdtInitDelay: TEdit;
    FEdtRetention: TEdit;
    FEdtGbakPath: TEdit;
    FBtnBrowseGbak: TUiButton;
    FDayChecks: array[0..6] of TCheckBox;
    FTimeChecks: array[0..23] of TCheckBox;
    FLblLastBackup: TLabel;
    FBtnRefresh: TUiButton;
    FBtnOpenLogs: TUiButton;
    FBtnRunBackup: TUiButton;

    // Aba Restauração
    FEdtRestoreSrc: TEdit;
    FBtnValidateRestore: TUiButton;
    FBtnRunRestore: TUiButton;

    // Aba E-mail (SMTP)
    FChkSmtpEnabled: TCheckBox;
    FCmbSmtpPreset: TComboBox;
    FEdtSmtpHost: TEdit;
    FEdtSmtpPort: TEdit;
    FCmbSmtpSecurity: TComboBox;
    FEdtSmtpUser: TEdit;
    FEdtSmtpPass: TEdit;
    FChkShowSmtpPass: TCheckBox;
    FEdtSmtpCopy: TEdit;
    FEdtSupportContact: TEdit;
    FChkSmtpAttachBackup: TCheckBox;
    FBtnSaveSmtp: TUiButton;
    FBtnTestSmtp: TUiButton;

    // Barra de status
    FStatusDot: TShape;
    FLblStatus: TLabel;

    procedure BuildUi;
    procedure BuildHeader;
    procedure BuildNavBar;
    procedure BuildStatusBar;
    procedure BuildBackupTab;
    procedure BuildRestoreTab;
    procedure BuildSmtpTab;
    procedure SwitchPage(AIndex: Integer);
    procedure PopulateFromConfig;
    procedure ReadControlsToConfig(out ACfg: TAppConfig);
    function ValidatePaths(AAskSelectIfEmpty: Boolean): Boolean;
    function ValidateSelections: Boolean;
    function EnsureDbCredentials(out ADbUser, ADbPass: string): Boolean;
    procedure UpdateStatus(const AText: string; AColor: TColor);
    procedure ToggleScheduleControls(AEnabled: Boolean);
    procedure UpdateLastBackupLabel;
    procedure UpdateFoldersSummaryLabel;
    procedure CheckServiceStatus;
    procedure StartUpdateCheck(ASilent: Boolean);

    procedure OnTabClick(Sender: TObject);
    procedure OnFormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OnFormShow(Sender: TObject);
    procedure OnCheckUpdateClick(Sender: TObject);
    procedure OnRefreshClick(Sender: TObject);
    procedure OnOpenLogsClick(Sender: TObject);
    procedure OnDestExit(Sender: TObject);
    procedure OnBrowseDest(Sender: TObject);
    procedure OnAddExtraFolder(Sender: TObject);
    procedure OnRemoveExtraFolder(Sender: TObject);
    procedure OnBrowseGbak(Sender: TObject);
    procedure OnBrowseRestoreSrc(Sender: TObject);
    procedure OnValidateRestoreSrc(Sender: TObject);
    procedure OnStartService(Sender: TObject);
    procedure OnStopService(Sender: TObject);
    procedure OnRemoveService(Sender: TObject);
    procedure OnRunManualBackup(Sender: TObject);
    procedure OnRunManualRestore(Sender: TObject);
    procedure OnSmtpPresetChange(Sender: TObject);
    procedure OnSmtpSecurityChange(Sender: TObject);
    procedure OnShowSmtpPassClick(Sender: TObject);
    procedure OnSaveSmtpClick(Sender: TObject);
    procedure OnTestSmtpClick(Sender: TObject);
  protected
    procedure CreateParams(var Params: TCreateParams); override;
  public
    constructor Create(AOwner: TComponent); override;
    constructor CreateMain;
  end;

implementation

uses
  uLogger,
  uMutex,
  uSecrets,
  uVolumeHelper,
  uRemoteSender,
  uServiceManager,
  uWindowsService,
  uUpdater,
  uLoginForm;

type
  TCanvasParentAccess = class(TControl);

  TStyledDialogKind = (sdkSuccess, sdkInfo, sdkWarning, sdkError);

  TStyledDialogHelper = class
  private
    FDialog: TForm;
    FTargetFile: string;
    procedure OnOkClick(Sender: TObject);
    procedure OnCancelClick(Sender: TObject);
    procedure OnOpenFolderClick(Sender: TObject);
    procedure OnDlgKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
  public
    class procedure Show(
      AOwner: TComponent;
      AKind: TStyledDialogKind;
      const ATitle, ASubtitle, ABody: string
    );
    class function ConfirmUpdate(
      AOwner: TComponent;
      const ACurrentVer, ALatestVer, ANotes: string
    ): Boolean;
    class procedure ShowRestoreDetails(
      AOwner: TComponent;
      const AReport: TRestoreReport
    );
  end;

{ TUiButton }

constructor TUiButton.CreateStyled(
  AOwner: TComponent;
  AParent: TWinControl;
  ALeft, ATop, AWidth, AHeight: Integer;
  const ACaption: string;
  ABaseColor, AHoverColor, ATextColor, ABorderColor: TColor;
  ATag: Integer
);
begin
  inherited Create(AOwner);
  Parent := AParent;
  Left := ALeft;
  Top := ATop;
  Width := AWidth;
  Height := AHeight;
  Caption := ACaption;
  Tag := ATag;
  FBaseColor := ABaseColor;
  FHoverColor := AHoverColor;
  FTextColor := ATextColor;
  FBorderColor := ABorderColor;
  FRadius := 6;
  FIsTab := False;
  FActiveTab := False;
  DoubleBuffered := True;
  Cursor := crHandPoint;
  Font.Name := 'Segoe UI';
  Font.Size := 9;
  Font.Style := [fsBold];
end;

constructor TUiButton.CreateTab(
  AOwner: TComponent;
  AParent: TWinControl;
  ALeft, AWidth: Integer;
  const ACaption: string;
  ATag: Integer
);
begin
  inherited Create(AOwner);
  Parent := AParent;
  Left := ALeft;
  Top := 0;
  Width := AWidth;
  Height := AParent.Height - 1;
  Caption := ACaption;
  Tag := ATag;
  FIsTab := True;
  FActiveTab := False;
  FBaseColor := clWhite;
  FHoverColor := CLR_BRAND_SOFT;
  FTextColor := CLR_MUTED;
  FBorderColor := clNone;
  FRadius := 0;
  DoubleBuffered := True;
  Cursor := crHandPoint;
  Font.Name := 'Segoe UI';
  Font.Size := 9;
  Font.Style := [fsBold];
end;

procedure TUiButton.SetActiveTab(AValue: Boolean);
begin
  if FActiveTab <> AValue then
  begin
    FActiveTab := AValue;
    Invalidate;
  end;
end;

procedure TUiButton.SetEnabled(Value: Boolean);
begin
  inherited SetEnabled(Value);
  if Value then
    Cursor := crHandPoint
  else
  begin
    Cursor := crDefault;
    FHover := False;
    FPressed := False;
  end;
  Invalidate;
end;

procedure TUiButton.CMMouseEnter(var Msg: TMessage);
begin
  inherited;
  if Enabled then
  begin
    FHover := True;
    Invalidate;
  end;
end;

procedure TUiButton.CMMouseLeave(var Msg: TMessage);
begin
  inherited;
  FHover := False;
  FPressed := False;
  Invalidate;
end;

procedure TUiButton.CMTextChanged(var Msg: TMessage);
begin
  inherited;
  Invalidate;
end;

procedure TUiButton.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  inherited;
  if Enabled and (Button = mbLeft) then
  begin
    FPressed := True;
    Invalidate;
  end;
end;

procedure TUiButton.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  WasPressed: Boolean;
begin
  inherited;
  WasPressed := FPressed;
  FPressed := False;
  Invalidate;
  if Enabled and WasPressed and (Button = mbLeft) and PtInRect(ClientRect, Point(X, Y)) then
    if Assigned(FOnClick) then
      FOnClick(Self);
end;

procedure TUiButton.Paint;
var
  R: TRect;
  Bg, Fg: TColor;
  Txt: string;
begin
  R := ClientRect;
  Canvas.Font.Assign(Font);

  if FIsTab then
  begin
    if FActiveTab then
    begin
      Bg := CLR_BRAND_SOFT;
      Fg := CLR_BRAND;
    end
    else if FHover then
    begin
      Bg := $00F7F4F1;
      Fg := CLR_TEXT;
    end
    else
    begin
      Bg := clWhite;
      Fg := CLR_MUTED;
    end;

    Canvas.Brush.Style := bsSolid;
    Canvas.Brush.Color := Bg;
    Canvas.FillRect(R);

    if FActiveTab then
    begin
      Canvas.Brush.Color := CLR_BRAND;
      Canvas.FillRect(Rect(0, Height - 3, Width, Height));
    end;

    Canvas.Font.Color := Fg;
    Canvas.Brush.Style := bsClear;
    Txt := Caption;
    DrawTextW(Canvas.Handle, PWideChar(Txt), Length(Txt), R, DT_CENTER or DT_VCENTER or DT_SINGLELINE);
    Exit;
  end;

  if Parent <> nil then
    Canvas.Brush.Color := TCanvasParentAccess(Parent).Color
  else
    Canvas.Brush.Color := clWhite;
  Canvas.Brush.Style := bsSolid;
  Canvas.FillRect(R);

  if not Enabled then
  begin
    Bg := CLR_DISABLED_BG;
    Fg := CLR_DISABLED_FG;
    Canvas.Pen.Color := CLR_BORDER;
  end
  else
  begin
    if FPressed or FHover then
      Bg := FHoverColor
    else
      Bg := FBaseColor;
    Fg := FTextColor;
    if FBorderColor = clNone then
      Canvas.Pen.Color := Bg
    else
      Canvas.Pen.Color := FBorderColor;
  end;

  Canvas.Brush.Color := Bg;
  Canvas.Pen.Width := 1;
  Canvas.RoundRect(0, 0, Width, Height, FRadius, FRadius);

  Canvas.Font.Color := Fg;
  Canvas.Brush.Style := bsClear;
  Txt := Caption;
  DrawTextW(Canvas.Handle, PWideChar(Txt), Length(Txt), R, DT_CENTER or DT_VCENTER or DT_SINGLELINE);
end;

{ TCardPanel }

constructor TCardPanel.CreateCard(
  AOwner: TComponent;
  AParent: TWinControl;
  ALeft, ATop, AWidth, AHeight: Integer;
  AHasAccent: Boolean
);
begin
  inherited Create(AOwner);
  Parent := AParent;
  Left := ALeft;
  Top := ATop;
  Width := AWidth;
  Height := AHeight;
  Color := CLR_CARD;
  FBorderColor := CLR_BORDER;
  FAccentColor := $00B5ABA2;
  FHasAccent := AHasAccent;
  DoubleBuffered := True;
end;

procedure TCardPanel.SetAccentColor(AValue: TColor);
begin
  if FAccentColor <> AValue then
  begin
    FAccentColor := AValue;
    Invalidate;
  end;
end;

procedure TCardPanel.Paint;
begin
  Canvas.Brush.Style := bsSolid;
  Canvas.Brush.Color := CLR_BG;
  Canvas.FillRect(ClientRect);

  Canvas.Brush.Color := Color;
  Canvas.Pen.Color := FBorderColor;
  Canvas.Pen.Width := 1;
  Canvas.RoundRect(0, 0, Width, Height, 8, 8);

  if FHasAccent then
  begin
    Canvas.Brush.Color := FAccentColor;
    Canvas.Pen.Color := FAccentColor;
    Canvas.RoundRect(0, 0, 7, Height, 6, 6);
    Canvas.FillRect(Rect(3, 1, 6, Height - 1));
  end;
end;

{ Helpers }

function VolumeCodeToIndex(const ACode: string): Integer;
var
  S: string;
begin
  S := UpperCase(Trim(ACode));
  if S = '20' then Exit(1);
  if S = '10' then Exit(2);
  if S = '5' then Exit(3);
  if S = '1' then Exit(4);
  Result := 0;
end;

function IndexToVolumeCode(AIdx: Integer): string;
begin
  case AIdx of
    1: Result := '20';
    2: Result := '10';
    3: Result := '5';
    4: Result := '1';
  else
    Result := 'UNICO';
  end;
end;

function CreateLed(AParent: TWinControl; ALeft, ATop, ASize: Integer): TShape;
begin
  Result := TShape.Create(AParent);
  Result.Parent := AParent;
  Result.Shape := stCircle;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.Width := ASize;
  Result.Height := ASize;
  Result.Pen.Color := clWhite;
  Result.Pen.Width := 1;
  Result.Brush.Color := $00B5ABA2;
end;

function MakeLabel(
  AParent: TWinControl;
  ALeft, ATop, AWidth, AHeight: Integer;
  const ACaption: string;
  ASize: Integer = 9;
  ABold: Boolean = False;
  AColor: TColor = CLR_TEXT
): TLabel;
begin
  Result := TLabel.Create(AParent);
  Result.Parent := AParent;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.AutoSize := False;
  Result.Width := AWidth;
  Result.Height := AHeight;
  Result.Layout := tlCenter;
  Result.Font.Name := 'Segoe UI';
  Result.Font.Size := ASize;
  Result.Font.Color := AColor;
  if ABold then
    Result.Font.Style := [fsBold];
  Result.Caption := ACaption;
end;

procedure TStyledDialogHelper.OnOkClick(Sender: TObject);
begin
  if FDialog <> nil then
    FDialog.ModalResult := mrOk;
end;

procedure TStyledDialogHelper.OnCancelClick(Sender: TObject);
begin
  if FDialog <> nil then
    FDialog.ModalResult := mrCancel;
end;

procedure TStyledDialogHelper.OnOpenFolderClick(Sender: TObject);
begin
  if (FTargetFile <> '') and TFile.Exists(FTargetFile) then
    ShellExecuteW(0, 'open', 'explorer.exe', PWideChar('/select,"' + FTargetFile + '"'), nil, SW_SHOWNORMAL)
  else if (FTargetFile <> '') and TDirectory.Exists(ExtractFileDir(FTargetFile)) then
    ShellExecuteW(0, 'open', PWideChar(ExtractFileDir(FTargetFile)), nil, nil, SW_SHOWNORMAL);
end;

procedure TStyledDialogHelper.OnDlgKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if (Key = VK_ESCAPE) or (Key = VK_RETURN) then
  begin
    Key := 0;
    FDialog.ModalResult := mrOk;
  end;
end;

class procedure TStyledDialogHelper.Show(
  AOwner: TComponent;
  AKind: TStyledDialogKind;
  const ATitle, ASubtitle, ABody: string
);
const
  DLG_W = 540;
  BODY_LEFT = 20;
  BODY_W = DLG_W - 40;
  CLR_GREEN_BG = $00ECF7EE;
  CLR_AMBER_BG = $00E8F4FE;
  CLR_RED_BG   = $00EFEFFD;
var
  Helper: TStyledDialogHelper;
  Dlg: TForm;
  Hdr, BadgeBg, Footer, TopLine, AccentBar: TPanel;
  BadgeCircle: TShape;
  BadgeGlyph, LblTitle, LblSub, LblRow, LblKey: TLabel;
  EdtPath: TEdit;
  MemoErr: TMemo;
  RowCard: TCardPanel;
  BtnOk, BtnFolder: TUiButton;
  AccentColor, AccentHover, SoftBg: TColor;
  Glyph: string;
  Lines: TArray<string>;
  Line, CleanLine, FilePath, OtherLines: string;
  Y, I, RowH: Integer;
begin
  case AKind of
    sdkSuccess:
      begin
        AccentColor := CLR_GREEN;
        AccentHover := CLR_GREEN_HOVER;
        SoftBg := CLR_GREEN_BG;
        Glyph := '✓';
      end;
    sdkWarning:
      begin
        AccentColor := CLR_AMBER;
        AccentHover := CLR_AMBER_HOVER;
        SoftBg := CLR_AMBER_BG;
        Glyph := '!';
      end;
    sdkError:
      begin
        AccentColor := CLR_RED;
        AccentHover := $002A2AA8;
        SoftBg := CLR_RED_BG;
        Glyph := '✕';
      end;
  else
    begin
      AccentColor := CLR_BRAND;
      AccentHover := CLR_BRAND_HOVER;
      SoftBg := CLR_BRAND_SOFT;
      Glyph := 'i';
    end;
  end;

  Helper := TStyledDialogHelper.Create;
  Dlg := TForm.CreateNew(AOwner);
  try
    Helper.FDialog := Dlg;
    Helper.FTargetFile := '';

    Dlg.Caption := ATitle;
    Dlg.BorderStyle := bsDialog;
    Dlg.Position := poScreenCenter;
    Dlg.ClientWidth := DLG_W;
    Dlg.Color := CLR_BG;
    Dlg.Font.Name := 'Segoe UI';
    Dlg.Font.Size := 9;
    Dlg.KeyPreview := True;
    Dlg.OnKeyDown := Helper.OnDlgKeyDown;
    if not Application.Icon.Empty then
      Dlg.Icon.Assign(Application.Icon);

    // Cabeçalho colorido
    Hdr := TPanel.Create(Dlg);
    Hdr.Parent := Dlg;
    Hdr.Left := 0; Hdr.Top := 0; Hdr.Width := DLG_W; Hdr.Height := 70;
    Hdr.BevelOuter := bvNone;
    Hdr.ParentBackground := False;
    Hdr.Color := AccentColor;

    BadgeBg := TPanel.Create(Hdr);
    BadgeBg.Parent := Hdr;
    BadgeBg.Left := 20; BadgeBg.Top := 15; BadgeBg.Width := 40; BadgeBg.Height := 40;
    BadgeBg.BevelOuter := bvNone;
    BadgeBg.ParentBackground := False;
    BadgeBg.Color := AccentColor;

    BadgeCircle := TShape.Create(BadgeBg);
    BadgeCircle.Parent := BadgeBg;
    BadgeCircle.Shape := stCircle;
    BadgeCircle.Left := 0; BadgeCircle.Top := 0; BadgeCircle.Width := 40; BadgeCircle.Height := 40;
    BadgeCircle.Brush.Color := clWhite;
    BadgeCircle.Pen.Color := clWhite;

    BadgeGlyph := MakeLabel(BadgeBg, 0, 0, 40, 40, Glyph, 15, True, AccentColor);
    BadgeGlyph.Alignment := taCenter;
    BadgeGlyph.Transparent := True;

    LblTitle := MakeLabel(Hdr, 74, 13, DLG_W - 94, 24, ATitle, 13, True, clWhite);
    LblTitle.Transparent := True;

    LblSub := MakeLabel(Hdr, 74, 37, DLG_W - 94, 18, ASubtitle, 9, False, $00F5F5F5);
    LblSub.Transparent := True;

    // Monta blocos estruturados do corpo
    Y := 86;
    FilePath := '';
    OtherLines := '';
    Lines := ABody.Replace(#13#10, #10).Split([#10]);

    for I := 0 to High(Lines) do
    begin
      Line := Trim(Lines[I]);
      if Line = '' then
        Continue;

      // Ignora primeira linha redundante se for igual ao título
      if (I = 0) and (Pos('concluído', LowerCase(Line)) > 0) and (AKind = sdkSuccess) then
        Continue;

      if Line.StartsWith('Arquivo:', True) then
      begin
        FilePath := Trim(Copy(Line, Length('Arquivo:') + 1, MaxInt));
        Helper.FTargetFile := FilePath;

        RowCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_LEFT, Y, BODY_W, 56, True);
        RowCard.AccentColor := CLR_BRAND;
        LblKey := MakeLabel(RowCard, 16, 8, BODY_W - 32, 16, 'ARQUIVO GERADO', 7, True, CLR_MUTED);
        LblKey.Transparent := True;

        EdtPath := TEdit.Create(RowCard);
        EdtPath.Parent := RowCard;
        EdtPath.Left := 16; EdtPath.Top := 26; EdtPath.Width := BODY_W - 32; EdtPath.Height := 22;
        EdtPath.BorderStyle := bsNone;
        EdtPath.Color := clWhite;
        EdtPath.ReadOnly := True;
        EdtPath.Font.Name := 'Consolas';
        EdtPath.Font.Size := 8;
        EdtPath.Font.Color := CLR_TEXT;
        EdtPath.Text := FilePath;
        EdtPath.Hint := FilePath;
        EdtPath.ShowHint := True;
        Inc(Y, 66);
      end
      else if Line.StartsWith('Pastas:', True) then
      begin
        CleanLine := Trim(Copy(Line, Length('Pastas:') + 1, MaxInt));
        RowCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_LEFT, Y, BODY_W, 54, False);
        MakeLabel(RowCard, 14, 7, BODY_W - 28, 16, 'CONTEÚDO DO BACKUP', 7, True, CLR_MUTED).Transparent := True;
        LblRow := MakeLabel(RowCard, 14, 24, BODY_W - 28, 24, CleanLine, 8, False, CLR_TEXT);
        LblRow.WordWrap := True;
        LblRow.Transparent := True;
        Inc(Y, 64);
      end
      else if Line.StartsWith('[+]') then
      begin
        CleanLine := Trim(Copy(Line, 4, MaxInt));
        RowCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_LEFT, Y, BODY_W, 44, True);
        RowCard.Color := CLR_GREEN_BG;
        RowCard.AccentColor := CLR_GREEN;
        AccentBar := TPanel.Create(RowCard);
        AccentBar.Parent := RowCard;
        AccentBar.Left := 12; AccentBar.Top := 11; AccentBar.Width := 22; AccentBar.Height := 22;
        AccentBar.BevelOuter := bvNone;
        AccentBar.ParentBackground := False;
        AccentBar.Color := CLR_GREEN;
        LblKey := MakeLabel(AccentBar, 0, 0, 22, 22, '✓', 9, True, clWhite);
        LblKey.Alignment := taCenter;
        LblKey.Transparent := True;

        LblRow := MakeLabel(RowCard, 42, 6, BODY_W - 56, 32, CleanLine, 9, True, $00265B1C);
        LblRow.WordWrap := True;
        LblRow.Transparent := True;
        Inc(Y, 54);
      end
      else if Line.StartsWith('[-]') then
      begin
        CleanLine := Trim(Copy(Line, 4, MaxInt));
        RowCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_LEFT, Y, BODY_W, 50, True);
        RowCard.Color := CLR_AMBER_BG;
        RowCard.AccentColor := CLR_AMBER;
        AccentBar := TPanel.Create(RowCard);
        AccentBar.Parent := RowCard;
        AccentBar.Left := 12; AccentBar.Top := 14; AccentBar.Width := 22; AccentBar.Height := 22;
        AccentBar.BevelOuter := bvNone;
        AccentBar.ParentBackground := False;
        AccentBar.Color := CLR_AMBER;
        LblKey := MakeLabel(AccentBar, 0, 0, 22, 22, '!', 9, True, clWhite);
        LblKey.Alignment := taCenter;
        LblKey.Transparent := True;

        LblRow := MakeLabel(RowCard, 42, 6, BODY_W - 56, 38, CleanLine, 8, False, $00114E87);
        LblRow.WordWrap := True;
        LblRow.Transparent := True;
        Inc(Y, 60);
      end
      else
      begin
        if OtherLines <> '' then
          OtherLines := OtherLines + sLineBreak;
        OtherLines := OtherLines + Line;
      end;
    end;

    if OtherLines <> '' then
    begin
      if Length(OtherLines) > 220 then
      begin
        MemoErr := TMemo.Create(Dlg);
        MemoErr.Parent := Dlg;
        MemoErr.Left := BODY_LEFT; MemoErr.Top := Y; MemoErr.Width := BODY_W; MemoErr.Height := 128;
        MemoErr.ReadOnly := True;
        MemoErr.ScrollBars := ssVertical;
        MemoErr.Color := clWhite;
        MemoErr.Font.Name := 'Consolas';
        MemoErr.Font.Size := 8;
        MemoErr.Font.Color := CLR_TEXT;
        MemoErr.Text := OtherLines;
        Inc(Y, 138);
      end
      else
      begin
        if Length(OtherLines) > 100 then
          RowH := 76
        else
          RowH := 56;
        RowCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_LEFT, Y, BODY_W, RowH, True);
        RowCard.Color := SoftBg;
        RowCard.AccentColor := AccentColor;
        LblRow := MakeLabel(RowCard, 16, 8, BODY_W - 32, RowH - 16, OtherLines, 9, False, CLR_TEXT);
        LblRow.WordWrap := True;
        LblRow.Transparent := True;
        Inc(Y, RowH + 10);
      end;
    end;

    Inc(Y, 4);

    // Rodapé com botões
    Footer := TPanel.Create(Dlg);
    Footer.Parent := Dlg;
    Footer.Left := 0; Footer.Top := Y; Footer.Width := DLG_W; Footer.Height := 58;
    Footer.BevelOuter := bvNone;
    Footer.ParentBackground := False;
    Footer.Color := clWhite;

    TopLine := TPanel.Create(Footer);
    TopLine.Parent := Footer;
    TopLine.Left := 0; TopLine.Top := 0; TopLine.Width := DLG_W; TopLine.Height := 1;
    TopLine.BevelOuter := bvNone;
    TopLine.ParentBackground := False;
    TopLine.Color := CLR_BORDER;

    if Helper.FTargetFile <> '' then
    begin
      BtnFolder := TUiButton.CreateStyled(
        Dlg, Footer, 20, 12, 138, 34,
        'Abrir Pasta',
        CLR_NEUTRAL_BG, CLR_NEUTRAL_HOV, CLR_TEXT, CLR_BORDER
      );
      BtnFolder.OnClick := Helper.OnOpenFolderClick;
    end;

    BtnOk := TUiButton.CreateStyled(
      Dlg, Footer, DLG_W - 140, 12, 120, 34,
      'OK',
      AccentColor, AccentHover, clWhite, clNone
    );
    BtnOk.OnClick := Helper.OnOkClick;

    Dlg.ClientHeight := Y + 58;
    Dlg.ShowModal;
  finally
    Dlg.Free;
    Helper.Free;
  end;
end;

class function TStyledDialogHelper.ConfirmUpdate(
  AOwner: TComponent;
  const ACurrentVer, ALatestVer, ANotes: string
): Boolean;
const
  DLG_W = 540;
  BODY_L = 22;
  BODY_W = DLG_W - 44;
  CLR_GREEN_BG = $00ECF7EE;
  CLR_GREEN_BD = $00CBE6CE;
var
  Helper: TStyledDialogHelper;
  Dlg: TForm;
  Hdr, AccentLine, BadgeBg, Footer, TopLine, InfoIconBg: TPanel;
  BadgeCircle: TShape;
  BadgeGlyph, LblArrow, LblNotes, LblInfo, LblSec: TLabel;
  VerCurCard, VerNewCard, NotesCard, InfoCard: TCardPanel;
  MemoNotes: TMemo;
  BtnLater, BtnUpdate: TUiButton;
  Y, NotesH: Integer;
  NotesClean: string;
begin
  Result := False;
  Helper := TStyledDialogHelper.Create;
  Dlg := TForm.CreateNew(AOwner);
  try
    Helper.FDialog := Dlg;
    Dlg.Caption := 'Atualização Disponível — AutoBackup';
    Dlg.BorderStyle := bsDialog;
    Dlg.Position := poScreenCenter;
    Dlg.ClientWidth := DLG_W;
    Dlg.Color := CLR_BG;
    Dlg.Font.Name := 'Segoe UI';
    Dlg.Font.Size := 9;
    Dlg.KeyPreview := True;
    Dlg.OnKeyDown := Helper.OnDlgKeyDown;
    if not Application.Icon.Empty then
      Dlg.Icon.Assign(Application.Icon);

    // Cabeçalho azul-marinho com faixa de destaque
    Hdr := TPanel.Create(Dlg);
    Hdr.Parent := Dlg;
    Hdr.Left := 0; Hdr.Top := 0; Hdr.Width := DLG_W; Hdr.Height := 78;
    Hdr.BevelOuter := bvNone;
    Hdr.ParentBackground := False;
    Hdr.Color := CLR_BRAND_DARK;

    AccentLine := TPanel.Create(Hdr);
    AccentLine.Parent := Hdr;
    AccentLine.Left := 0; AccentLine.Top := 75; AccentLine.Width := DLG_W; AccentLine.Height := 3;
    AccentLine.BevelOuter := bvNone;
    AccentLine.ParentBackground := False;
    AccentLine.Color := CLR_BRAND;

    BadgeBg := TPanel.Create(Hdr);
    BadgeBg.Parent := Hdr;
    BadgeBg.Left := 22; BadgeBg.Top := 17; BadgeBg.Width := 42; BadgeBg.Height := 42;
    BadgeBg.BevelOuter := bvNone;
    BadgeBg.ParentBackground := False;
    BadgeBg.Color := CLR_BRAND_DARK;

    BadgeCircle := TShape.Create(BadgeBg);
    BadgeCircle.Parent := BadgeBg;
    BadgeCircle.Shape := stCircle;
    BadgeCircle.Left := 0; BadgeCircle.Top := 0; BadgeCircle.Width := 42; BadgeCircle.Height := 42;
    BadgeCircle.Brush.Color := clWhite;
    BadgeCircle.Pen.Color := clWhite;

    BadgeGlyph := MakeLabel(BadgeBg, 0, 0, 42, 42, '↑', 17, True, CLR_BRAND);
    BadgeGlyph.Alignment := taCenter;
    BadgeGlyph.Transparent := True;

    MakeLabel(Hdr, 78, 15, DLG_W - 100, 26, 'Atualização Disponível', 14, True, clWhite).Transparent := True;
    MakeLabel(Hdr, 78, 41, DLG_W - 100, 18, 'AutoBackup SyndPonto  •  Download seguro e verificado', 9, False, $00E3D7CB).Transparent := True;

    Y := 96;

    // Dois cards lado a lado: Versão Atual  →  Nova Versão
    VerCurCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_L, Y, 214, 66, False);
    MakeLabel(VerCurCard, 16, 10, 182, 16, 'VERSÃO ATUAL', 7, True, CLR_MUTED).Transparent := True;
    MakeLabel(VerCurCard, 16, 28, 182, 26, 'v' + ACurrentVer, 14, True, CLR_MUTED).Transparent := True;

    LblArrow := MakeLabel(Dlg, BODY_L + 214, Y + 18, BODY_W - 428, 30, '→', 16, True, CLR_BRAND);
    LblArrow.Alignment := taCenter;
    LblArrow.Transparent := True;

    VerNewCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_L + BODY_W - 214, Y, 214, 66, True);
    VerNewCard.Color := CLR_GREEN_BG;
    VerNewCard.AccentColor := CLR_GREEN;
    MakeLabel(VerNewCard, 20, 10, 178, 16, 'NOVA VERSÃO', 7, True, CLR_GREEN).Transparent := True;
    MakeLabel(VerNewCard, 20, 28, 178, 26, 'v' + ALatestVer, 14, True, CLR_GREEN).Transparent := True;

    Inc(Y, 80);

    // Card de novidades
    NotesClean := Trim(ANotes);
    if NotesClean <> '' then
    begin
      if Length(NotesClean) > 200 then
      begin
        NotesCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_L, Y, BODY_W, 130, False);
        MakeLabel(NotesCard, 18, 10, BODY_W - 36, 16, 'O QUE MUDOU', 7, True, CLR_MUTED).Transparent := True;
        MemoNotes := TMemo.Create(NotesCard);
        MemoNotes.Parent := NotesCard;
        MemoNotes.Left := 16; MemoNotes.Top := 30; MemoNotes.Width := BODY_W - 32; MemoNotes.Height := 88;
        MemoNotes.BorderStyle := bsNone;
        MemoNotes.ReadOnly := True;
        MemoNotes.ScrollBars := ssVertical;
        MemoNotes.Color := clWhite;
        MemoNotes.Font.Name := 'Segoe UI';
        MemoNotes.Font.Size := 9;
        MemoNotes.Font.Color := CLR_TEXT;
        MemoNotes.Text := NotesClean;
        Inc(Y, 144);
      end
      else
      begin
        if Length(NotesClean) > 85 then
          NotesH := 86
        else
          NotesH := 64;
        NotesCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_L, Y, BODY_W, NotesH, False);
        MakeLabel(NotesCard, 18, 10, BODY_W - 36, 16, 'O QUE MUDOU', 7, True, CLR_MUTED).Transparent := True;
        LblNotes := MakeLabel(NotesCard, 18, 30, BODY_W - 36, NotesH - 40, NotesClean, 9, False, CLR_TEXT);
        LblNotes.WordWrap := True;
        LblNotes.Transparent := True;
        Inc(Y, NotesH + 14);
      end;
    end;

    // Aviso suave em azul claro
    InfoCard := TCardPanel.CreateCard(Dlg, Dlg, BODY_L, Y, BODY_W, 48, True);
    InfoCard.Color := CLR_BRAND_SOFT;
    InfoCard.AccentColor := CLR_BRAND;

    InfoIconBg := TPanel.Create(InfoCard);
    InfoIconBg.Parent := InfoCard;
    InfoIconBg.Left := 14; InfoIconBg.Top := 13; InfoIconBg.Width := 22; InfoIconBg.Height := 22;
    InfoIconBg.BevelOuter := bvNone;
    InfoIconBg.ParentBackground := False;
    InfoIconBg.Color := CLR_BRAND;
    MakeLabel(InfoIconBg, 0, 0, 22, 22, 'i', 9, True, clWhite).Alignment := taCenter;

    LblInfo := MakeLabel(
      InfoCard, 44, 6, BODY_W - 58, 36,
      'O aplicativo será fechado rapidamente e o serviço de backup será reiniciado automaticamente após a troca do executável.',
      8, False, CLR_BRAND_DARK
    );
    LblInfo.WordWrap := True;
    LblInfo.Transparent := True;
    Inc(Y, 62);

    // Rodapé
    Footer := TPanel.Create(Dlg);
    Footer.Parent := Dlg;
    Footer.Left := 0; Footer.Top := Y; Footer.Width := DLG_W; Footer.Height := 62;
    Footer.BevelOuter := bvNone;
    Footer.ParentBackground := False;
    Footer.Color := clWhite;

    TopLine := TPanel.Create(Footer);
    TopLine.Parent := Footer;
    TopLine.Left := 0; TopLine.Top := 0; TopLine.Width := DLG_W; TopLine.Height := 1;
    TopLine.BevelOuter := bvNone;
    TopLine.ParentBackground := False;
    TopLine.Color := CLR_BORDER;

    LblSec := MakeLabel(Footer, 22, 21, 200, 20, '✓ Verificação SHA-256 ativa', 8, True, CLR_GREEN);
    LblSec.Transparent := True;

    BtnLater := TUiButton.CreateStyled(
      Dlg, Footer, DLG_W - 294, 14, 126, 34,
      'Agora não',
      CLR_NEUTRAL_BG, CLR_NEUTRAL_HOV, CLR_TEXT, CLR_BORDER
    );
    BtnLater.OnClick := Helper.OnCancelClick;

    BtnUpdate := TUiButton.CreateStyled(
      Dlg, Footer, DLG_W - 156, 14, 134, 34,
      'Atualizar Agora',
      CLR_GREEN, CLR_GREEN_HOVER, clWhite, clNone
    );
    BtnUpdate.OnClick := Helper.OnOkClick;

    Dlg.ClientHeight := Y + 62;
    Result := (Dlg.ShowModal = mrOk);
  finally
    Dlg.Free;
    Helper.Free;
  end;
end;

function FormatBytesHuman(ABytes: Int64): string;
begin
  if ABytes >= Int64(1024) * 1024 * 1024 then
    Result := FormatFloat('0.00', ABytes / (1024.0 * 1024.0 * 1024.0)) + ' GB'
  else if ABytes >= 1024 * 1024 then
    Result := FormatFloat('0.00', ABytes / (1024.0 * 1024.0)) + ' MB'
  else if ABytes >= 1024 then
    Result := FormatFloat('0.0', ABytes / 1024.0) + ' KB'
  else
    Result := IntToStr(ABytes) + ' B';
end;

class procedure TStyledDialogHelper.ShowRestoreDetails(
  AOwner: TComponent;
  const AReport: TRestoreReport
);
const
  DLG_W = 720;
  BODY_L = 20;
  BODY_W = DLG_W - 40;
var
  Helper: TStyledDialogHelper;
  Dlg: TForm;
  Hdr, BadgeBg, Footer, TopLine: TPanel;
  BadgeCircle: TShape;
  BadgeGlyph, LblFolders: TLabel;
  CardDb, CardFiles, CardFolders, CardSize, CardSrc: TCardPanel;
  Lv: TListView;
  Col: TListColumn;
  LI: TListItem;
  Folders: TStringList;
  FoldersSummary: string;
  I: Integer;
  BtnOpen, BtnClose: TUiButton;
begin
  Helper := TStyledDialogHelper.Create;
  Dlg := TForm.CreateNew(AOwner);
  Folders := TStringList.Create;
  try
    Folders.Sorted := True;
    Folders.Duplicates := dupIgnore;
    Folders.CaseSensitive := False;
    for I := 0 to High(AReport.Items) do
      if Trim(AReport.Items[I].FolderGroup) <> '' then
        Folders.Add(AReport.Items[I].FolderGroup);

    FoldersSummary := '';
    for I := 0 to Folders.Count - 1 do
    begin
      if FoldersSummary <> '' then
        FoldersSummary := FoldersSummary + ', ';
      FoldersSummary := FoldersSummary + Folders[I];
    end;
    if FoldersSummary = '' then
      FoldersSummary := 'Nenhuma pasta';

    Helper.FDialog := Dlg;
    Helper.FTargetFile := TPath.Combine(AReport.TargetRoot, 'BD');

    Dlg.Caption := 'Detalhamento da Restauração — AutoBackup';
    Dlg.BorderStyle := bsDialog;
    Dlg.Position := poScreenCenter;
    Dlg.ClientWidth := DLG_W;
    Dlg.ClientHeight := 536;
    Dlg.Color := CLR_BG;
    Dlg.Font.Name := 'Segoe UI';
    Dlg.Font.Size := 9;
    Dlg.KeyPreview := True;
    Dlg.OnKeyDown := Helper.OnDlgKeyDown;
    if not Application.Icon.Empty then
      Dlg.Icon.Assign(Application.Icon);

    Hdr := TPanel.Create(Dlg);
    Hdr.Parent := Dlg;
    Hdr.Left := 0; Hdr.Top := 0; Hdr.Width := DLG_W; Hdr.Height := 70;
    Hdr.BevelOuter := bvNone;
    Hdr.ParentBackground := False;
    Hdr.Color := CLR_GREEN;

    BadgeBg := TPanel.Create(Hdr);
    BadgeBg.Parent := Hdr;
    BadgeBg.Left := 20; BadgeBg.Top := 15; BadgeBg.Width := 40; BadgeBg.Height := 40;
    BadgeBg.BevelOuter := bvNone;
    BadgeBg.ParentBackground := False;
    BadgeBg.Color := CLR_GREEN;

    BadgeCircle := TShape.Create(BadgeBg);
    BadgeCircle.Parent := BadgeBg;
    BadgeCircle.Shape := stCircle;
    BadgeCircle.Left := 0; BadgeCircle.Top := 0; BadgeCircle.Width := 40; BadgeCircle.Height := 40;
    BadgeCircle.Brush.Color := clWhite;
    BadgeCircle.Pen.Color := clWhite;

    BadgeGlyph := MakeLabel(BadgeBg, 0, 0, 40, 40, '✓', 15, True, CLR_GREEN);
    BadgeGlyph.Alignment := taCenter;
    BadgeGlyph.Transparent := True;

    MakeLabel(Hdr, 74, 13, DLG_W - 94, 24, 'Restauração Concluída — Detalhamento', 13, True, clWhite).Transparent := True;
    MakeLabel(Hdr, 74, 37, DLG_W - 94, 18, 'Destino: ' + AReport.TargetRoot, 9, False, $00F2FAF2).Transparent := True;

    // 4 cards de resumo
    CardDb := TCardPanel.CreateCard(Dlg, Dlg, BODY_L, 84, 160, 58, True);
    CardDb.AccentColor := CLR_BRAND;
    MakeLabel(CardDb, 16, 8, 132, 16, 'BANCOS (.FDB)', 7, True, CLR_MUTED).Transparent := True;
    MakeLabel(CardDb, 16, 26, 132, 24, IntToStr(AReport.RestoredDbs), 14, True, CLR_BRAND).Transparent := True;

    CardFiles := TCardPanel.CreateCard(Dlg, Dlg, BODY_L + 172, 84, 160, 58, False);
    MakeLabel(CardFiles, 14, 8, 132, 16, 'ARQUIVOS', 7, True, CLR_MUTED).Transparent := True;
    MakeLabel(CardFiles, 14, 26, 132, 24, IntToStr(AReport.RestoredFiles), 14, True, CLR_TEXT).Transparent := True;

    CardFolders := TCardPanel.CreateCard(Dlg, Dlg, BODY_L + 344, 84, 160, 58, False);
    MakeLabel(CardFolders, 14, 8, 132, 16, 'PASTAS', 7, True, CLR_MUTED).Transparent := True;
    MakeLabel(CardFolders, 14, 26, 132, 24, IntToStr(Folders.Count), 14, True, CLR_TEXT).Transparent := True;

    CardSize := TCardPanel.CreateCard(Dlg, Dlg, BODY_L + 516, 84, 164, 58, True);
    CardSize.AccentColor := CLR_GREEN;
    MakeLabel(CardSize, 16, 8, 134, 16, 'TAMANHO TOTAL', 7, True, CLR_MUTED).Transparent := True;
    MakeLabel(CardSize, 16, 26, 134, 24, FormatBytesHuman(AReport.TotalBytes), 12, True, CLR_GREEN).Transparent := True;

    // Origem e pastas restauradas
    CardSrc := TCardPanel.CreateCard(Dlg, Dlg, BODY_L, 152, BODY_W, 50, False);
    MakeLabel(CardSrc, 14, 6, BODY_W - 28, 16, 'PASTAS RESTAURADAS', 7, True, CLR_MUTED).Transparent := True;
    LblFolders := MakeLabel(CardSrc, 14, 22, BODY_W - 28, 22, FoldersSummary, 9, True, CLR_BRAND);
    LblFolders.Hint := 'Origem: ' + AReport.SourceFile;
    LblFolders.ShowHint := True;
    LblFolders.Transparent := True;

    MakeLabel(Dlg, BODY_L, 210, BODY_W, 18, 'CONTEÚDO RESTAURADO (PASTAS E ARQUIVOS):', 8, True, CLR_MUTED);

    Lv := TListView.Create(Dlg);
    Lv.Parent := Dlg;
    Lv.Left := BODY_L;
    Lv.Top := 230;
    Lv.Width := BODY_W;
    Lv.Height := 236;
    Lv.ViewStyle := vsReport;
    Lv.ReadOnly := True;
    Lv.RowSelect := True;
    Lv.GridLines := True;
    Lv.Font.Name := 'Segoe UI';
    Lv.Font.Size := 8;

    Col := Lv.Columns.Add; Col.Caption := 'Pasta'; Col.Width := 130;
    Col := Lv.Columns.Add; Col.Caption := 'Arquivo / Conteúdo'; Col.Width := 342;
    Col := Lv.Columns.Add; Col.Caption := 'Tipo'; Col.Width := 108;
    Col := Lv.Columns.Add; Col.Caption := 'Tamanho'; Col.Width := 80; Col.Alignment := taRightJustify;

    Lv.Items.BeginUpdate;
    try
      for I := 0 to High(AReport.Items) do
      begin
        LI := Lv.Items.Add;
        LI.Caption := AReport.Items[I].FolderGroup;
        LI.SubItems.Add(AReport.Items[I].RelPath);
        if AReport.Items[I].IsDatabase then
          LI.SubItems.Add('Banco Firebird')
        else
          LI.SubItems.Add('Arquivo');
        LI.SubItems.Add(FormatBytesHuman(AReport.Items[I].SizeBytes));
      end;
    finally
      Lv.Items.EndUpdate;
    end;

    Footer := TPanel.Create(Dlg);
    Footer.Parent := Dlg;
    Footer.Left := 0; Footer.Top := 478; Footer.Width := DLG_W; Footer.Height := 58;
    Footer.BevelOuter := bvNone;
    Footer.ParentBackground := False;
    Footer.Color := clWhite;

    TopLine := TPanel.Create(Footer);
    TopLine.Parent := Footer;
    TopLine.Left := 0; TopLine.Top := 0; TopLine.Width := DLG_W; TopLine.Height := 1;
    TopLine.BevelOuter := bvNone;
    TopLine.ParentBackground := False;
    TopLine.Color := CLR_BORDER;

    BtnOpen := TUiButton.CreateStyled(
      Dlg, Footer, 20, 12, 160, 34,
      'Abrir Pasta Destino',
      CLR_NEUTRAL_BG, CLR_NEUTRAL_HOV, CLR_TEXT, CLR_BORDER
    );
    BtnOpen.OnClick := Helper.OnOpenFolderClick;

    BtnClose := TUiButton.CreateStyled(
      Dlg, Footer, DLG_W - 140, 12, 120, 34,
      'Fechar',
      CLR_GREEN, CLR_GREEN_HOVER, clWhite, clNone
    );
    BtnClose.OnClick := Helper.OnOkClick;

    Dlg.ShowModal;
  finally
    Folders.Free;
    Dlg.Free;
    Helper.Free;
  end;
end;

function PromptCredentials(AOwner: TComponent; out AUser, APass: string): Boolean;
var
  Dlg: TForm;
  EdtUser, EdtPass: TEdit;
  BtnOk, BtnCancel: TButton;
  Lbl: TLabel;
begin
  Result := False;
  AUser := '';
  APass := '';

  Dlg := TForm.CreateNew(AOwner);
  try
    Dlg.Caption := 'Credenciais do Banco';
    Dlg.BorderStyle := bsDialog;
    Dlg.Position := poScreenCenter;
    Dlg.ClientWidth := 380;
    Dlg.ClientHeight := 196;
    Dlg.Color := CLR_BG;
    Dlg.Font.Name := 'Segoe UI';
    Dlg.Font.Size := 9;

    Lbl := MakeLabel(Dlg, 20, 14, 340, 32, 'Informe o usuário e a senha do banco de dados:', 9, False, CLR_MUTED);
    Lbl.WordWrap := True;

    MakeLabel(Dlg, 20, 56, 70, 22, 'Usuário:', 9, True, CLR_TEXT);
    EdtUser := TEdit.Create(Dlg);
    EdtUser.Parent := Dlg;
    EdtUser.Left := 96; EdtUser.Top := 54; EdtUser.Width := 264; EdtUser.Height := 25;
    EdtUser.Text := 'SYSDBA';

    MakeLabel(Dlg, 20, 92, 70, 22, 'Senha:', 9, True, CLR_TEXT);
    EdtPass := TEdit.Create(Dlg);
    EdtPass.Parent := Dlg;
    EdtPass.Left := 96; EdtPass.Top := 90; EdtPass.Width := 264; EdtPass.Height := 25;
    EdtPass.PasswordChar := '*';

    BtnOk := TButton.Create(Dlg);
    BtnOk.Parent := Dlg;
    BtnOk.Left := 148; BtnOk.Top := 140; BtnOk.Width := 102; BtnOk.Height := 32;
    BtnOk.Caption := 'Salvar';
    BtnOk.Default := True;
    BtnOk.ModalResult := mrOk;

    BtnCancel := TButton.Create(Dlg);
    BtnCancel.Parent := Dlg;
    BtnCancel.Left := 258; BtnCancel.Top := 140; BtnCancel.Width := 102; BtnCancel.Height := 32;
    BtnCancel.Caption := 'Cancelar';
    BtnCancel.Cancel := True;
    BtnCancel.ModalResult := mrCancel;

    Dlg.ActiveControl := EdtPass;
    if Dlg.ShowModal = mrOk then
    begin
      AUser := Trim(EdtUser.Text);
      APass := EdtPass.Text;
      Result := (AUser <> '') and (APass <> '');
    end;
  finally
    Dlg.Free;
  end;
end;

{ TMainForm }

constructor TMainForm.Create(AOwner: TComponent);
var
  Migrated: Boolean;
begin
  inherited CreateNew(AOwner);
  FBusy := False;
  FUpdateCheckedOnce := False;
  FActivePageIdx := 0;

  FCfg := LoadAppConfig(Migrated);

  Caption := 'AutoBackup v' + APP_VERSION + ' (32 bits) — By: ' + APP_AUTHOR;
  BorderStyle := bsSingle;
  BorderIcons := [biSystemMenu, biMinimize];
  Position := poScreenCenter;
  ClientWidth := 820;
  ClientHeight := 624;
  Color := CLR_BG;
  DoubleBuffered := True;
  Font.Name := 'Segoe UI';
  Font.Size := 9;
  Font.Color := CLR_TEXT;
  KeyPreview := True;
  OnKeyDown := OnFormKeyDown;
  OnShow := OnFormShow;
  if not Application.Icon.Empty then
    Icon.Assign(Application.Icon);

  BuildUi;
  PopulateFromConfig;
  SwitchPage(0);
  CheckServiceStatus;
end;

procedure TMainForm.CreateParams(var Params: TCreateParams);
begin
  inherited CreateParams(Params);
  Params.ExStyle := (Params.ExStyle or WS_EX_APPWINDOW) and (not WS_EX_TOOLWINDOW);
  Params.WndParent := 0;
end;

procedure TMainForm.OnFormShow(Sender: TObject);
begin
  ShowWindow(Handle, SW_SHOWNORMAL);
  BringToFront;
  SetForegroundWindow(Handle);

  if not FUpdateCheckedOnce then
  begin
    FUpdateCheckedOnce := True;
    StartUpdateCheck(True);
  end;
end;

constructor TMainForm.CreateMain;
begin
  Create(nil);
end;

procedure TMainForm.OnFormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_F5 then
  begin
    Key := 0;
    OnRefreshClick(Self);
  end
  else if Key = VK_F3 then
  begin
    Key := 0;
    if FBtnStartService.Enabled then
      OnStartService(Self);
  end
  else if Key = VK_ESCAPE then
  begin
    Key := 0;
    Close;
  end
  else if Key = VK_RETURN then
  begin
    if not (ActiveControl is TButton) then
    begin
      Key := 0;
      SelectNext(ActiveControl, True, True);
    end;
  end;
end;

procedure TMainForm.BuildUi;
var
  I: Integer;
begin
  BuildHeader;
  BuildNavBar;

  for I := 0 to 2 do
  begin
    FPages[I] := TPanel.Create(Self);
    FPages[I].Parent := Self;
    FPages[I].Left := 0;
    FPages[I].Top := 106;
    FPages[I].Width := ClientWidth;
    FPages[I].Height := ClientHeight - 106 - 38;
    FPages[I].BevelOuter := bvNone;
    FPages[I].ParentBackground := False;
    FPages[I].Color := CLR_BG;
    FPages[I].Visible := (I = 0);
  end;

  BuildBackupTab;
  BuildRestoreTab;
  BuildSmtpTab;
  BuildStatusBar;
end;

procedure TMainForm.BuildHeader;
var
  Hdr, Accent: TPanel;
  ImgIcon: TImage;
  LblTitle, LblSub, LblBadge: TLabel;
begin
  Hdr := TPanel.Create(Self);
  Hdr.Parent := Self;
  Hdr.Left := 0; Hdr.Top := 0; Hdr.Width := ClientWidth; Hdr.Height := 62;
  Hdr.BevelOuter := bvNone;
  Hdr.ParentBackground := False;
  Hdr.Color := CLR_BRAND_DARK;

  Accent := TPanel.Create(Hdr);
  Accent.Parent := Hdr;
  Accent.Left := 0; Accent.Top := 59; Accent.Width := ClientWidth; Accent.Height := 3;
  Accent.BevelOuter := bvNone;
  Accent.ParentBackground := False;
  Accent.Color := CLR_BRAND;

  if not Application.Icon.Empty then
  begin
    ImgIcon := TImage.Create(Hdr);
    ImgIcon.Parent := Hdr;
    ImgIcon.Left := 20; ImgIcon.Top := 13; ImgIcon.Width := 34; ImgIcon.Height := 34;
    ImgIcon.Stretch := True;
    ImgIcon.Picture.Icon.Assign(Application.Icon);
  end;

  LblTitle := MakeLabel(Hdr, 64, 9, 460, 26, 'AutoBackup', 15, True, clWhite);
  LblTitle.Font.Name := 'Segoe UI Semibold';

  LblSub := MakeLabel(Hdr, 64, 34, 520, 18, 'Backup e Restauração Automática  •  SyndPonto', 9, False, $00E3D7CB);
  LblSub.Transparent := True;

  FBtnCheckUpdate := TUiButton.CreateStyled(
    Self, Hdr, ClientWidth - 294, 18, 132, 26,
    'Verificar atualização',
    $007D4B1D, CLR_BRAND, clWhite, $00A5703C
  );
  FBtnCheckUpdate.Font.Size := 8;
  FBtnCheckUpdate.OnClick := OnCheckUpdateClick;

  LblBadge := MakeLabel(Hdr, ClientWidth - 154, 20, 134, 22, 'v' + APP_VERSION + '  •  32 bits', 8, True, $00F3E8DC);
  LblBadge.Alignment := taCenter;
  LblBadge.Transparent := False;
  LblBadge.Color := CLR_BRAND;
end;

procedure TMainForm.BuildNavBar;
var
  Nav, Line: TPanel;
begin
  Nav := TPanel.Create(Self);
  Nav.Parent := Self;
  Nav.Left := 0; Nav.Top := 62; Nav.Width := ClientWidth; Nav.Height := 44;
  Nav.BevelOuter := bvNone;
  Nav.ParentBackground := False;
  Nav.Color := clWhite;

  Line := TPanel.Create(Nav);
  Line.Parent := Nav;
  Line.Left := 0; Line.Top := 43; Line.Width := ClientWidth; Line.Height := 1;
  Line.BevelOuter := bvNone;
  Line.ParentBackground := False;
  Line.Color := CLR_BORDER;

  FTabButtons[0] := TUiButton.CreateTab(Self, Nav, 18, 150, 'Backup e Serviço', 0);
  FTabButtons[0].OnClick := OnTabClick;

  FTabButtons[1] := TUiButton.CreateTab(Self, Nav, 172, 150, 'Restauração', 1);
  FTabButtons[1].OnClick := OnTabClick;

  FTabButtons[2] := TUiButton.CreateTab(Self, Nav, 326, 150, 'E-mail (SMTP)', 2);
  FTabButtons[2].OnClick := OnTabClick;
end;

procedure TMainForm.BuildStatusBar;
var
  Bar, TopLine: TPanel;
  LblHint: TLabel;
begin
  Bar := TPanel.Create(Self);
  Bar.Parent := Self;
  Bar.Left := 0; Bar.Top := ClientHeight - 38; Bar.Width := ClientWidth; Bar.Height := 38;
  Bar.BevelOuter := bvNone;
  Bar.ParentBackground := False;
  Bar.Color := clWhite;

  TopLine := TPanel.Create(Bar);
  TopLine.Parent := Bar;
  TopLine.Left := 0; TopLine.Top := 0; TopLine.Width := ClientWidth; TopLine.Height := 1;
  TopLine.BevelOuter := bvNone;
  TopLine.ParentBackground := False;
  TopLine.Color := CLR_BORDER;

  FStatusDot := CreateLed(Bar, 20, 13, 12);
  FLblStatus := MakeLabel(Bar, 38, 8, 370, 22, 'Inicializando...', 9, True, CLR_TEXT);

  LblHint := MakeLabel(
    Bar, 412, 8, ClientWidth - 432, 22,
    'By: ' + APP_AUTHOR + '  •  v' + APP_VERSION + '  •  F5 Atualizar  •  Esc Sair',
    8, False, CLR_MUTED
  );
  LblHint.Alignment := taRightJustify;
end;

procedure TMainForm.SwitchPage(AIndex: Integer);
var
  I: Integer;
begin
  FActivePageIdx := AIndex;
  for I := 0 to 2 do
  begin
    FPages[I].Visible := (I = AIndex);
    FTabButtons[I].ActiveTab := (I = AIndex);
  end;
end;

procedure TMainForm.OnTabClick(Sender: TObject);
begin
  SwitchPage(TComponent(Sender).Tag);
end;

procedure TMainForm.UpdateLastBackupLabel;
var
  St: TAutoState;
begin
  St := LoadAutoState;
  if Trim(St.DtHoraExecBackupAuto) <> '' then
    FLblLastBackup.Caption := 'Último backup: ' + St.DtHoraExecBackupAuto
  else if Trim(St.DataUltimoBkp) <> '' then
    FLblLastBackup.Caption := 'Último backup: ' + St.DataUltimoBkp
  else
    FLblLastBackup.Caption := 'Último backup: nenhum registrado';
end;

procedure TMainForm.BuildBackupTab;
var
  Pg: TPanel;
  CardCfg, CardDays, CardTimes, CardActions: TCardPanel;
  I, Col, Row: Integer;
begin
  Pg := FPages[0];

  // 1. Card principal do Serviço Windows de Backup (nome editável, padrão AutoBackupSyndPonto)
  FCardBkpSvc := TCardPanel.CreateCard(Self, Pg, 20, 16, ClientWidth - 40, 72, True);
  FLedBkpSvc := CreateLed(FCardBkpSvc, 20, 29, 14);
  MakeLabel(FCardBkpSvc, 42, 14, 156, 22, 'Serviço de Backup', 11, True, CLR_TEXT);
  FLblBkpSvcState := MakeLabel(FCardBkpSvc, 42, 38, 156, 18, 'Verificando...', 9, True, CLR_MUTED);

  MakeLabel(FCardBkpSvc, 206, 13, 180, 16, 'NOME DO SERVIÇO', 7, True, CLR_MUTED);
  FEdtServiceName := TEdit.Create(FCardBkpSvc);
  FEdtServiceName.Parent := FCardBkpSvc;
  FEdtServiceName.Left := 206; FEdtServiceName.Top := 31; FEdtServiceName.Width := 224; FEdtServiceName.Height := 25;
  FEdtServiceName.Text := DEFAULT_BACKUP_SERVICE_NAME;

  FBtnStartService := TUiButton.CreateStyled(Self, FCardBkpSvc, 444, 20, 114, 32, 'Iniciar (F3)', CLR_GREEN, CLR_GREEN_HOVER, clWhite, clNone);
  FBtnStartService.OnClick := OnStartService;

  FBtnStopService := TUiButton.CreateStyled(Self, FCardBkpSvc, 566, 20, 96, 32, 'Parar', CLR_AMBER, CLR_AMBER_HOVER, clWhite, clNone);
  FBtnStopService.OnClick := OnStopService;

  FBtnRemoveService := TUiButton.CreateStyled(Self, FCardBkpSvc, 670, 20, 94, 32, 'Remover', CLR_NEUTRAL_BG, $00EFEFFD, CLR_RED, CLR_BORDER);
  FBtnRemoveService.OnClick := OnRemoveService;

  // 2. Card de configurações de pasta/gbak (sem seleção Interna/Externa)
  CardCfg := TCardPanel.CreateCard(Self, Pg, 20, 96, ClientWidth - 40, 134, False);
  MakeLabel(CardCfg, 16, 12, 128, 20, 'Pastas do Backup:', 9, True, CLR_TEXT);
  FLblFoldersInfo := MakeLabel(CardCfg, 148, 12, 540, 20, GetBackupFoldersSummary(GetDefaultSystemDir), 8, False, CLR_BRAND);
  FLblFoldersInfo.ShowHint := True;

  FBtnAddFolder := TUiButton.CreateStyled(Self, CardCfg, 696, 9, 32, 24, '+', CLR_BRAND, CLR_BRAND_HOVER, clWhite, clNone);
  FBtnAddFolder.Hint := 'Adicionar pasta extra ao backup';
  FBtnAddFolder.ShowHint := True;
  FBtnAddFolder.OnClick := OnAddExtraFolder;

  FBtnRemoveFolder := TUiButton.CreateStyled(Self, CardCfg, 732, 9, 32, 24, '-', CLR_NEUTRAL_BG, $00EFEFFD, CLR_RED, CLR_BORDER);
  FBtnRemoveFolder.Hint := 'Remover última pasta extra';
  FBtnRemoveFolder.ShowHint := True;
  FBtnRemoveFolder.OnClick := OnRemoveExtraFolder;

  MakeLabel(CardCfg, 16, 42, 128, 22, 'Pasta de Destino:', 9, True, CLR_TEXT);
  FEdtDestPath := TEdit.Create(CardCfg);
  FEdtDestPath.Parent := CardCfg;
  FEdtDestPath.Left := 148; FEdtDestPath.Top := 40; FEdtDestPath.Width := 512; FEdtDestPath.Height := 25;
  FEdtDestPath.OnExit := OnDestExit;

  FBtnBrowseDest := TUiButton.CreateStyled(Self, CardCfg, 670, 38, 94, 28, 'Procurar...', CLR_NEUTRAL_BG, CLR_NEUTRAL_HOV, CLR_TEXT, CLR_BORDER);
  FBtnBrowseDest.OnClick := OnBrowseDest;

  MakeLabel(CardCfg, 16, 73, 128, 22, 'Volume:', 9, True, CLR_TEXT);
  FCmbVolume := TComboBox.Create(CardCfg);
  FCmbVolume.Parent := CardCfg;
  FCmbVolume.Left := 148; FCmbVolume.Top := 71; FCmbVolume.Width := 120;
  FCmbVolume.Style := csDropDownList;
  FCmbVolume.Items.Add('Único');
  FCmbVolume.Items.Add('20 MB');
  FCmbVolume.Items.Add('10 MB');
  FCmbVolume.Items.Add('5 MB');
  FCmbVolume.Items.Add('1 MB');

  MakeLabel(CardCfg, 304, 73, 86, 22, 'Atraso (seg):', 9, True, CLR_TEXT);
  FEdtInitDelay := TEdit.Create(CardCfg);
  FEdtInitDelay.Parent := CardCfg;
  FEdtInitDelay.Left := 394; FEdtInitDelay.Top := 71; FEdtInitDelay.Width := 90; FEdtInitDelay.Height := 25;

  MakeLabel(CardCfg, 524, 73, 134, 22, 'Manter backups (dias):', 9, True, CLR_TEXT);
  FEdtRetention := TEdit.Create(CardCfg);
  FEdtRetention.Parent := CardCfg;
  FEdtRetention.Left := 664; FEdtRetention.Top := 71; FEdtRetention.Width := 100; FEdtRetention.Height := 25;

  MakeLabel(CardCfg, 16, 104, 128, 22, 'Caminho gbak.exe:', 9, True, CLR_TEXT);
  FEdtGbakPath := TEdit.Create(CardCfg);
  FEdtGbakPath.Parent := CardCfg;
  FEdtGbakPath.Left := 148; FEdtGbakPath.Top := 102; FEdtGbakPath.Width := 512; FEdtGbakPath.Height := 25;

  FBtnBrowseGbak := TUiButton.CreateStyled(Self, CardCfg, 670, 100, 94, 28, 'Procurar...', CLR_NEUTRAL_BG, CLR_NEUTRAL_HOV, CLR_TEXT, CLR_BORDER);
  FBtnBrowseGbak.OnClick := OnBrowseGbak;

  // 3. Dias da semana
  CardDays := TCardPanel.CreateCard(Self, Pg, 20, 240, 204, 174, False);
  MakeLabel(CardDays, 16, 10, 172, 18, 'DIAS DA SEMANA', 8, True, CLR_MUTED);
  for I := 0 to 6 do
  begin
    FDayChecks[I] := TCheckBox.Create(CardDays);
    FDayChecks[I].Parent := CardDays;
    FDayChecks[I].Left := 18;
    FDayChecks[I].Top := 30 + (I * 20);
    FDayChecks[I].Width := 160;
    FDayChecks[I].Caption := DAY_NAMES[I];
  end;

  // 4. Horários
  CardTimes := TCardPanel.CreateCard(Self, Pg, 236, 240, ClientWidth - 256, 174, False);
  MakeLabel(CardTimes, 16, 10, 240, 18, 'HORÁRIOS DE EXECUÇÃO', 8, True, CLR_MUTED);
  for I := 0 to 23 do
  begin
    Col := I div 6;
    Row := I mod 6;
    FTimeChecks[I] := TCheckBox.Create(CardTimes);
    FTimeChecks[I].Parent := CardTimes;
    FTimeChecks[I].Left := 24 + (Col * 134);
    FTimeChecks[I].Top := 32 + (Row * 23);
    FTimeChecks[I].Width := 96;
    FTimeChecks[I].Caption := Format('%.2d:00', [I]);
  end;

  // 5. Barra inferior de ações
  CardActions := TCardPanel.CreateCard(Self, Pg, 20, 424, ClientWidth - 40, 48, False);
  FBtnRefresh := TUiButton.CreateStyled(Self, CardActions, 14, 8, 130, 32, 'Atualizar (F5)', CLR_NEUTRAL_BG, CLR_NEUTRAL_HOV, CLR_TEXT, CLR_BORDER);
  FBtnRefresh.OnClick := OnRefreshClick;

  FBtnOpenLogs := TUiButton.CreateStyled(Self, CardActions, 152, 8, 92, 32, 'Logs', CLR_NEUTRAL_BG, CLR_NEUTRAL_HOV, CLR_BRAND, CLR_BORDER);
  FBtnOpenLogs.Hint := 'Abrir pasta historico_autobkp';
  FBtnOpenLogs.ShowHint := True;
  FBtnOpenLogs.OnClick := OnOpenLogsClick;

  FLblLastBackup := MakeLabel(CardActions, 252, 8, 276, 32, 'Último backup: --', 8, False, CLR_MUTED);
  FLblLastBackup.Alignment := taCenter;

  FBtnRunBackup := TUiButton.CreateStyled(Self, CardActions, 536, 8, 228, 32, 'Fazer Backup Agora', CLR_BRAND, CLR_BRAND_HOVER, clWhite, clNone);
  FBtnRunBackup.OnClick := OnRunManualBackup;
end;

procedure TMainForm.BuildRestoreTab;
var
  Pg: TPanel;
  Card, CardInfo: TCardPanel;
  BtnBrowse: TUiButton;
begin
  Pg := FPages[1];

  Card := TCardPanel.CreateCard(Self, Pg, 20, 20, ClientWidth - 40, 214, True);
  Card.AccentColor := CLR_BRAND;

  MakeLabel(Card, 24, 18, 520, 24, 'Restauração de Backup', 12, True, CLR_TEXT);
  MakeLabel(Card, 24, 44, 720, 20, 'Selecione um arquivo de backup (.zip, .fbk ou .gbak) para validar ou restaurar os dados.', 9, False, CLR_MUTED);

  MakeLabel(Card, 24, 82, 300, 20, 'Arquivo de Origem:', 9, True, CLR_TEXT);
  FEdtRestoreSrc := TEdit.Create(Card);
  FEdtRestoreSrc.Parent := Card;
  FEdtRestoreSrc.Left := 24; FEdtRestoreSrc.Top := 104; FEdtRestoreSrc.Width := 624; FEdtRestoreSrc.Height := 26;

  BtnBrowse := TUiButton.CreateStyled(Self, Card, 658, 102, 102, 29, 'Procurar...', CLR_NEUTRAL_BG, CLR_NEUTRAL_HOV, CLR_TEXT, CLR_BORDER);
  BtnBrowse.OnClick := OnBrowseRestoreSrc;

  FBtnValidateRestore := TUiButton.CreateStyled(Self, Card, 24, 152, 248, 38, 'Validar Arquivo', clWhite, CLR_BRAND_SOFT, CLR_BRAND, CLR_BRAND);
  FBtnValidateRestore.OnClick := OnValidateRestoreSrc;

  FBtnRunRestore := TUiButton.CreateStyled(Self, Card, 286, 152, 248, 38, 'Iniciar Restauração', CLR_AMBER, CLR_AMBER_HOVER, clWhite, clNone);
  FBtnRunRestore.OnClick := OnRunManualRestore;

  CardInfo := TCardPanel.CreateCard(Self, Pg, 20, 248, ClientWidth - 40, 118, False);
  MakeLabel(CardInfo, 20, 14, 400, 20, 'COMO FUNCIONA', 8, True, CLR_MUTED);
  MakeLabel(
    CardInfo, 20, 38, 740, 68,
    '• Validar Arquivo: testa a integridade do backup em uma pasta temporária, sem alterar os dados em uso.' + sLineBreak +
    '• Iniciar Restauração: exige a Senha do Dia antes de substituir os arquivos atuais.' + sLineBreak +
    '• Ao finalizar, exibe a tela de detalhamento listando todas as pastas e conteúdos restaurados.',
    9, False, CLR_TEXT
  ).WordWrap := True;
end;

procedure TMainForm.BuildSmtpTab;
var
  Pg: TPanel;
  Card, CardInfo: TCardPanel;
begin
  Pg := FPages[2];

  Card := TCardPanel.CreateCard(Self, Pg, 20, 16, ClientWidth - 40, 324, True);
  Card.AccentColor := CLR_BRAND;

  MakeLabel(Card, 24, 14, 540, 24, 'Envio de Backup e Alertas por E-mail (SMTP)', 12, True, CLR_TEXT);
  MakeLabel(Card, 24, 38, 720, 18, 'A senha é armazenada criptografada (Windows DPAPI). Sem necessidade de DLLs externas.', 8, False, CLR_MUTED);

  FChkSmtpEnabled := TCheckBox.Create(Card);
  FChkSmtpEnabled.Parent := Card;
  FChkSmtpEnabled.Left := 24; FChkSmtpEnabled.Top := 64; FChkSmtpEnabled.Width := 460;
  FChkSmtpEnabled.Font.Style := [fsBold];
  FChkSmtpEnabled.Caption := 'Ativar envio de backup e alertas de integridade por e-mail (SMTP)';

  MakeLabel(Card, 24, 96, 130, 20, 'Provedor rápido:', 9, True, CLR_TEXT);
  FCmbSmtpPreset := TComboBox.Create(Card);
  FCmbSmtpPreset.Parent := Card;
  FCmbSmtpPreset.Left := 156; FCmbSmtpPreset.Top := 94; FCmbSmtpPreset.Width := 230;
  FCmbSmtpPreset.Style := csDropDownList;
  FCmbSmtpPreset.Items.Add('Personalizado');
  FCmbSmtpPreset.Items.Add('Gmail (TLS 587)');
  FCmbSmtpPreset.Items.Add('Outlook / Office 365 (TLS 587)');
  FCmbSmtpPreset.Items.Add('Yahoo (SSL 465)');
  FCmbSmtpPreset.Items.Add('Locaweb (SSL 465)');
  FCmbSmtpPreset.ItemIndex := 0;
  FCmbSmtpPreset.OnChange := OnSmtpPresetChange;

  MakeLabel(Card, 408, 96, 86, 20, 'Segurança:', 9, True, CLR_TEXT);
  FCmbSmtpSecurity := TComboBox.Create(Card);
  FCmbSmtpSecurity.Parent := Card;
  FCmbSmtpSecurity.Left := 496; FCmbSmtpSecurity.Top := 94; FCmbSmtpSecurity.Width := 258;
  FCmbSmtpSecurity.Style := csDropDownList;
  FCmbSmtpSecurity.Items.Add('TLS / STARTTLS (porta 587)');
  FCmbSmtpSecurity.Items.Add('SSL implícito (porta 465)');
  FCmbSmtpSecurity.Items.Add('Sem criptografia (porta 25)');
  FCmbSmtpSecurity.OnChange := OnSmtpSecurityChange;

  MakeLabel(Card, 24, 130, 130, 20, 'Servidor SMTP:', 9, True, CLR_TEXT);
  FEdtSmtpHost := TEdit.Create(Card);
  FEdtSmtpHost.Parent := Card;
  FEdtSmtpHost.Left := 156; FEdtSmtpHost.Top := 128; FEdtSmtpHost.Width := 420; FEdtSmtpHost.Height := 25;

  MakeLabel(Card, 594, 130, 54, 20, 'Porta:', 9, True, CLR_TEXT);
  FEdtSmtpPort := TEdit.Create(Card);
  FEdtSmtpPort.Parent := Card;
  FEdtSmtpPort.Left := 650; FEdtSmtpPort.Top := 128; FEdtSmtpPort.Width := 104; FEdtSmtpPort.Height := 25;

  MakeLabel(Card, 24, 164, 130, 20, 'E-mail (remetente):', 9, True, CLR_TEXT);
  FEdtSmtpUser := TEdit.Create(Card);
  FEdtSmtpUser.Parent := Card;
  FEdtSmtpUser.Left := 156; FEdtSmtpUser.Top := 162; FEdtSmtpUser.Width := 270; FEdtSmtpUser.Height := 25;

  MakeLabel(Card, 440, 164, 52, 20, 'Senha:', 9, True, CLR_TEXT);
  FEdtSmtpPass := TEdit.Create(Card);
  FEdtSmtpPass.Parent := Card;
  FEdtSmtpPass.Left := 496; FEdtSmtpPass.Top := 162; FEdtSmtpPass.Width := 190; FEdtSmtpPass.Height := 25;
  FEdtSmtpPass.PasswordChar := '*';

  FChkShowSmtpPass := TCheckBox.Create(Card);
  FChkShowSmtpPass.Parent := Card;
  FChkShowSmtpPass.Left := 692; FChkShowSmtpPass.Top := 164; FChkShowSmtpPass.Width := 68;
  FChkShowSmtpPass.Caption := 'Mostrar';
  FChkShowSmtpPass.OnClick := OnShowSmtpPassClick;

  MakeLabel(Card, 24, 198, 130, 20, 'Cópia / Destino:', 9, True, CLR_TEXT);
  FEdtSmtpCopy := TEdit.Create(Card);
  FEdtSmtpCopy.Parent := Card;
  FEdtSmtpCopy.Left := 156; FEdtSmtpCopy.Top := 196; FEdtSmtpCopy.Width := 270; FEdtSmtpCopy.Height := 25;

  MakeLabel(Card, 440, 198, 114, 20, 'Contato suporte:', 9, True, CLR_TEXT);
  FEdtSupportContact := TEdit.Create(Card);
  FEdtSupportContact.Parent := Card;
  FEdtSupportContact.Left := 556; FEdtSupportContact.Top := 196; FEdtSupportContact.Width := 198; FEdtSupportContact.Height := 25;

  FChkSmtpAttachBackup := TCheckBox.Create(Card);
  FChkSmtpAttachBackup.Parent := Card;
  FChkSmtpAttachBackup.Left := 24; FChkSmtpAttachBackup.Top := 230; FChkSmtpAttachBackup.Width := 580;
  FChkSmtpAttachBackup.Caption := 'Anexar o arquivo de backup (.zip) no e-mail (respeita limite de 25 MB por parte)';

  FBtnSaveSmtp := TUiButton.CreateStyled(Self, Card, 24, 268, 220, 36, 'Salvar Config. E-mail', CLR_BRAND, CLR_BRAND_HOVER, clWhite, clNone);
  FBtnSaveSmtp.OnClick := OnSaveSmtpClick;

  FBtnTestSmtp := TUiButton.CreateStyled(Self, Card, 258, 268, 220, 36, 'Testar Envio SMTP', clWhite, CLR_BRAND_SOFT, CLR_BRAND, CLR_BRAND);
  FBtnTestSmtp.OnClick := OnTestSmtpClick;

  CardInfo := TCardPanel.CreateCard(Self, Pg, 20, 354, ClientWidth - 40, 116, False);
  MakeLabel(CardInfo, 20, 12, 460, 20, 'ALERTA DE INTEGRIDADE E SEGURANÇA', 8, True, CLR_MUTED);
  MakeLabel(
    CardInfo, 20, 34, 740, 72,
    '• A cada backup, o sistema verifica a integridade do arquivo ZIP e realiza teste real do banco (.fbk).' + sLineBreak +
    '• Se o backup estiver corrompido, ele é descartado e o e-mail configurado recebe um alerta automático orientando o cliente a entrar em contato com o suporte.' + sLineBreak +
    '• Para Gmail/Outlook, utilize uma Senha de App (não a senha normal da conta).',
    9, False, CLR_TEXT
  ).WordWrap := True;
end;

procedure TMainForm.UpdateFoldersSummaryLabel;
var
  BaseSum, ExtraPath, ExtraSum: string;
  Extras: TArray<string>;
begin
  BaseSum := GetBackupFoldersSummary(GetDefaultSystemDir);
  Extras := GetExtraFoldersList(FCfg.ExtraFolders);
  ExtraSum := '';
  for ExtraPath in Extras do
  begin
    if ExtraSum <> '' then
      ExtraSum := ExtraSum + ', ';
    ExtraSum := ExtraSum + ExtractFileName(ExtraPath);
  end;
  if ExtraSum <> '' then
  begin
    FLblFoldersInfo.Caption := BaseSum + '  |  Extras: ' + ExtraSum;
    FLblFoldersInfo.Hint := BaseSum + sLineBreak + 'Extras: ' + StringReplace(FCfg.ExtraFolders, ';', sLineBreak + '  • ', [rfReplaceAll]);
  end
  else
  begin
    FLblFoldersInfo.Caption := BaseSum;
    FLblFoldersInfo.Hint := BaseSum;
  end;
  FBtnRemoveFolder.Enabled := FEdtDestPath.Enabled and (Length(Extras) > 0);
end;

procedure TMainForm.PopulateFromConfig;
var
  I: Integer;
begin
  UpdateFoldersSummaryLabel;
  FEdtServiceName.Text := LoadBackupServiceName;
  FEdtDestPath.Text := FCfg.DestPath;
  FCmbVolume.ItemIndex := VolumeCodeToIndex(FCfg.VolumeOption);
  FEdtInitDelay.Text := IntToStr(FCfg.IniciarBackupSeg);
  FEdtGbakPath.Text := FCfg.GbakPath;
  FEdtRetention.Text := IntToStr(FCfg.RetentionDays);

  for I := 0 to 6 do
    FDayChecks[I].Checked := FCfg.DiasMarcados[I];
  for I := 0 to 23 do
    FTimeChecks[I].Checked := FCfg.HorariosMarcados[I];

  // Aba E-mail (SMTP)
  FChkSmtpEnabled.Checked := FCfg.RemoteEnabled;
  FEdtSmtpHost.Text := FCfg.RemoteHost;
  if FCfg.RemotePort > 0 then
    FEdtSmtpPort.Text := IntToStr(FCfg.RemotePort)
  else
    FEdtSmtpPort.Text := '587';
  if FCfg.RemoteSsl then
    FCmbSmtpSecurity.ItemIndex := 1
  else if FCfg.RemoteTls then
    FCmbSmtpSecurity.ItemIndex := 0
  else
    FCmbSmtpSecurity.ItemIndex := 2;
  FEdtSmtpUser.Text := FCfg.RemoteUser;
  FEdtSmtpPass.Text := FCfg.RemotePassPlain;
  FEdtSmtpCopy.Text := FCfg.RemoteCopy;
  FEdtSupportContact.Text := FCfg.SupportContact;
  FChkSmtpAttachBackup.Checked := FCfg.RemoteAttachBackup;

  UpdateLastBackupLabel;
end;

procedure TMainForm.ReadControlsToConfig(out ACfg: TAppConfig);
var
  I, Ret, InitSec: Integer;
  DriveLetter: string;
begin
  ACfg := FCfg;
  ACfg.DestPath := NormalizeDestPath(FEdtDestPath.Text);
  ACfg.UnidadeBkp := 'INTERNA';
  ACfg.VolumeOption := IndexToVolumeCode(FCmbVolume.ItemIndex);

  if not TryStrToInt(Trim(FEdtInitDelay.Text), InitSec) or (InitSec < 0) then
    InitSec := 60;
  ACfg.IniciarBackupSeg := InitSec;

  ACfg.GbakPath := Trim(FEdtGbakPath.Text);
  if not TryStrToInt(Trim(FEdtRetention.Text), Ret) or (Ret < 0) then
    Ret := 5;
  ACfg.RetentionDays := Ret;

  DriveLetter := GetDriveLetterFromPath(ACfg.DestPath);
  if DriveLetter <> '' then
  begin
    ACfg.TipoDrive := GetDriveTypeName(ACfg.DestPath);
    ACfg.NomeVolumeUnidade := GetVolumeGuidForDrive(DriveLetter);
  end;
  if Trim(ACfg.NomeServico) = '' then
    ACfg.NomeServico := DeriveServiceSuffix(GetDefaultSystemDir);

  for I := 0 to 6 do
    ACfg.DiasMarcados[I] := FDayChecks[I].Checked;
  for I := 0 to 23 do
    ACfg.HorariosMarcados[I] := FTimeChecks[I].Checked;

  // Aba E-mail (SMTP)
  ACfg.RemoteEnabled := FChkSmtpEnabled.Checked;
  ACfg.RemoteHost := Trim(FEdtSmtpHost.Text);
  if not TryStrToInt(Trim(FEdtSmtpPort.Text), InitSec) or (InitSec <= 0) then
  begin
    case FCmbSmtpSecurity.ItemIndex of
      1: InitSec := 465;
      2: InitSec := 25;
    else
      InitSec := 587;
    end;
  end;
  ACfg.RemotePort := InitSec;
  ACfg.RemoteSsl := (FCmbSmtpSecurity.ItemIndex = 1);
  ACfg.RemoteTls := (FCmbSmtpSecurity.ItemIndex = 0);
  ACfg.RemoteUser := Trim(FEdtSmtpUser.Text);
  ACfg.RemotePassPlain := FEdtSmtpPass.Text;
  ACfg.RemoteCopy := Trim(FEdtSmtpCopy.Text);
  ACfg.SupportContact := Trim(FEdtSupportContact.Text);
  ACfg.RemoteAttachBackup := FChkSmtpAttachBackup.Checked;
end;

function TMainForm.EnsureDbCredentials(out ADbUser, ADbPass: string): Boolean;
var
  Stored: TStoredCredentials;
begin
  if GetDbCredentials(ADbUser, ADbPass) then
    Exit(True);

  if PromptCredentials(Self, ADbUser, ADbPass) then
  begin
    Stored := LoadStoredCredentials;
    Stored.DbUser := ADbUser;
    Stored.DbPassPlain := ADbPass;
    SaveStoredCredentials(Stored);
    LogEvent('Credenciais do banco salvas com proteção Windows DPAPI.', 'INFO');
    Exit(True);
  end;

  Result := False;
end;

procedure TMainForm.OnRefreshClick(Sender: TObject);
begin
  CheckServiceStatus;
end;

procedure TMainForm.OnOpenLogsClick(Sender: TObject);
var
  Dir: string;
begin
  Dir := GetLogsDir;
  if not TDirectory.Exists(Dir) then
    TDirectory.CreateDirectory(Dir);
  ShellExecuteW(0, 'open', PWideChar(Dir), nil, nil, SW_SHOWNORMAL);
end;

procedure TMainForm.OnSmtpPresetChange(Sender: TObject);
begin
  case FCmbSmtpPreset.ItemIndex of
    1: // Gmail
      begin
        FEdtSmtpHost.Text := 'smtp.gmail.com';
        FEdtSmtpPort.Text := '587';
        FCmbSmtpSecurity.ItemIndex := 0;
      end;
    2: // Outlook / Office 365
      begin
        FEdtSmtpHost.Text := 'smtp.office365.com';
        FEdtSmtpPort.Text := '587';
        FCmbSmtpSecurity.ItemIndex := 0;
      end;
    3: // Yahoo
      begin
        FEdtSmtpHost.Text := 'smtp.mail.yahoo.com';
        FEdtSmtpPort.Text := '465';
        FCmbSmtpSecurity.ItemIndex := 1;
      end;
    4: // Locaweb
      begin
        FEdtSmtpHost.Text := 'email-ssl.com.br';
        FEdtSmtpPort.Text := '465';
        FCmbSmtpSecurity.ItemIndex := 1;
      end;
  end;
end;

procedure TMainForm.OnSmtpSecurityChange(Sender: TObject);
begin
  case FCmbSmtpSecurity.ItemIndex of
    0: if (Trim(FEdtSmtpPort.Text) = '') or (Trim(FEdtSmtpPort.Text) = '465') or (Trim(FEdtSmtpPort.Text) = '25') then
         FEdtSmtpPort.Text := '587';
    1: if (Trim(FEdtSmtpPort.Text) = '') or (Trim(FEdtSmtpPort.Text) = '587') or (Trim(FEdtSmtpPort.Text) = '25') then
         FEdtSmtpPort.Text := '465';
    2: if (Trim(FEdtSmtpPort.Text) = '') or (Trim(FEdtSmtpPort.Text) = '587') or (Trim(FEdtSmtpPort.Text) = '465') then
         FEdtSmtpPort.Text := '25';
  end;
end;

procedure TMainForm.OnShowSmtpPassClick(Sender: TObject);
begin
  if FChkShowSmtpPass.Checked then
    FEdtSmtpPass.PasswordChar := #0
  else
    FEdtSmtpPass.PasswordChar := '*';
end;

procedure TMainForm.OnSaveSmtpClick(Sender: TObject);
begin
  if FBusy then Exit;
  ReadControlsToConfig(FCfg);
  SaveAppConfig(FCfg);
  LogEvent(
    Format('Configuração SMTP salva (Ativo=%s, Servidor=%s:%d, Conta=%s).', [
      BoolToStr(FCfg.RemoteEnabled, True), FCfg.RemoteHost, FCfg.RemotePort, FCfg.RemoteUser
    ]),
    'INFO',
    'CONFIG_SMTP'
  );
  TStyledDialogHelper.Show(
    Self, sdkSuccess, 'Configuração Salva!',
    'Dados de e-mail (SMTP) salvos com segurança.',
    'A senha foi armazenada criptografada (Windows DPAPI) em BKP\BKPAGENDA.INI.'
  );
end;

procedure TMainForm.OnTestSmtpClick(Sender: TObject);
var
  CfgSnap: TAppConfig;
begin
  if FBusy then Exit;
  ReadControlsToConfig(CfgSnap);
  if (Trim(CfgSnap.RemoteHost) = '') or (Trim(CfgSnap.RemoteUser) = '') or (CfgSnap.RemotePassPlain = '') then
  begin
    TStyledDialogHelper.Show(
      Self, sdkWarning, 'Dados Incompletos',
      'Preencha os campos obrigatórios de e-mail.',
      'Informe servidor SMTP, e-mail remetente e senha antes de testar.'
    );
    Exit;
  end;

  SaveAppConfig(CfgSnap);
  FCfg := CfgSnap;
  FBusy := True;
  FBtnSaveSmtp.Enabled := False;
  FBtnTestSmtp.Enabled := False;
  UpdateStatus('Testando envio SMTP...', CLR_BRAND);

  TThread.CreateAnonymousThread(
    procedure
    var
      Ok: Boolean;
      Msg: string;
    begin
      Ok := TestSmtpConnection(CfgSnap, Msg);
      TThread.Queue(nil,
        procedure
        begin
          FBusy := False;
          CheckServiceStatus;
          if Ok then
          begin
            UpdateStatus('Teste SMTP concluído com sucesso!', CLR_GREEN);
            TStyledDialogHelper.Show(Self, sdkSuccess, 'SMTP Funcionando!', 'E-mail de teste enviado.', Msg);
          end
          else
          begin
            UpdateStatus('Falha no teste SMTP', CLR_RED);
            TStyledDialogHelper.Show(Self, sdkError, 'Falha no SMTP', 'Não foi possível enviar o e-mail de teste.', Msg);
          end;
        end
      );
    end
  ).Start;
end;

procedure TMainForm.OnCheckUpdateClick(Sender: TObject);
begin
  StartUpdateCheck(False);
end;

procedure TMainForm.StartUpdateCheck(ASilent: Boolean);
var
  SvcName: string;
begin
  if FBusy then
    Exit;

  SvcName := Trim(FEdtServiceName.Text);
  if SvcName = '' then
    SvcName := LoadBackupServiceName;

  if not ASilent then
  begin
    FBtnCheckUpdate.Enabled := False;
    UpdateStatus('Verificando atualizações no Dropbox...', CLR_BRAND);
  end;

  TThread.CreateAnonymousThread(
    procedure
    var
      Ok: Boolean;
      Info: TUpdateInfo;
      Err: string;
    begin
      Ok := CheckForUpdate(APP_VERSION, Info, Err);
      TThread.Queue(nil,
        procedure
        var
          PromptMsg: string;
        begin
          if not ASilent then
            FBtnCheckUpdate.Enabled := True;

          if not Ok then
          begin
            if not ASilent then
            begin
              CheckServiceStatus;
              TStyledDialogHelper.Show(Self, sdkWarning, 'Atualização', 'Não foi possível verificar agora.', Err);
            end;
            Exit;
          end;

          if not Info.Available then
          begin
            if not ASilent then
            begin
              CheckServiceStatus;
              TStyledDialogHelper.Show(
                Self, sdkSuccess, 'Tudo Atualizado!',
                'Você já está usando a versão mais recente.',
                'Versão instalada: v' + APP_VERSION
              );
            end;
            Exit;
          end;

          if not TStyledDialogHelper.ConfirmUpdate(Self, APP_VERSION, Info.LatestVersion, Info.Notes) then
          begin
            if not ASilent then
              CheckServiceStatus;
            Exit;
          end;

          FBusy := True;
          FBtnCheckUpdate.Enabled := False;
          UpdateStatus('Baixando atualização v' + Info.LatestVersion + '...', CLR_BRAND);

          TThread.CreateAnonymousThread(
            procedure
            var
              DlOk, ApplyOk: Boolean;
              LocalExe, DlErr: string;
            begin
              DlOk := DownloadAndVerifyUpdate(Info, LocalExe, DlErr);
              ApplyOk := False;
              if DlOk then
                ApplyOk := LaunchSelfUpdateScript(LocalExe, SvcName, True, DlErr);

              TThread.Queue(nil,
                procedure
                begin
                  if DlOk and ApplyOk then
                  begin
                    UpdateStatus('Aplicando atualização v' + Info.LatestVersion + '...', CLR_GREEN);
                    Close;
                  end
                  else
                  begin
                    FBusy := False;
                    FBtnCheckUpdate.Enabled := True;
                    CheckServiceStatus;
                    TStyledDialogHelper.Show(
                      Self, sdkError, 'Falha na Atualização',
                      'Não foi possível aplicar a atualização.',
                      DlErr
                    );
                  end;
                end
              );
            end
          ).Start;
        end
      );
    end
  ).Start;
end;

procedure TMainForm.OnDestExit(Sender: TObject);
begin
  FEdtDestPath.Text := NormalizeDestPath(FEdtDestPath.Text);
end;

function TMainForm.ValidatePaths(AAskSelectIfEmpty: Boolean): Boolean;
var
  DestClean, GbakPath: string;
  Ret: Integer;
begin
  Result := False;
  DestClean := NormalizeDestPath(FEdtDestPath.Text);
  FEdtDestPath.Text := DestClean;

  if DestClean = '' then
  begin
    MessageDlg('Por favor, informe a pasta de destino do backup.', mtWarning, [mbOK], 0);
    if AAskSelectIfEmpty then
      OnBrowseDest(Self);
    Exit;
  end;

  GbakPath := Trim(FEdtGbakPath.Text);
  if (GbakPath = '') or not SameText(ExtractFileName(GbakPath), 'gbak.exe') or not TFile.Exists(GbakPath) then
  begin
    MessageDlg('O caminho informado deve apontar para um arquivo válido chamado "gbak.exe".', mtWarning, [mbOK], 0);
    Exit;
  end;

  if (not TryStrToInt(Trim(FEdtRetention.Text), Ret)) or (Ret < 0) then
  begin
    MessageDlg('A retenção de backups deve ser um número inteiro maior ou igual a zero.', mtWarning, [mbOK], 0);
    Exit;
  end;

  Result := True;
end;

function TMainForm.ValidateSelections: Boolean;
var
  I: Integer;
  HasDay, HasTime: Boolean;
begin
  Result := False;
  if not ValidatePaths(True) then Exit;

  HasDay := False;
  for I := 0 to 6 do
    if FDayChecks[I].Checked then
      HasDay := True;

  if not HasDay then
  begin
    if MessageDlg('Nenhum dia da semana está marcado. Deseja continuar mesmo assim?', mtConfirmation, [mbYes, mbNo], 0) <> mrYes then
      Exit;
  end;

  HasTime := False;
  for I := 0 to 23 do
    if FTimeChecks[I].Checked then
      HasTime := True;

  if not HasTime then
  begin
    MessageDlg('Selecione pelo menos um horário para o agendamento.', mtWarning, [mbOK], 0);
    Exit;
  end;

  Result := True;
end;

procedure TMainForm.UpdateStatus(const AText: string; AColor: TColor);
begin
  FStatusDot.Brush.Color := AColor;
  FLblStatus.Caption := AText;
  FLblStatus.Font.Color := AColor;
end;

procedure TMainForm.ToggleScheduleControls(AEnabled: Boolean);
var
  I: Integer;
begin
  FBtnAddFolder.Enabled := AEnabled;
  FBtnRemoveFolder.Enabled := AEnabled and (Length(GetExtraFoldersList(FCfg.ExtraFolders)) > 0);
  FEdtDestPath.Enabled := AEnabled;
  FBtnBrowseDest.Enabled := AEnabled;
  FCmbVolume.Enabled := AEnabled;
  FEdtInitDelay.Enabled := AEnabled;
  FEdtRetention.Enabled := AEnabled;
  FEdtGbakPath.Enabled := AEnabled;
  FBtnBrowseGbak.Enabled := AEnabled;
  for I := 0 to 6 do
    FDayChecks[I].Enabled := AEnabled;
  for I := 0 to 23 do
    FTimeChecks[I].Enabled := AEnabled;
  FBtnRunBackup.Enabled := AEnabled;

  // Aba E-mail (SMTP)
  FChkSmtpEnabled.Enabled := AEnabled;
  FCmbSmtpPreset.Enabled := AEnabled;
  FEdtSmtpHost.Enabled := AEnabled;
  FEdtSmtpPort.Enabled := AEnabled;
  FCmbSmtpSecurity.Enabled := AEnabled;
  FEdtSmtpUser.Enabled := AEnabled;
  FEdtSmtpPass.Enabled := AEnabled;
  FChkShowSmtpPass.Enabled := AEnabled;
  FEdtSmtpCopy.Enabled := AEnabled;
  FEdtSupportContact.Enabled := AEnabled;
  FChkSmtpAttachBackup.Enabled := AEnabled;
  FBtnSaveSmtp.Enabled := AEnabled;
  FBtnTestSmtp.Enabled := AEnabled;
end;

procedure TMainForm.CheckServiceStatus;
var
  SvcName: string;
  State: TServiceRunState;
begin
  SvcName := Trim(FEdtServiceName.Text);
  if SvcName = '' then
  begin
    SvcName := LoadBackupServiceName;
    FEdtServiceName.Text := SvcName;
  end;

  State := QueryBackupServiceState(SvcName);
  case State of
    srsRunning:
      begin
        FCardBkpSvc.AccentColor := CLR_GREEN;
        FLedBkpSvc.Brush.Color := CLR_GREEN;
        FLblBkpSvcState.Caption := 'Em execução';
        FLblBkpSvcState.Font.Color := CLR_GREEN;
        FEdtServiceName.Enabled := False;
        FBtnStartService.Enabled := False;
        FBtnStopService.Enabled := True;
        FBtnRemoveService.Enabled := True;
        UpdateStatus('Serviço em execução — pare o serviço para alterar', CLR_GREEN);
        ToggleScheduleControls(False);
      end;
    srsStopped:
      begin
        FCardBkpSvc.AccentColor := CLR_AMBER;
        FLedBkpSvc.Brush.Color := CLR_AMBER;
        FLblBkpSvcState.Caption := 'Parado';
        FLblBkpSvcState.Font.Color := CLR_AMBER;
        FEdtServiceName.Enabled := False;
        FBtnStartService.Enabled := True;
        FBtnStopService.Enabled := False;
        FBtnRemoveService.Enabled := True;
        UpdateStatus('Serviço "' + SvcName + '" parado', CLR_AMBER);
        ToggleScheduleControls(True);
      end;
    srsPending:
      begin
        FCardBkpSvc.AccentColor := CLR_AMBER;
        FLedBkpSvc.Brush.Color := CLR_AMBER;
        FLblBkpSvcState.Caption := 'Em transição...';
        FLblBkpSvcState.Font.Color := CLR_AMBER;
        FEdtServiceName.Enabled := False;
        FBtnStartService.Enabled := False;
        FBtnStopService.Enabled := False;
        FBtnRemoveService.Enabled := False;
        UpdateStatus('Serviço "' + SvcName + '" em transição...', CLR_AMBER);
        ToggleScheduleControls(False);
      end;
  else
    begin
      FCardBkpSvc.AccentColor := $00B5ABA2;
      FLedBkpSvc.Brush.Color := $00B5ABA2;
      FLblBkpSvcState.Caption := 'Não instalado';
      FLblBkpSvcState.Font.Color := CLR_MUTED;
      FEdtServiceName.Enabled := True;
      FBtnStartService.Enabled := True;
      FBtnStopService.Enabled := False;
      FBtnRemoveService.Enabled := False;
      UpdateStatus('Serviço de Backup não instalado', CLR_MUTED);
      ToggleScheduleControls(True);
    end;
  end;
  UpdateLastBackupLabel;
end;

procedure TMainForm.OnAddExtraFolder(Sender: TObject);
var
  Dir, Clean, RootFull, Item, FolderName: string;
  Extras: TArray<string>;
begin
  RootFull := IncludeTrailingPathDelimiter(TPath.GetFullPath(GetDefaultSystemDir));
  Dir := ExcludeTrailingPathDelimiter(RootFull);
  if not SelectDirectory('Selecione uma Subpasta dentro de ' + Dir, Dir, Dir) then
    Exit;
  if Pos('::', Dir) > 0 then
  begin
    TStyledDialogHelper.Show(Self, sdkWarning, 'Pasta Inválida', 'Selecione uma pasta local válida.', 'Pastas virtuais não podem ser incluídas no backup.');
    Exit;
  end;

  Clean := ExcludeTrailingPathDelimiter(TPath.GetFullPath(Trim(Dir)));
  if SameText(Clean, ExcludeTrailingPathDelimiter(RootFull)) then
  begin
    TStyledDialogHelper.Show(Self, sdkWarning, 'Pasta Não Permitida', 'Escolha uma subpasta específica.', 'Selecione uma subpasta dentro do diretório do SyndPonto (não a pasta raiz inteira).');
    Exit;
  end;
  if not Clean.StartsWith(RootFull, True) then
  begin
    TStyledDialogHelper.Show(
      Self, sdkWarning, 'Pasta Fora do SyndPonto',
      'Somente subpastas internas são permitidas.',
      'A pasta selecionada precisa estar dentro de:' + sLineBreak + ExcludeTrailingPathDelimiter(RootFull)
    );
    Exit;
  end;

  FolderName := ExtractFileName(Clean);
  for Item in BACKUP_FOLDERS do
    if SameText(Clean, ExcludeTrailingPathDelimiter(TPath.Combine(RootFull, Item))) then
    begin
      TStyledDialogHelper.Show(Self, sdkInfo, 'Pasta já incluída', 'Essa é uma das pastas padrão.', 'A pasta "' + FolderName + '" já faz parte do backup automático.');
      Exit;
    end;

  Extras := GetExtraFoldersList(FCfg.ExtraFolders);
  for Item in Extras do
    if SameText(Item, Clean) then
    begin
      TStyledDialogHelper.Show(Self, sdkInfo, 'Pasta já incluída', 'Essa pasta já está na lista.', Clean);
      Exit;
    end;

  if Trim(FCfg.ExtraFolders) = '' then
    FCfg.ExtraFolders := Clean
  else
    FCfg.ExtraFolders := FCfg.ExtraFolders + ';' + Clean;

  SaveAppConfig(FCfg);
  UpdateFoldersSummaryLabel;
end;

procedure TMainForm.OnRemoveExtraFolder(Sender: TObject);
var
  Extras: TArray<string>;
  Removed, NewVal: string;
  I: Integer;
begin
  Extras := GetExtraFoldersList(FCfg.ExtraFolders);
  if Length(Extras) = 0 then
    Exit;

  Removed := Extras[High(Extras)];
  if MessageDlg(
       Format('Remover a pasta extra "%s" da lista de backup?', [Removed]),
       mtConfirmation, [mbYes, mbNo], 0
     ) <> mrYes then
    Exit;

  NewVal := '';
  for I := 0 to High(Extras) - 1 do
  begin
    if NewVal <> '' then
      NewVal := NewVal + ';';
    NewVal := NewVal + Extras[I];
  end;

  FCfg.ExtraFolders := NewVal;
  SaveAppConfig(FCfg);
  UpdateFoldersSummaryLabel;
end;

procedure TMainForm.OnBrowseDest(Sender: TObject);
var
  Dir, Clean, DriveLetter: string;
begin
  Dir := Trim(FEdtDestPath.Text);
  if SelectDirectory('Selecione a Pasta de Destino', '', Dir) then
  begin
    if Pos('::', Dir) > 0 then
    begin
      MessageDlg('Selecione um diretório local ou unidade válida (não virtual).', mtWarning, [mbOK], 0);
      Exit;
    end;
    Clean := NormalizeDestPath(Dir);
    DriveLetter := GetDriveLetterFromPath(Clean);
    if (Length(Clean) = 3) and (DriveLetter <> '') then
      Clean := DriveLetter + '\BACKUP_SYNDPONTO';
    FEdtDestPath.Text := Clean;
    FCfg.TipoDrive := GetDriveTypeName(Clean);
    FCfg.NomeVolumeUnidade := GetVolumeGuidForDrive(DriveLetter);
  end;
end;

procedure TMainForm.OnBrowseGbak(Sender: TObject);
var
  Dlg: TOpenDialog;
begin
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Selecione o gbak.exe';
    Dlg.Filter := 'Executável (*.exe)|*.exe|Todos os Arquivos (*.*)|*.*';
    if Dlg.Execute then
      FEdtGbakPath.Text := Dlg.FileName;
  finally
    Dlg.Free;
  end;
end;

procedure TMainForm.OnBrowseRestoreSrc(Sender: TObject);
var
  Dlg: TOpenDialog;
begin
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Selecione o Backup';
    Dlg.Filter := 'Backup (*.zip;*.fbk;*.gbak)|*.zip;*.fbk;*.gbak|Todos os Arquivos (*.*)|*.*';
    if Dlg.Execute then
      FEdtRestoreSrc.Text := Dlg.FileName;
  finally
    Dlg.Free;
  end;
end;

procedure TMainForm.OnValidateRestoreSrc(Sender: TObject);
var
  SrcPath, GbakPath, DbUser, DbPass: string;
begin
  if FBusy then Exit;
  SrcPath := Trim(FEdtRestoreSrc.Text);
  if SrcPath = '' then
  begin
    MessageDlg('Selecione o arquivo de origem para validar.', mtWarning, [mbOK], 0);
    Exit;
  end;
  if not EnsureDbCredentials(DbUser, DbPass) then
    Exit;

  GbakPath := Trim(FEdtGbakPath.Text);
  FBusy := True;
  FBtnValidateRestore.Enabled := False;
  FBtnRunRestore.Enabled := False;
  UpdateStatus('Validando arquivo de backup...', CLR_BRAND);

  TThread.CreateAnonymousThread(
    procedure
    var
      Ok: Boolean;
      Msg: string;
    begin
      Ok := ValidateBackupArchive(SrcPath, GbakPath, DbUser, DbPass, Msg);
      TThread.Queue(nil,
        procedure
        begin
          FBusy := False;
          FBtnValidateRestore.Enabled := True;
          FBtnRunRestore.Enabled := True;
          if Ok then
          begin
            UpdateStatus('Backup válido!', CLR_GREEN);
            TStyledDialogHelper.Show(Self, sdkSuccess, 'Backup Válido!', 'Integridade confirmada em pasta temporária.', Msg);
          end
          else
          begin
            UpdateStatus('Backup inválido!', CLR_RED);
            TStyledDialogHelper.Show(Self, sdkError, 'Backup Inválido', 'Foram encontrados problemas na verificação.', Msg);
          end;
        end
      );
    end
  ).Start;
end;

procedure TMainForm.OnStartService(Sender: TObject);
var
  SvcName, NameErr: string;
begin
  if FBusy then Exit;

  SvcName := Trim(FEdtServiceName.Text);
  if not ValidateBackupServiceName(SvcName, NameErr) then
  begin
    TStyledDialogHelper.Show(Self, sdkWarning, 'Nome de Serviço Inválido', 'Verifique o nome informado.', NameErr);
    Exit;
  end;

  if not ValidateSelections then
    Exit;

  ReadControlsToConfig(FCfg);
  SaveAppConfig(FCfg);
  SaveBackupServiceName(SvcName);

  FBusy := True;
  FBtnStartService.Enabled := False;
  FBtnStopService.Enabled := False;
  FBtnRemoveService.Enabled := False;
  UpdateStatus('Instalando / iniciando serviço "' + SvcName + '"...', CLR_BRAND);

  TThread.CreateAnonymousThread(
    procedure
    var
      Ok: Boolean;
      Msg: string;
    begin
      Ok := InstallAndStartBackupService(SvcName, Msg);
      TThread.Queue(nil,
        procedure
        begin
          FBusy := False;
          CheckServiceStatus;
          if Ok then
            TStyledDialogHelper.Show(Self, sdkSuccess, 'Serviço Iniciado!', 'O serviço Windows está em execução.', Msg)
          else
            TStyledDialogHelper.Show(Self, sdkError, 'Erro ao Iniciar', 'Não foi possível instalar ou iniciar o serviço.', Msg);
        end
      );
    end
  ).Start;
end;

procedure TMainForm.OnStopService(Sender: TObject);
var
  SvcName: string;
begin
  if FBusy then Exit;
  SvcName := Trim(FEdtServiceName.Text);
  if SvcName = '' then
    SvcName := LoadBackupServiceName;

  FBusy := True;
  FBtnStartService.Enabled := False;
  FBtnStopService.Enabled := False;
  FBtnRemoveService.Enabled := False;
  UpdateStatus('Parando serviço "' + SvcName + '"...', CLR_BRAND);

  TThread.CreateAnonymousThread(
    procedure
    var
      Ok: Boolean;
      Msg: string;
    begin
      Ok := StopBackupService(SvcName, Msg);
      TThread.Queue(nil,
        procedure
        begin
          FBusy := False;
          CheckServiceStatus;
          if Ok then
            TStyledDialogHelper.Show(Self, sdkInfo, 'Serviço Parado', 'O serviço foi interrompido com segurança.', Msg)
          else
            TStyledDialogHelper.Show(Self, sdkError, 'Erro ao Parar', 'Não foi possível parar o serviço.', Msg);
        end
      );
    end
  ).Start;
end;

procedure TMainForm.OnRemoveService(Sender: TObject);
var
  SvcName: string;
begin
  if FBusy then Exit;
  SvcName := Trim(FEdtServiceName.Text);
  if SvcName = '' then
    SvcName := LoadBackupServiceName;

  if MessageDlg(
       Format('Remover o serviço "%s" do Windows?' + sLineBreak + 'Você poderá alterar o nome e reinstalar depois.', [SvcName]),
       mtConfirmation, [mbYes, mbNo], 0
     ) <> mrYes then
    Exit;

  FBusy := True;
  FBtnStartService.Enabled := False;
  FBtnStopService.Enabled := False;
  FBtnRemoveService.Enabled := False;
  UpdateStatus('Removendo serviço "' + SvcName + '"...', CLR_BRAND);

  TThread.CreateAnonymousThread(
    procedure
    var
      Ok: Boolean;
      Msg: string;
    begin
      Ok := UninstallBackupService(SvcName, Msg);
      TThread.Queue(nil,
        procedure
        begin
          FBusy := False;
          CheckServiceStatus;
          if Ok then
            TStyledDialogHelper.Show(Self, sdkInfo, 'Serviço Removido', 'O serviço foi removido do Windows.', Msg)
          else
            TStyledDialogHelper.Show(Self, sdkError, 'Erro ao Remover', 'Não foi possível remover o serviço.', Msg);
        end
      );
    end
  ).Start;
end;

procedure TMainForm.OnRunManualBackup(Sender: TObject);
var
  CfgSnap: TAppConfig;
  DbUser, DbPass, Prefix: string;
begin
  if FBusy then Exit;
  if not ValidatePaths(True) then Exit;
  if not EnsureDbCredentials(DbUser, DbPass) then Exit;

  ReadControlsToConfig(CfgSnap);
  Prefix := GetInstancePrefix;

  FBusy := True;
  FBtnRunBackup.Enabled := False;
  UpdateStatus('Realizando backup, aguarde...', CLR_BRAND);

  TThread.CreateAnonymousThread(
    procedure
    var
      Lock: TSingleInstanceLock;
      Ok, LockedOut, Corrupted: Boolean;
      Msg: string;
    begin
      LockedOut := False;
      Ok := False;
      Corrupted := False;
      Msg := '';
      Lock := TSingleInstanceLock.Create(Prefix);
      try
        if not Lock.Acquired then
        begin
          LockedOut := True;
          Msg := 'Já existe um backup em andamento. Aguarde a conclusão.';
        end
        else
        begin
          LogEvent('Iniciando backup manual em: ' + GetDefaultSystemDir, 'INFO', 'BACKUP_INICIO');
          Ok := PerformBackupEx(CfgSnap, DbUser, DbPass, Msg, Corrupted);
        end;
      finally
        Lock.Free;
      end;

      TThread.Queue(nil,
        procedure
        begin
          FBusy := False;
          FBtnRunBackup.Enabled := True;
          if LockedOut then
          begin
            UpdateStatus('Backup em andamento', CLR_BRAND);
            TStyledDialogHelper.Show(Self, sdkWarning, 'Backup em Andamento', 'Aguarde a conclusão da operação atual.', Msg);
          end
          else if Ok then
          begin
            UpdateLastBackupLabel;
            UpdateStatus('Backup concluído: ' + FormatDateTime('hh:nn:ss', Now), CLR_GREEN);
            LogEvent('Backup manual concluído: ' + Msg, 'SUCESSO', 'BACKUP_OK');
            TStyledDialogHelper.Show(Self, sdkSuccess, 'Backup Concluído!', 'Cópia de segurança verificada com sucesso.', Msg);
          end
          else if Corrupted then
          begin
            UpdateStatus('BACKUP CORROMPIDO!', CLR_RED);
            TStyledDialogHelper.Show(
              Self, sdkError, 'Backup Corrompido!',
              'A verificação de integridade detectou falha crítica.',
              Msg
            );
          end
          else
          begin
            UpdateStatus('Erro no backup', CLR_RED);
            LogEvent('Falha no backup manual: ' + Msg, 'ERRO', 'BACKUP_ERRO');
            TStyledDialogHelper.Show(Self, sdkError, 'Falha no Backup', 'Não foi possível concluir a operação.', Msg);
          end;
        end
      );
    end
  ).Start;
end;

procedure TMainForm.OnRunManualRestore(Sender: TObject);
var
  SrcPath, RootDir, GbakPath, DbUser, DbPass: string;
begin
  if FBusy then Exit;
  SrcPath := Trim(FEdtRestoreSrc.Text);
  if SrcPath = '' then
  begin
    MessageDlg('Por favor, selecione o arquivo de origem para restauração.', mtWarning, [mbOK], 0);
    Exit;
  end;

  if not TLoginForm.Execute('Segurança — Restauração', 'Digite a senha do dia para restaurar:', 'Restauração manual', 3) then
    Exit;

  if not EnsureDbCredentials(DbUser, DbPass) then Exit;

  RootDir := GetDefaultSystemDir;
  GbakPath := Trim(FEdtGbakPath.Text);

  FBusy := True;
  FBtnValidateRestore.Enabled := False;
  FBtnRunRestore.Enabled := False;
  UpdateStatus('Realizando restauração, aguarde...', CLR_BRAND);
  LogEvent('Restauração manual iniciada. Origem: ' + SrcPath, 'INFO', 'RESTAURACAO_INICIO');

  TThread.CreateAnonymousThread(
    procedure
    var
      Ok: Boolean;
      Msg: string;
      Report: TRestoreReport;
    begin
      Ok := PerformRestoreEx(SrcPath, RootDir, GbakPath, DbUser, DbPass, Report, Msg);
      TThread.Queue(nil,
        procedure
        begin
          FBusy := False;
          FBtnValidateRestore.Enabled := True;
          FBtnRunRestore.Enabled := True;
          if Ok then
          begin
            UpdateStatus('Restauração concluída: ' + FormatDateTime('hh:nn:ss', Now), CLR_GREEN);
            LogEvent('Restauração concluída: ' + Msg, 'SUCESSO', 'RESTAURACAO_OK');
            TStyledDialogHelper.ShowRestoreDetails(Self, Report);
          end
          else
          begin
            UpdateStatus('Erro na restauração', CLR_RED);
            LogEvent('Falha na restauração: ' + Msg, 'ERRO', 'RESTAURACAO_ERRO');
            TStyledDialogHelper.Show(Self, sdkError, 'Falha na Restauração', 'Não foi possível restaurar o backup.', Msg);
          end;
        end
      );
    end
  ).Start;
end;

end.
