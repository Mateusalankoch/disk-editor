unit DeviceWatch;

{ Avisa quando um disco, cartão SD ou pendrive é conectado ou removido.
  O Windows manda WM_DEVICECHANGE para as janelas principais; o LCL não
  repassa essa mensagem ao formulário, então a janela é "subclassificada"
  (SetWindowLongPtr) e a mensagem é interceptada antes do LCL.
  Também registra a interface de disco (GUID_DEVINTERFACE_DISK) para saber
  de discos sem volume montado (cartão sem formatação, por exemplo). }

{$mode delphi}{$H+}

interface

uses
  Windows, Classes;

type
  TDeviceWatch = class
  private
    FWnd: HWND;
    FOldProc: LONG_PTR;
    FNotify: Pointer;
    FOnChange: TNotifyEvent;
  public
    { AWnd: handle da janela principal. OnChange é chamado na thread da
      interface a cada aviso (pode vir em rajada: quem usa espera um pouco). }
    constructor Create(AWnd: HWND; AOnChange: TNotifyEvent);
    destructor Destroy; override;
  end;

implementation

const
  WM_DEVICECHANGE_ = $0219;
  DBT_DEVNODES_CHANGED = $0007;
  DBT_DEVICEARRIVAL = $8000;
  DBT_DEVICEREMOVECOMPLETE = $8004;
  DBT_DEVTYP_DEVICEINTERFACE = 5;
  DEVICE_NOTIFY_WINDOW_HANDLE = 0;
  GUID_DEVINTERFACE_DISK: TGUID = '{53F56307-B6BF-11D0-94F2-00A0C91EFB8B}';

type
  TDevBroadcastDeviceInterface = packed record
    Size: DWORD;
    DeviceType: DWORD;
    Reserved: DWORD;
    ClassGuid: TGUID;
    Name: array[0..0] of WideChar;
  end;

function RegisterDeviceNotificationW(hRecipient: THandle; NotificationFilter: Pointer;
  Flags: DWORD): Pointer; stdcall; external 'user32.dll';
function UnregisterDeviceNotification(Handle: Pointer): BOOL; stdcall;
  external 'user32.dll';

var
  GWatch: TDeviceWatch = nil;
  GOldProc: LONG_PTR = 0;    // procedimento do LCL: toda mensagem segue para ele

function WatchProc(Wnd: HWND; Msg: UINT; WP: WPARAM; LP: LPARAM): LRESULT; stdcall;
begin
  if (Msg = WM_DEVICECHANGE_) and (GWatch <> nil) and Assigned(GWatch.FOnChange) and
    ((WP = DBT_DEVICEARRIVAL) or (WP = DBT_DEVICEREMOVECOMPLETE) or
     (WP = DBT_DEVNODES_CHANGED)) then
    GWatch.FOnChange(GWatch);
  Result := CallWindowProcW(WNDPROC(GOldProc), Wnd, Msg, WP, LP);
end;

constructor TDeviceWatch.Create(AWnd: HWND; AOnChange: TNotifyEvent);
var
  F: TDevBroadcastDeviceInterface;
begin
  inherited Create;
  FWnd := AWnd;
  FOnChange := AOnChange;
  if (GWatch <> nil) or (GOldProc <> 0) or (AWnd = 0) then Exit;   // um só por programa
  FOldProc := GetWindowLongPtrW(AWnd, GWLP_WNDPROC);
  if FOldProc = 0 then Exit;
  GOldProc := FOldProc;
  GWatch := Self;
  SetWindowLongPtrW(AWnd, GWLP_WNDPROC, LONG_PTR(@WatchProc));
  FillChar(F, SizeOf(F), 0);
  F.Size := SizeOf(F);
  F.DeviceType := DBT_DEVTYP_DEVICEINTERFACE;
  F.ClassGuid := GUID_DEVINTERFACE_DISK;
  FNotify := RegisterDeviceNotificationW(AWnd, @F, DEVICE_NOTIFY_WINDOW_HANDLE);
end;

destructor TDeviceWatch.Destroy;
begin
  if GWatch = Self then
  begin
    if FNotify <> nil then
      UnregisterDeviceNotification(FNotify);
    // só devolve o procedimento original se ninguém trocou depois de nós;
    // senão WatchProc continua repassando tudo (GOldProc fica)
    if IsWindow(FWnd) and
      (Pointer(GetWindowLongPtrW(FWnd, GWLP_WNDPROC)) = Pointer(@WatchProc)) then
    begin
      SetWindowLongPtrW(FWnd, GWLP_WNDPROC, FOldProc);
      GOldProc := 0;
    end;
    GWatch := nil;
  end;
  inherited;
end;

end.
