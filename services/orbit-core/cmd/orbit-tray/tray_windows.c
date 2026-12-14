//go:build windows && cgo

#define UNICODE
#define _UNICODE
#include <windows.h>
#include <shellapi.h>
#include <stdlib.h>
#include "_cgo_export.h"

#define ICON_EVENT (WM_APP+1)
static const WCHAR runKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
static const WCHAR name[] = L"Orbit Core";
static NOTIFYICONDATAW icon;
static UINT taskbar;
static BOOL installed;

static void statusText(WCHAR *out) {
    char *message = trayStatus();
    MultiByteToWideChar(CP_UTF8,0,message,-1,out,256);
    free(message);
}

static BOOL atLogin(void) {
    DWORD bytes = 0;
    return RegGetValueW(HKEY_CURRENT_USER,runKey,name,RRF_RT_REG_SZ,NULL,NULL,&bytes)==ERROR_SUCCESS;
}

static void toggle(HWND hwnd) {
    HKEY key;
    LSTATUS result = RegCreateKeyExW(HKEY_CURRENT_USER,runKey,0,NULL,0,KEY_SET_VALUE,NULL,&key,NULL);
    if (result==ERROR_SUCCESS) {
        if (atLogin()) result = RegDeleteValueW(key,name);
        else {
            WCHAR value[MAX_PATH+3] = L"\"";
            DWORD len = GetModuleFileNameW(NULL,value+1,MAX_PATH);
            if (!len || len>=MAX_PATH) result = ERROR_INVALID_NAME;
            else {
                value[len+1] = L'"';
                value[len+2] = 0;
                result = RegSetValueExW(key,name,0,REG_SZ,(BYTE*)value,(len+3)*sizeof(WCHAR));
            }
        }
        RegCloseKey(key);
    }
    if (result!=ERROR_SUCCESS) MessageBoxW(hwnd,L"无法更改登录启动设置。",name,MB_ICONERROR);
}

static void menu(HWND hwnd) {
    POINT point;
    GetCursorPos(&point);
    WCHAR state[256] = {0};
    statusText(state);
    HMENU popup = CreatePopupMenu();
    AppendMenuW(popup,MF_GRAYED,0,state);
    AppendMenuW(popup,MF_SEPARATOR,0,NULL);
    AppendMenuW(popup,MF_STRING,1,L"打开管理页面");
    AppendMenuW(popup,MF_STRING | (atLogin()?MF_CHECKED:0),2,L"登录时自动启动");
    AppendMenuW(popup,MF_STRING,3,L"重启服务");
    AppendMenuW(popup,MF_SEPARATOR,0,NULL);
    AppendMenuW(popup,MF_STRING,4,L"退出 Orbit Core");
    SetForegroundWindow(hwnd);
    int cmd=TrackPopupMenu(popup,TPM_RETURNCMD|TPM_RIGHTBUTTON,point.x,point.y,0,hwnd,NULL);
    PostMessageW(hwnd,WM_NULL,0,0);
    DestroyMenu(popup);
    switch(cmd) {
        case 1: trayOpen(); break;
        case 2: toggle(hwnd); break;
        case 3: trayRestart(); break;
        case 4: DestroyWindow(hwnd); break;
    }
}

static LRESULT CALLBACK windowProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (taskbar && msg==taskbar) installed=FALSE;
    switch(msg) {
        case ICON_EVENT:
            if (lp==WM_LBUTTONUP) trayOpen();
            if (lp==WM_RBUTTONUP) menu(hwnd);
            return 0;
        case WM_TIMER: {
            if (!installed) installed=Shell_NotifyIconW(NIM_ADD,&icon);
            int action=trayTick();
            if (action>0) ShellExecuteW(NULL,L"open",L"http://127.0.0.1:47822/",NULL,NULL,SW_SHOWNORMAL);
            if (action<0) {
                WCHAR state[256]={0};
                statusText(state);
                MessageBoxW(hwnd,state,name,MB_ICONINFORMATION|MB_SETFOREGROUND);
            }
            return 0;
        }
        case WM_ENDSESSION:
            if (wp) trayStop();
            return 0;
        case WM_DESTROY:
            Shell_NotifyIconW(NIM_DELETE,&icon);
            KillTimer(hwnd,1);
            PostQuitMessage(0);
            return 0;
    }
    return DefWindowProcW(hwnd,msg,wp,lp);
}

void runTray(void) {
    HANDLE guard=CreateMutexW(NULL,FALSE,L"Local\\qmtdlt.Orbit.Core.Tray");
    if (!guard || GetLastError()==ERROR_ALREADY_EXISTS) {
        HWND existing=FindWindowW(L"OrbitCoreTrayWindow",name);
        if (existing) PostMessageW(existing,ICON_EVENT,0,WM_LBUTTONUP);
        return;
    }
    HINSTANCE instance=GetModuleHandleW(NULL);
    WNDCLASSW cls={0};
    cls.hInstance=instance;
    cls.lpszClassName=L"OrbitCoreTrayWindow";
    cls.lpfnWndProc=windowProc;
    RegisterClassW(&cls);
    HWND hwnd=CreateWindowExW(0,cls.lpszClassName,name,0,0,0,0,0,NULL,NULL,instance,NULL);
    if (!hwnd) return;
    taskbar=RegisterWindowMessageW(L"TaskbarCreated");
    icon.cbSize=sizeof(icon);
    icon.hWnd=hwnd;
    icon.uID=1;
    icon.uFlags=NIF_ICON|NIF_MESSAGE|NIF_TIP;
    icon.uCallbackMessage=ICON_EVENT;
    icon.hIcon=LoadIconW(instance,MAKEINTRESOURCEW(1));
    if (!icon.hIcon) icon.hIcon=LoadIconW(NULL,IDI_APPLICATION);
    lstrcpyW(icon.szTip,name);
    trayStart();
    SetTimer(hwnd,1,200,NULL);
    MSG msg;
    while(GetMessageW(&msg,NULL,0,0)>0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    trayStop();
    CloseHandle(guard);
}
