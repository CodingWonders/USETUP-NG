<#
.SYNOPSIS
    Corrects the vertical movement of the mouse in VMConnect windows, where up and down are swapped for guests such as
    Windows 2000 and XP.
.DESCRIPTION
    Runs in the background with an icon in the notification area, whose menu has Exit. It only acts while a VMConnect
    window is in front and has captured the mouse (the pointer of this computer is hidden). Nothing is installed.
    VMConnect reads the raw input of the mouse, which another program cannot change or hold back. So for each vertical
    movement, two equal ones are sent the other way, which leaves one in the right direction.
.PARAMETER Stop
    Ends the helper that is running.
#>
param([switch]$Stop, [switch]$Run, [int]$TestTag = 0)
$quit = 'Local\USETUP-NG-VMConnectMouse-Quit'
if ($Stop) {
    try { $e = [Threading.EventWaitHandle]::OpenExisting($quit); [void]$e.Set(); $e.Dispose(); Write-Host 'Stopped' } catch { Write-Host 'It was not running' }
    return
}
if (-not $Run) {
    # Windows PowerShell has the Windows Forms that the code below needs, whichever PowerShell starts this script
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process $exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Run -TestTag $TestTag"
    Write-Host 'Running: see the mouse icon in the notification area. To stop it, use Exit in its menu, or -Stop'
    return
}
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing @'
using System;
using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

public class VMConnectMouse : NativeWindow
{
    [StructLayout(LayoutKind.Sequential)] struct RawDevice { public ushort Page, Usage; public uint Flags; public IntPtr Window; }
    [StructLayout(LayoutKind.Sequential)] struct MouseInput { public int Type, Pad, X, Y; public uint Data, Flags, Time; public IntPtr Extra; }
    [StructLayout(LayoutKind.Sequential)] struct MouseInput32 { public int Type, X, Y; public uint Data, Flags, Time; public IntPtr Extra; }
    [StructLayout(LayoutKind.Sequential)] struct CursorInfo { public int Size, Flags; public IntPtr Cursor; public int X, Y; }
    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterRawInputDevices(RawDevice[] devices, uint count, uint size);
    [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr input, uint command, byte[] data, ref uint size, uint headerSize);
    [DllImport("user32.dll")] static extern uint SendInput(uint count, MouseInput[] inputs, int size);
    [DllImport("user32.dll")] static extern uint SendInput(uint count, MouseInput32[] inputs, int size);
    [DllImport("user32.dll")] static extern bool GetCursorInfo(ref CursorInfo info);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);

    // Marks the movements sent from here, so that they are not corrected again
    const int Mark = 0x59464958;
    static int testTag;
    IntPtr lastWindow; bool lastIsVMConnect;

    bool Captured()
    {
        IntPtr window = GetForegroundWindow();
        if (window != lastWindow)
        {
            lastWindow = window; lastIsVMConnect = false;
            uint id; GetWindowThreadProcessId(window, out id);
            try { using (Process p = Process.GetProcessById((int)id)) lastIsVMConnect = p.ProcessName.Equals("vmconnect", StringComparison.OrdinalIgnoreCase); }
            catch (ArgumentException) { }
        }
        if (!lastIsVMConnect) return false;
        CursorInfo c = new CursorInfo(); c.Size = Marshal.SizeOf(typeof(CursorInfo));
        return GetCursorInfo(ref c) && c.Flags == 0;
    }

    static void SendTwice(int y)
    {
        if (IntPtr.Size == 8)
        {
            MouseInput m = new MouseInput(); m.Y = y; m.Flags = 1; m.Extra = (IntPtr)Mark;
            SendInput(2, new MouseInput[] { m, m }, Marshal.SizeOf(typeof(MouseInput)));
        }
        else
        {
            MouseInput32 m = new MouseInput32(); m.Y = y; m.Flags = 1; m.Extra = (IntPtr)Mark;
            SendInput(2, new MouseInput32[] { m, m }, Marshal.SizeOf(typeof(MouseInput32)));
        }
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == 0x00FF) // WM_INPUT
        {
            uint header = (uint)(8 + 2 * IntPtr.Size), size = 0;
            GetRawInputData(m.LParam, 0x10000003, null, ref size, header);
            byte[] data = new byte[size];
            if (size >= header + 24 && GetRawInputData(m.LParam, 0x10000003, data, ref size, header) != uint.MaxValue)
            {
                int o = (int)header;
                bool relative = (BitConverter.ToUInt16(data, o) & 1) == 0;
                int y = BitConverter.ToInt32(data, o + 16), extra = BitConverter.ToInt32(data, o + 20);
                // Movements of other programs have no device. They are left alone, except in a test
                bool real = BitConverter.ToInt64(data, 8) != 0 && IntPtr.Size == 8 || IntPtr.Size == 4 && BitConverter.ToInt32(data, 8) != 0;
                if (relative && y != 0 && extra != Mark && (real || testTag != 0 && extra == testTag) && Captured()) SendTwice(-y);
            }
        }
        base.WndProc(ref m);
    }

    public static void Run(string quitName, int tag)
    {
        bool isNew; testTag = tag;
        using (EventWaitHandle quit = new EventWaitHandle(false, EventResetMode.ManualReset, quitName, out isNew))
        {
            if (!isNew) return;
            VMConnectMouse window = new VMConnectMouse(); window.CreateHandle(new CreateParams());
            RawDevice d = new RawDevice(); d.Page = 1; d.Usage = 2; d.Flags = 0x100; d.Window = window.Handle; // also in the background
            if (!RegisterRawInputDevices(new RawDevice[] { d }, 1, (uint)Marshal.SizeOf(typeof(RawDevice)))) throw new System.ComponentModel.Win32Exception();
            using (NotifyIcon icon = new NotifyIcon())
            using (System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer())
            {
                icon.Icon = Icon.ExtractAssociatedIcon(Environment.ExpandEnvironmentVariables(@"%SystemRoot%\System32\main.cpl")) ?? SystemIcons.Application;
                icon.Text = "VMConnect mouse: up and down corrected";
                icon.ContextMenu = new ContextMenu(new MenuItem[] { new MenuItem("Exit", delegate { Application.ExitThread(); }) });
                icon.Visible = true;
                timer.Interval = 300; timer.Tick += delegate { if (quit.WaitOne(0)) Application.ExitThread(); }; timer.Start();
                Application.Run();
                icon.Visible = false;
            }
            window.DestroyHandle();
        }
    }
}
'@
[VMConnectMouse]::Run($quit, $TestTag)
