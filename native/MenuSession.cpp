// Bridge the Steam-launched title screen to the same private environment used
// by Client.ps1, including the native voxel reader. Called on a menu click.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <objbase.h>
#include <cstdlib>
#include <cwchar>
#include <filesystem>
#include <fstream>
#include <string>

namespace {
namespace fs = std::filesystem;
bool prepare(bool host) {
    const wchar_t* local = _wgetenv(L"LOCALAPPDATA");
    if (!local || !*local) return false;
    const fs::path base = fs::path(local) / L"HydroMultiplayer";
    if (!fs::is_regular_file(base / L"FriendBackend" / L"StartFriend.cmd")) return false;
    HMODULE module{};
    wchar_t path[32768]{};
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            reinterpret_cast<LPCWSTR>(&prepare), &module)) return false;
    DWORD length=GetModuleFileNameW(module,path,32768);
    if (!length || length==32768) return false;
    const fs::path scripts=fs::path(path).parent_path();
    static const bool stock = !_wgetenv(L"HYDRONEER_DIAGNOSTICS_DIR");
    fs::path folder;
    if (stock) {
        GUID guid{};
        wchar_t id[39]{};
        if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid,id,39)) return false;
        std::wstring nonce;
        for (wchar_t c : std::wstring(id)) if (iswxdigit(c)) nonce+=static_cast<wchar_t>(towlower(c));
        folder=base / L"Clients" / nonce;
        if (!fs::create_directories(folder)) return false;
        FILETIME birth,exit,kernel,user;
        if (!GetProcessTimes(GetCurrentProcess(),&birth,&exit,&kernel,&user)) return false;
        std::ofstream record(folder / L"process.txt");
        record << GetCurrentProcessId() << ' ' << ((static_cast<unsigned long long>(birth.dwHighDateTime)<<32) | birth.dwLowDateTime);
        record.close();
        if (!record || _wputenv_s(L"HYDRONEER_DIAGNOSTICS_DIR",folder.c_str()) ||
            _wputenv_s(L"HYDRONEER_FRIEND_STOCK",L"1")) return false;
    } else {
        const wchar_t* managed=_wgetenv(L"HYDRONEER_DIAGNOSTICS_DIR");
        if (!managed) return false;
        folder=managed;
    }
    const std::wstring nonce=folder.filename().wstring();
    if (nonce.size()!=32 || nonce.find_first_not_of(L"0123456789abcdefABCDEF")!=std::wstring::npos ||
        !fs::equivalent(folder.parent_path(),base / L"Clients") ||
        _wputenv_s(L"HYDRONEER_MOD_SCRIPTS",scripts.c_str())) return false;
    wchar_t sys[MAX_PATH]{};
    if (!GetSystemDirectoryW(sys,MAX_PATH)) return false;
    const auto cmd=fs::path(sys)/L"cmd.exe";
    std::wstring args=L"cmd.exe /d /s /c \"\"%LOCALAPPDATA%\\HydroMultiplayer\\FriendBackend\\StartFriend.cmd\" ";
    args+=(host?L"host ":L"join ")+nonce+L"\"";
    STARTUPINFOW si{sizeof(si)};
    si.dwFlags=STARTF_USESHOWWINDOW;
    si.wShowWindow=SW_HIDE;
    PROCESS_INFORMATION pi{};
    if (!CreateProcessW(cmd.c_str(),args.data(),nullptr,nullptr,FALSE,CREATE_NO_WINDOW,nullptr,nullptr,&si,&pi)) return false;
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return true;
}
int launch(bool host) {
    bool started=false;
    try { started=prepare(host); } catch (...) {}
    _wputenv_s(L"HYDRONEER_MENU_STARTED",started?L"1":L"0");
    return 0;
}
}
extern "C" __declspec(dllexport) int host_menu(void*) { return launch(true); }
extern "C" __declspec(dllexport) int join_menu(void*) { return launch(false); }
extern "C" __declspec(dllexport) int host_seat(void*) { _wputenv_s(L"HYDRONEER_PLAY_SEAT",L"A"); return 0; }
extern "C" __declspec(dllexport) int guest_seat(void*) { _wputenv_s(L"HYDRONEER_PLAY_SEAT",L"B"); return 0; }

// Copy the host's current private invitation without opening another window.
extern "C" __declspec(dllexport) int copy_invite(void*) {
    _wputenv_s(L"HYDRONEER_INVITE_COPIED", L"0");
    try {
        const wchar_t* folder = _wgetenv(L"HYDRONEER_DIAGNOSTICS_DIR");
        if (!folder || !*folder) return 0;
        std::ifstream file(std::filesystem::path(folder) / L"friend-share.txt", std::ios::binary);
        char buffer[129]{};
        file.getline(buffer, sizeof(buffer));
        const std::string code(buffer);
        if (!file || code.size() < 84 || code.find_first_not_of(
                "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_") != std::string::npos) return 0;
        const std::wstring text(code.begin(), code.end());
        const auto size = (text.size() + 1) * sizeof(wchar_t);
        HGLOBAL data = GlobalAlloc(GMEM_MOVEABLE, size);
        if (!data) return 0;
        if (void* dest = GlobalLock(data)) {
            CopyMemory(dest, text.c_str(), size);
            GlobalUnlock(data);
            if (OpenClipboard(GetActiveWindow())) {
                if (EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, data)) data = nullptr;
                CloseClipboard();
            }
        }
        if (data) GlobalFree(data);
        else _wputenv_s(L"HYDRONEER_INVITE_COPIED", L"1");
    } catch (...) {}
    return 0;
}
