// Runs a program on a desktop of its own that is never shown, and watches its window.
// Used by apps.ps1. Written for the C# 5 compiler of Windows PowerShell.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;

public sealed class Sample {
  public double Ms; public int Width, Height; public byte[] Dots;
}

public sealed class HiddenApp : IDisposable {
  const string DesktopName = "TailleafBench";
  static IntPtr desktop;
  IntPtr job, process;
  readonly Stopwatch clock = new Stopwatch();
  public readonly List<Sample> Samples = new List<Sample>();
  public double FirstWindowMs = -1;
  public string Title = "";
  Bitmap last;
  IntPtr window;

  bool hidden = true;

  public static HiddenApp Start(string exe, string arguments, string folder) {
    return Start(exe, arguments, folder, true);
  }

  /// Without a hidden desktop the program must keep its own window out of sight.
  public static HiddenApp Start(string exe, string arguments, string folder, bool hidden) {
    if (hidden && desktop == IntPtr.Zero) {
      desktop = CreateDesktop(DesktopName, null, IntPtr.Zero, 0, 0x10000000, IntPtr.Zero);
      if (desktop == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
    }
    var app = new HiddenApp(); app.hidden = hidden;
    app.job = CreateJobObject(IntPtr.Zero, null);
    var si = new STARTUPINFO(); si.cb = Marshal.SizeOf(typeof(STARTUPINFO)); if (hidden) si.lpDesktop = DesktopName;
    PROCESS_INFORMATION pi;
    // Suspended until it is in the job, so that every process it starts is counted and stopped.
    var line = new System.Text.StringBuilder("\"" + exe + "\" " + arguments);
    if (!CreateProcess(exe, line, IntPtr.Zero, IntPtr.Zero, false, 4, IntPtr.Zero, folder, ref si, out pi))
      throw new System.ComponentModel.Win32Exception();
    if (!AssignProcessToJobObject(app.job, pi.hProcess)) {
      TerminateProcess(pi.hProcess, 1); throw new System.ComponentModel.Win32Exception();
    }
    app.process = pi.hProcess;
    app.clock.Start();
    ResumeThread(pi.hThread); CloseHandle(pi.hThread);
    return app;
  }

  public int[] Processes() {
    var size = 8 + IntPtr.Size * 512; var mem = Marshal.AllocHGlobal(size);
    try {
      int got;
      if (!QueryInformationJobObject(job, 3, mem, size, out got)) return new int[0];
      var n = Marshal.ReadInt32(mem, 4); var ids = new int[n];
      for (var i = 0; i < n; i++) ids[i] = (int)Marshal.ReadIntPtr(mem, 8 + i * IntPtr.Size).ToInt64();
      return ids;
    } finally { Marshal.FreeHGlobal(mem); }
  }

  /// Processor time of all processes, ended ones included.
  public double CpuMs() {
    var mem = Marshal.AllocHGlobal(48);
    try { int got; QueryInformationJobObject(job, 1, mem, 48, out got);
      return (Marshal.ReadInt64(mem, 0) + Marshal.ReadInt64(mem, 8)) / 10000.0; }
    finally { Marshal.FreeHGlobal(mem); }
  }

  /// Takes pictures for the given time.
  public void Watch(int forMs, int everyMs) {
    Exception problem = null;
    var thread = new Thread(delegate() {
      try {
        if (hidden && !SetThreadDesktop(desktop)) throw new System.ComponentModel.Win32Exception();
        SetThreadDpiAwarenessContext(new IntPtr(-4));
        var end = clock.Elapsed.TotalMilliseconds + forMs;
        while (clock.Elapsed.TotalMilliseconds < end) {
          var begun = clock.Elapsed.TotalMilliseconds;
          Look();
          var rest = everyMs - (int)(clock.Elapsed.TotalMilliseconds - begun);
          if (rest > 0) Thread.Sleep(rest);
        }
      } catch (Exception e) { problem = e; }
    });
    thread.Start(); thread.Join();
    if (problem != null) throw problem;
  }

  void Look() {
    var ids = new HashSet<int>(Processes()); var best = IntPtr.Zero; var area = 0; var box = new RECT();
    EnumDesktopWindows(hidden ? desktop : IntPtr.Zero, delegate(IntPtr h, IntPtr l) {
      int pid; GetWindowThreadProcessId(h, out pid); RECT r;
      if (ids.Contains(pid) && IsWindowVisible(h) && GetWindowRect(h, out r)) {
        var a = (r.R - r.L) * (r.B - r.T);
        if (a > area && r.R - r.L > 200 && r.B - r.T > 150) { best = h; area = a; box = r; }
      }
      return true;
    }, IntPtr.Zero);
    if (best == IntPtr.Zero) return;
    window = best;
    if (FirstWindowMs < 0) FirstWindowMs = clock.Elapsed.TotalMilliseconds;
    int w = box.R - box.L, t = box.B - box.T;
    var b = new Bitmap(w, t, PixelFormat.Format32bppRgb);
    using (var g = Graphics.FromImage(b)) { var dc = g.GetHdc(); PrintWindow(best, dc, 2); g.ReleaseHdc(dc); }
    var at = clock.Elapsed.TotalMilliseconds;
    var data = b.LockBits(new Rectangle(0, 0, w, t), ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
    int cols = w / 4, rows = t / 4; var dots = new byte[cols * rows];
    for (var y = 0; y < rows; y++) for (var x = 0; x < cols; x++)
      dots[y * cols + x] = Marshal.ReadByte(data.Scan0, y * 4 * data.Stride + x * 16 + 1);
    b.UnlockBits(data);
    Samples.Add(new Sample { Ms = at, Width = w, Height = t, Dots = dots });
    if (last != null) last.Dispose(); last = b;
    var s = new System.Text.StringBuilder(300); GetWindowText(best, s, 300); Title = s.ToString();
  }

  /// When the window first looked as it does at the end, and stayed that way.
  /// Up to [part] of the picture may differ, for a blinking cursor.
  public double ReadyMs(double part) {
    if (Samples.Count == 0) return -1;
    var end = Samples[Samples.Count - 1]; var ready = -1.0;
    for (var i = Samples.Count - 1; i >= 0; i--) {
      var s = Samples[i];
      if (s.Width != end.Width || s.Height != end.Height) break;
      var off = 0;
      for (var k = 0; k < s.Dots.Length; k++) if (Math.Abs(s.Dots[k] - end.Dots[k]) > 16) off++;
      if (off > part * s.Dots.Length) break;
      ready = s.Ms;
    }
    return ready;
  }

  public int Shades() {
    if (Samples.Count == 0) return 0;
    return new HashSet<byte>(Samples[Samples.Count - 1].Dots).Count;
  }

  public void SavePicture(string path) { if (last != null) last.Save(path, ImageFormat.Png); }

  /// Closes the window as a person would and gives the program time to finish.
  public bool Close(int waitMs) {
    if (window != IntPtr.Zero) PostMessage(window, 0x10, IntPtr.Zero, IntPtr.Zero);
    var end = clock.Elapsed.TotalMilliseconds + waitMs;
    while (clock.Elapsed.TotalMilliseconds < end) { if (Processes().Length == 0) return true; Thread.Sleep(50); }
    return false;
  }

  /// Stops this program and everything it started, and nothing else.
  public void Dispose() {
    if (job != IntPtr.Zero) { TerminateJobObject(job, 0); WaitForSingleObject(process, 5000); CloseHandle(process); CloseHandle(job); job = IntPtr.Zero; }
    if (last != null) { last.Dispose(); last = null; }
  }

  delegate bool WindowSeen(IntPtr h, IntPtr l);
  struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct STARTUPINFO {
    public int cb; public string lpReserved, lpDesktop, lpTitle; public int x, y, w, h, cx, cy, fill, flags;
    public short show, cb2; public IntPtr r2, i, o, e; }
  struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int pid, tid; }
  [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateDesktop(string n, string d, IntPtr m, int f, uint a, IntPtr s);
  [DllImport("user32.dll", SetLastError = true)] static extern bool SetThreadDesktop(IntPtr d);
  [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
  [DllImport("user32.dll")] static extern bool EnumDesktopWindows(IntPtr d, WindowSeen c, IntPtr l);
  [DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr h, out int p);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr h, IntPtr dc, uint f);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool CreateProcess(string e, System.Text.StringBuilder c, IntPtr a, IntPtr b, bool i, uint f, IntPtr env, string dir, ref STARTUPINFO s, out PROCESS_INFORMATION p);
  [DllImport("kernel32.dll")] static extern uint ResumeThread(IntPtr h);
  [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr h, uint c);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr a, string n);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr j, IntPtr p);
  [DllImport("kernel32.dll")] static extern bool TerminateJobObject(IntPtr j, uint c);
  [DllImport("kernel32.dll")] static extern bool QueryInformationJobObject(IntPtr j, int c, IntPtr m, int n, out int got);
}
