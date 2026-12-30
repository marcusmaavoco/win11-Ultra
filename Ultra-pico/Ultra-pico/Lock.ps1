# copied from Ultra.ps1 by the build
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public static class UltraLock {
    delegate IntPtr Proc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, Proc p, IntPtr mod, uint thread);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("kernel32.dll", CharSet = CharSet.Auto)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll", EntryPoint = "GetWindowThreadProcessId")] static extern uint WindowProcess(IntPtr h, out uint pid);

    // taskbars of all screens; Explorer creates new ones when it restarts, so this is repeated
    public static void Taskbar(bool show) {
        foreach (string cls in new[] { "Shell_TrayWnd", "Shell_SecondaryTrayWnd" }) {
            IntPtr h = IntPtr.Zero;
            while ((h = FindWindowEx(IntPtr.Zero, h, cls, null)) != IntPtr.Zero) ShowWindow(h, show ? 5 : 0);
        }
    }
    // put the window on top and take the focus back, which also closes an open Start menu
    public static void Front(IntPtr window) {
        SetWindowPos(window, (IntPtr)(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0040);
        IntPtr current = GetForegroundWindow();
        if (current == window) return;
        // an open Start menu or search box sits above every window: close it with Esc
        uint pid; WindowProcess(current, out pid);
        try {
            string name = Process.GetProcessById((int)pid).ProcessName;
            if (name == "StartMenuExperienceHost" || name == "SearchHost" || name == "SearchApp") {
                keybd_event(0x1B, 0, 0, UIntPtr.Zero); keybd_event(0x1B, 0, 2, UIntPtr.Zero);
            }
        } catch (ArgumentException) { }
        uint other = GetWindowThreadProcessId(current, IntPtr.Zero), me = GetCurrentThreadId();
        // Windows only lets a process take the focus after input of its own: tap Alt
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);
        if (other != me) AttachThreadInput(me, other, true);
        SetForegroundWindow(window);
        if (other != me) AttachThreadInput(me, other, false);
    }
    static IntPtr hook = IntPtr.Zero;
    static Proc proc = Callback;
    public static bool UnlockRequested;
    static bool Down(Keys k) { return (GetAsyncKeyState((int)k) & 0x8000) != 0; }
    static IntPtr Callback(int code, IntPtr w, IntPtr l) {
        if (code >= 0) {
            Keys key = (Keys)Marshal.ReadInt32(l);
            bool alt = (Marshal.ReadInt32(l, 8) & 0x20) != 0;
            bool ctrl = Down(Keys.ControlKey);
            if (key == Keys.U && ctrl && alt && Down(Keys.ShiftKey)) { UnlockRequested = true; return (IntPtr)1; }
            if (key == Keys.LWin || key == Keys.RWin ||
                (alt && (key == Keys.Tab || key == Keys.Escape || key == Keys.F4)) ||
                (ctrl && key == Keys.Escape)) return (IntPtr)1;
        }
        return CallNextHookEx(hook, code, w, l);
    }
    public static void On() {
        if (hook != IntPtr.Zero) return;
        using (var m = Process.GetCurrentProcess().MainModule)
            hook = SetWindowsHookEx(13, proc, GetModuleHandle(m.ModuleName), 0);
    }
    public static void Off() {
        if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
    }
}
'@
