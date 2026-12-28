using System;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace AirIsland.Services
{
    public static class NativeInterop
    {
        public const int GWL_EXSTYLE = -20;
        public const int WS_EX_TRANSPARENT = 0x00000020;
        public const int WS_EX_TOOLWINDOW = 0x00000080;
        public const int WS_EX_NOACTIVATE = 0x08000000;
        public const int WM_MOUSEACTIVATE = 0x0021;
        public const int MA_NOACTIVATE = 3;

        [StructLayout(LayoutKind.Sequential)]
        public struct POINT
        {
            public int X;
            public int Y;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct SYSTEM_POWER_STATUS
        {
            public byte ACLineStatus;
            public byte BatteryFlag;
            public byte BatteryLifePercent;
            public byte SystemStatusFlag;
            public int BatteryLifeTime;
            public int BatteryFullLifeTime;
        }

        [DllImport("user32.dll", SetLastError = true)]
        public static extern int GetWindowLong(IntPtr hWnd, int nIndex);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool GetCursorPos(out POINT lpPoint);

        [DllImport("user32.dll")]
        public static extern short GetAsyncKeyState(int vKey);

        [DllImport("kernel32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool GetSystemPowerStatus(out SYSTEM_POWER_STATUS lpSystemPowerStatus);

        public const int VK_LBUTTON = 0x01;
        public const int VK_RBUTTON = 0x02;

        public static bool IsLeftMouseDown() => (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;
        public static bool IsRightMouseDown() => (GetAsyncKeyState(VK_RBUTTON) & 0x8000) != 0;

        public static void ConfigureFloatingOverlayWindow(IntPtr hwnd, bool clickThrough)
        {
            int style = GetWindowLong(hwnd, GWL_EXSTYLE);
            style |= WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
            if (clickThrough)
            {
                style |= WS_EX_TRANSPARENT;
            }
            else
            {
                style &= ~WS_EX_TRANSPARENT;
            }
            SetWindowLong(hwnd, GWL_EXSTYLE, style);
        }

        public static void SetClickThrough(IntPtr hwnd, bool clickThrough)
        {
            int style = GetWindowLong(hwnd, GWL_EXSTYLE);
            int next = clickThrough
                ? (style | WS_EX_TRANSPARENT)
                : (style & ~WS_EX_TRANSPARENT);
            if (next != style)
            {
                SetWindowLong(hwnd, GWL_EXSTYLE, next);
            }
        }

        public static void OpenWindowsClock()
        {
            try
            {
                Process.Start(new ProcessStartInfo("ms-clock:") { UseShellExecute = true });
            }
            catch
            {
                // Clock app may be uninstalled
            }
        }

        public static void RevealInExplorer(string path)
        {
            try
            {
                Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = true });
            }
            catch
            {
                // Ignore Explorer launch failure
            }
        }
    }
}
