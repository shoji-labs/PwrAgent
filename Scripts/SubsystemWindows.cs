using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class SubsystemWindows {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int maxCount);

    // Owners of subsystem consoles: the pwsh.exe -sshs processes themselves, and Windows Terminal,
    // which Windows uses as the console host by default.
    public static readonly HashSet<uint> Targets = new HashSet<uint>();
    public static readonly HashSet<uint> TerminalPids = new HashSet<uint>();
    public static string TitleMarker = "";
    public static int Hidden;

    static bool Hide(IntPtr hWnd, IntPtr lParam) {
        uint pid;
        GetWindowThreadProcessId(hWnd, out pid);
        if (!IsWindowVisible(hWnd)) return true;
        bool hide = Targets.Contains(pid);
        if (!hide && TerminalPids.Contains(pid)) {
            var text = new StringBuilder(512);
            GetWindowText(hWnd, text, text.Capacity);
            hide = TitleMarker.Length > 0 && text.ToString().EndsWith(TitleMarker, StringComparison.OrdinalIgnoreCase);
        }
        if (hide) {
            ShowWindow(hWnd, 0);
            Hidden++;
        }
        return true;
    }

    public static void Run() {
        EnumWindows(Hide, IntPtr.Zero);
    }
}
