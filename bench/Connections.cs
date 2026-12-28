// Lists the TCP connections of some programs. Used by connections.ps1.
// Written for the C# 5 compiler of Windows PowerShell.
using System;
using System.Collections.Generic;
using System.Net;
using System.Runtime.InteropServices;

public static class Connections {
  /// "pid address port" of every connection that is open or being opened.
  public static List<string> Now(HashSet<int> pids) {
    var found = new List<string>();
    Read(2, 24, pids, found);
    Read(23, 56, pids, found);
    return found;
  }

  static void Read(int family, int size, HashSet<int> pids, List<string> found) {
    int length = 0;
    GetExtendedTcpTable(IntPtr.Zero, ref length, false, family, 5, 0);
    for (var tries = 0; tries < 5; tries++) {
      length += 4096;
      var mem = Marshal.AllocHGlobal(length);
      try {
        if (GetExtendedTcpTable(mem, ref length, false, family, 5, 0) != 0) continue;
        var count = Marshal.ReadInt32(mem);
        for (var i = 0; i < count; i++) {
          var row = 4 + i * size;
          var v4 = family == 2;
          var state = Marshal.ReadInt32(mem, row + (v4 ? 0 : 48));
          var pid = Marshal.ReadInt32(mem, row + (v4 ? 20 : 52));
          if (state == 2 || !pids.Contains(pid)) continue; // 2 only listens
          var address = new byte[v4 ? 4 : 16];
          Marshal.Copy(new IntPtr(mem.ToInt64() + row + (v4 ? 12 : 24)), address, 0, address.Length);
          var port = row + (v4 ? 16 : 44);
          found.Add(pid + " " + new IPAddress(address) + " " + (Marshal.ReadByte(mem, port) * 256 + Marshal.ReadByte(mem, port + 1)));
        }
        return;
      } finally { Marshal.FreeHGlobal(mem); }
    }
  }

  [DllImport("iphlpapi.dll")] static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool sorted, int family, int kind, int reserved);
}
