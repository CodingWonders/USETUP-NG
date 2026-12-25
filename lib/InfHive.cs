// Builds offline registry hives from setup INF files (AddReg sections), the way text-mode setup does.
// Kept to C# 5 syntax so that Windows PowerShell 5.1 (Add-Type) can compile it.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public static class InfHive
{
    // Predefined keys are sign-extended handles on 64-bit Windows
    static readonly UIntPtr HKLM = new UIntPtr(unchecked((ulong)(long)(int)0x80000002));
    static readonly UIntPtr HKCU = new UIntPtr(unchecked((ulong)(long)(int)0x80000001));
    const int KEY_ALL_ACCESS = 0xF003F;
    const int REG_STANDARD_FORMAT = 1;

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegCreateKeyEx(UIntPtr hKey, string subKey, int reserved, string cls, int options, int sam, IntPtr sec, out UIntPtr result, out int disposition);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegOpenKeyEx(UIntPtr hKey, string subKey, int options, int sam, out UIntPtr result);
    [DllImport("advapi32.dll")]
    static extern int RegCloseKey(UIntPtr hKey);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegSetValueEx(UIntPtr hKey, string name, int reserved, int type, byte[] data, int size);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegQueryValueEx(UIntPtr hKey, string name, IntPtr reserved, out int type, byte[] data, ref int size);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegDeleteValue(UIntPtr hKey, string name);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegDeleteTree(UIntPtr hKey, string subKey);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegLoadKey(UIntPtr hKey, string subKey, string file);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegUnLoadKey(UIntPtr hKey, string subKey);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegSaveKeyEx(UIntPtr hKey, string file, IntPtr sec, int flags);

    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool OpenProcessToken(IntPtr process, int access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool LookupPrivilegeValue(string system, string name, out long luid);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TokenPrivilege state, int len, IntPtr prev, IntPtr retLen);
    [DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentProcess();

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct TokenPrivilege { public int Count; public long Luid; public int Attributes; }

    static void Check(int rc, string what)
    {
        if (rc != 0) throw new Win32Exception(rc, what + " failed with error " + rc);
    }

    public static void EnablePrivileges()
    {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) throw new Win32Exception();
        foreach (string name in new string[] { "SeBackupPrivilege", "SeRestorePrivilege" })
        {
            TokenPrivilege tp = new TokenPrivilege();
            tp.Count = 1;
            tp.Attributes = 2;
            if (!LookupPrivilegeValue(null, name, out tp.Luid)) throw new Win32Exception();
            if (!AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero)) throw new Win32Exception();
        }
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegLoadAppKey(string file, out UIntPtr key, int sam, int options, int reserved);

    // Open hives, by name (SYSTEM, SOFTWARE, DEFAULT). They are private application hives, never mounted under HKLM
    public static Dictionary<string, UIntPtr> Roots = new Dictionary<string, UIntPtr>(StringComparer.OrdinalIgnoreCase);

    // Creates a new, empty hive file and opens it
    public static void OpenHive(string hive, string path)
    {
        if (File.Exists(path)) File.Delete(path);
        UIntPtr key;
        Check(RegLoadAppKey(path, out key, KEY_ALL_ACCESS, 0, 0), "RegLoadAppKey " + path);
        Roots[hive] = key;
        if (Trace != null) Trace("New hive " + hive + " in " + path);
    }

    // Opens an existing hive file to change it
    public static void OpenExistingHive(string hive, string path)
    {
        UIntPtr key;
        Check(RegLoadAppKey(path, out key, KEY_ALL_ACCESS, 0, 0), "RegLoadAppKey " + path);
        Roots[hive] = key;
    }

    // Saves an open hive in the standard format (readable by Windows 2000 and XP)
    public static void SaveHive(string hive, string path)
    {
        if (File.Exists(path)) File.Delete(path);
        Check(RegSaveKeyEx(Roots[hive], path, IntPtr.Zero, REG_STANDARD_FORMAT), "RegSaveKeyEx " + path);
        if (Trace != null) Trace("Saved hive " + hive + " to " + path + " (" + new FileInfo(path).Length + " bytes)");
    }

    public static void CloseHive(string hive)
    {
        UIntPtr key;
        if (Roots.TryGetValue(hive, out key)) { RegCloseKey(key); Roots.Remove(hive); }
    }

    // Writes an empty hive in the standard format
    public static void SaveEmptyHive(string path, string tempPath)
    {
        OpenHive("EMPTY", tempPath);
        try { SaveHive("EMPTY", path); }
        finally { CloseHive("EMPTY"); }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr LoadLibraryEx(string path, IntPtr reserved, uint flags);
    [DllImport("kernel32.dll")] static extern bool FreeLibrary(IntPtr module);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern uint FormatMessage(uint flags, IntPtr module, uint id, uint language, StringBuilder text, uint size, IntPtr arguments);

    // Texts of the messages of a DLL with these numbers. The DLL is only read, and not run
    public static Dictionary<uint, string> GetDllMessages(string path, uint first, uint last)
    {
        Dictionary<uint, string> messages = new Dictionary<uint, string>();
        IntPtr module = LoadLibraryEx(path, IntPtr.Zero, 2); // LOAD_LIBRARY_AS_DATAFILE
        if (module == IntPtr.Zero) return messages;
        try
        {
            StringBuilder text = new StringBuilder(4096);
            for (uint id = first; id <= last; id++)
            {
                text.Length = 0;
                if (FormatMessage(0xA00, module, id, 0, text, (uint)text.Capacity, IntPtr.Zero) != 0) messages[id] = text.ToString().Trim(); // FROM_HMODULE | IGNORE_INSERTS
            }
        }
        finally { FreeLibrary(module); }
        return messages;
    }

    // Called with a line about each change, if it is set (-DebugLog)
    public static Action<string> Trace;

    static string Describe(int type, byte[] data)
    {
        string text;
        if (type == 1 || type == 2) text = Encoding.Unicode.GetString(data).TrimEnd('\0');
        else if (type == 7) text = Encoding.Unicode.GetString(data).TrimEnd('\0').Replace("\0", " | ");
        else if (type == 4 && data.Length == 4) text = "0x" + BitConverter.ToUInt32(data, 0).ToString("x");
        else text = BitConverter.ToString(data, 0, Math.Min(data.Length, 32)).Replace('-', ' ') + (data.Length > 32 ? "... (" + data.Length + " bytes)" : "");
        string[] names = { "NONE", "SZ", "EXPAND_SZ", "BINARY", "DWORD", "DWORD_BE", "LINK", "MULTI_SZ" };
        return "REG_" + (type >= 0 && type < names.Length ? names[type] : type.ToString()) + " " + text;
    }

    static void TraceValue(string what, string hive, string path, string name, string data)
    {
        if (Trace != null) Trace(what + " " + hive + "\\" + path + " [" + (string.IsNullOrEmpty(name) ? "default" : name) + "]" + (data == null ? "" : " = " + data));
    }

    public static int Applied, Skipped, Errors;
    public static List<string> ErrorLines = new List<string>();

    // Encoding of INF files without a byte order mark: the ANSI code page of the Windows being installed, not the one of
    // this computer (Encoding.Default is also UTF-8 on PowerShell 7)
    public static Encoding InfEncoding = Encoding.GetEncoding(28591);

    // The counters are static, so they have to be cleared before each installation in the same session
    public static void ResetCounters()
    {
        Applied = 0; Skipped = 0; Errors = 0;
        ErrorLines.Clear();
    }

    // Maps an INF root and subkey to a path under HKLM where the hive is loaded. Returns null if the root is not built
    static string MapKey(string root, string subKey)
    {
        string r = root.ToUpperInvariant();
        string hive = null;
        string rest = subKey;
        if (r == "HKLM" || r == "HKEY_LOCAL_MACHINE")
        {
            int slash = subKey.IndexOf('\\');
            string first = slash < 0 ? subKey : subKey.Substring(0, slash);
            rest = slash < 0 ? "" : subKey.Substring(slash + 1);
            if (first.Equals("SYSTEM", StringComparison.OrdinalIgnoreCase))
            {
                hive = "SYSTEM";
                if (rest.StartsWith("CurrentControlSet", StringComparison.OrdinalIgnoreCase))
                    rest = "ControlSet001" + rest.Substring("CurrentControlSet".Length);
            }
            else if (first.Equals("SOFTWARE", StringComparison.OrdinalIgnoreCase)) hive = "SOFTWARE";
            else return null;
        }
        else if (r == "HKCR" || r == "HKEY_CLASSES_ROOT")
        {
            hive = "SOFTWARE";
            rest = subKey.Length == 0 ? "Classes" : "Classes\\" + subKey;
        }
        else if (r == "HKR")
        {
            // hiveusd.inf: entries relative to the userdiff hive
            hive = "USERDIFF";
        }
        else if (r == "HKCU" || r == "HKEY_CURRENT_USER")
        {
            hive = "DEFAULT";
        }
        else if (r == "HKU" || r == "HKEY_USERS")
        {
            if (subKey.StartsWith(".DEFAULT", StringComparison.OrdinalIgnoreCase))
            {
                hive = "DEFAULT";
                rest = subKey.Length > 8 ? subKey.Substring(9) : "";
            }
            else return null;
        }
        else return null;

        if (!Roots.ContainsKey(hive)) return null;
        return hive + "|" + rest;
    }

    // Splits an INF line in fields: commas outside quotes separate fields, quotes are removed, "" is a quote, ; starts a comment
    static List<string> SplitFields(string line, out List<bool> quoted)
    {
        List<string> fields = new List<string>();
        quoted = new List<bool>();
        StringBuilder current = new StringBuilder();
        bool inQuotes = false, wasQuoted = false;
        for (int i = 0; i < line.Length; i++)
        {
            char c = line[i];
            if (inQuotes)
            {
                if (c == '"')
                {
                    if (i + 1 < line.Length && line[i + 1] == '"') { current.Append('"'); i++; }
                    else inQuotes = false;
                }
                else current.Append(c);
            }
            else if (c == '"')
            {
                // Spaces around the quotes are not part of the field (HKLM, "Software\...")
                if (!wasQuoted && current.ToString().Trim().Length == 0) current.Length = 0;
                inQuotes = true; wasQuoted = true;
            }
            else if (c == ',') { fields.Add(wasQuoted ? current.ToString() : current.ToString().Trim()); quoted.Add(wasQuoted); current.Length = 0; wasQuoted = false; }
            else if (c == ';') break;
            else if (!wasQuoted || !char.IsWhiteSpace(c)) current.Append(c);
        }
        fields.Add(wasQuoted ? current.ToString() : current.ToString().Trim());
        quoted.Add(wasQuoted);
        return fields;
    }

    static string Substitute(string value, Dictionary<string, string> strings)
    {
        if (value.IndexOf('%') < 0) return value;
        StringBuilder sb = new StringBuilder();
        int i = 0;
        while (i < value.Length)
        {
            int start = value.IndexOf('%', i);
            if (start < 0) { sb.Append(value.Substring(i)); break; }
            int end = value.IndexOf('%', start + 1);
            if (end < 0) { sb.Append(value.Substring(i)); break; }
            sb.Append(value.Substring(i, start - i));
            string name = value.Substring(start + 1, end - start - 1);
            string replacement;
            if (name.Length == 0) sb.Append('%');
            else if (strings.TryGetValue(name, out replacement)) sb.Append(replacement);
            else sb.Append('%').Append(name).Append('%');
            i = end + 1;
        }
        return sb.ToString();
    }

    // Reads the sections of an INF file. Section names are case-insensitive and repeated sections are merged
    static Dictionary<string, List<string>> ReadInf(string path)
    {
        Dictionary<string, List<string>> sections = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
        List<string> current = null;
        string pending = null;
        foreach (string raw in File.ReadAllLines(path, InfEncoding))
        {
            string line = raw.TrimEnd();
            if (pending != null)
            {
                // Some files end their lines with CR CR LF, which reads as an empty line after each one: the entry goes on after it
                string next = line.TrimStart();
                if (next.Length == 0) continue;
                // A continuation followed by a new registry entry or section is a stray backslash: keep both lines apart
                if (next.StartsWith("[") || next.StartsWith("HK", StringComparison.OrdinalIgnoreCase)) { if (current != null) current.Add(pending.Trim()); }
                else line = pending + line.TrimStart();
                pending = null;
            }
            if (line.EndsWith("\\") && !line.TrimStart().StartsWith(";")) { pending = line.Substring(0, line.Length - 1); continue; }
            string trimmed = line.Trim();
            if (trimmed.Length == 0 || trimmed.StartsWith(";")) continue;
            if (trimmed.StartsWith("[") && trimmed.IndexOf(']') > 0)
            {
                string name = trimmed.Substring(1, trimmed.IndexOf(']') - 1).Trim();
                if (!sections.TryGetValue(name, out current)) { current = new List<string>(); sections[name] = current; }
                continue;
            }
            if (current != null) current.Add(trimmed);
        }
        return sections;
    }

    static uint ParseNumber(string s)
    {
        s = s.Trim();
        if (s.Length == 0) return 0;
        if (s.StartsWith("0x", StringComparison.OrdinalIgnoreCase)) return Convert.ToUInt32(s.Substring(2), 16);
        long value;
        if (long.TryParse(s, out value)) return unchecked((uint)value);
        // Some entries give bare hexadecimal numbers (for example, Tag values a and b)
        return Convert.ToUInt32(s, 16);
    }

    static byte[] Unicode(string s) { return Encoding.Unicode.GetBytes(s + "\0"); }

    // Applies one AddReg section of an INF file to the loaded hives
    public static void ApplyInf(string infPath, string sectionName)
    {
        Dictionary<string, List<string>> sections = ReadInf(infPath);
        Dictionary<string, string> strings = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        List<string> stringLines;
        if (sections.TryGetValue("Strings", out stringLines))
        {
            foreach (string l in stringLines)
            {
                int eq = l.IndexOf('=');
                if (eq <= 0) continue;
                List<bool> q;
                List<string> v = SplitFields(l.Substring(eq + 1), out q);
                strings[l.Substring(0, eq).Trim()] = v.Count > 0 ? v[0] : "";
            }
        }
        List<string> lines;
        if (!sections.TryGetValue(sectionName, out lines)) throw new InvalidDataException("Section " + sectionName + " not found in " + infPath);

        foreach (string line in lines)
        {
            try { ApplyLine(line, strings); }
            catch (Exception ex)
            {
                Errors++;
                if (ErrorLines.Count < 50) ErrorLines.Add(Path.GetFileName(infPath) + ": " + line + " => " + ex.Message);
            }
        }
    }

    static void ApplyLine(string line, Dictionary<string, string> strings)
    {
        List<bool> quoted;
        List<string> f = SplitFields(line, out quoted);
        for (int i = 0; i < f.Count; i++) f[i] = Substitute(f[i], strings);
        // Data cut off from its entry must not go unnoticed
        if (!f[0].StartsWith("HK", StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Not a registry entry");
        string target = f.Count < 2 ? null : MapKey(f[0], f[1]);
        if (target == null) { Skipped++; if (Trace != null) Trace("Skipped " + line); return; }

        int bar = target.IndexOf('|');
        string hiveName = target.Substring(0, bar);
        target = target.Substring(bar + 1);
        UIntPtr key; int disp;
        Check(RegCreateKeyEx(Roots[hiveName], target, 0, null, 0, KEY_ALL_ACCESS, IntPtr.Zero, out key, out disp), "RegCreateKeyEx " + hiveName + "\\" + target);
        try
        {
            string valueName = f.Count > 2 ? f[2] : "";
            if (valueName.Length == 0 && !(f.Count > 2 && quoted[2])) valueName = null;
            // Flags that are not a number (the media has a few, such as REG_DWORD) count as 0, a string, as in text-mode setup
            uint flags = 0;
            if (f.Count > 3) { try { flags = ParseNumber(f[3]); } catch (FormatException) { } }

            if ((flags & 0x10) != 0) { Applied++; if (Trace != null) Trace("Key " + hiveName + "\\" + target); return; } // FLG_ADDREG_KEYONLY
            if ((flags & 0x4) != 0) { RegDeleteValue(key, valueName); Applied++; TraceValue("Delete", hiveName, target, valueName, null); return; } // FLG_ADDREG_DELVAL

            int existingType; int existingSize = 0;
            bool exists = RegQueryValueEx(key, valueName, IntPtr.Zero, out existingType, null, ref existingSize) == 0;
            if ((flags & 0x2) != 0 && exists) { Applied++; TraceValue("Keep", hiveName, target, valueName, null); return; } // FLG_ADDREG_NOCLOBBER
            // FLG_ADDREG_OVERWRITEONLY (0x20) is ignored, as text-mode setup does: XP sets the start type of WS2IFSL that way

            List<string> data = f.Count > 4 ? f.GetRange(4, f.Count - 4) : new List<string>();
            uint typeBits = flags & 0xFFFF0001;
            int regType; byte[] bytes;

            if (typeBits == 0x00000000) { regType = 1; bytes = Unicode(data.Count > 0 ? data[0] : ""); }
            else if (typeBits == 0x00020000) { regType = 2; bytes = Unicode(data.Count > 0 ? data[0] : ""); }
            else if (typeBits == 0x00010000)
            {
                regType = 7;
                List<string> items = new List<string>();
                if ((flags & 0x8) != 0 && exists && existingType == 7)              // FLG_ADDREG_APPEND
                {
                    byte[] old = new byte[existingSize];
                    int size = existingSize;
                    RegQueryValueEx(key, valueName, IntPtr.Zero, out existingType, old, ref size);
                    foreach (string s in Encoding.Unicode.GetString(old, 0, size).Split('\0')) if (s.Length > 0) items.Add(s);
                }
                // Only appending skips the items already there: a plain list may repeat them (Time Zones\IndexMapping does)
                foreach (string s in data) if (s.Length > 0 && ((flags & 0x8) == 0 || !items.Contains(s))) items.Add(s);
                StringBuilder sb = new StringBuilder();
                foreach (string s in items) sb.Append(s).Append('\0');
                sb.Append('\0');
                bytes = Encoding.Unicode.GetBytes(sb.ToString());
            }
            else if (typeBits == 0x00010001)
            {
                regType = 4;
                if (data.Count > 1)
                {
                    bytes = new byte[4];
                    for (int i = 0; i < 4 && i < data.Count; i++) bytes[i] = Convert.ToByte(data[i].Trim(), 16);
                }
                else bytes = BitConverter.GetBytes(data.Count > 0 ? ParseNumber(data[0]) : 0u);
            }
            else if (typeBits == 0x00020001) { regType = 0; bytes = HexBytes(data); }
            else if ((flags & 0x1) != 0) { regType = (int)(flags >> 16); if (regType == 0) regType = 3; bytes = HexBytes(data); }
            else { regType = 1; bytes = Unicode(data.Count > 0 ? data[0] : ""); }

            Check(RegSetValueEx(key, valueName, 0, regType, bytes, bytes.Length), "RegSetValueEx " + target + "\\" + valueName);
            Applied++;
            if (Trace != null) TraceValue("Set", hiveName, target, valueName, Describe(regType, bytes));
        }
        finally { RegCloseKey(key); }
    }

    static byte[] HexBytes(List<string> data)
    {
        List<byte> b = new List<byte>();
        foreach (string s in data)
        {
            string t = s.Trim();
            if (t.Length == 0) continue;
            b.Add(Convert.ToByte(t, 16));
        }
        return b.ToArray();
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegEnumKeyEx(UIntPtr hKey, int index, StringBuilder name, ref int nameLen, IntPtr reserved, IntPtr cls, IntPtr clsLen, IntPtr lastWrite);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegEnumValue(UIntPtr hKey, int index, StringBuilder name, ref int nameLen, IntPtr reserved, out int type, byte[] data, ref int dataLen);

    // Copies a key tree from one open hive to another. Existing values are kept (only missing keys and values are added)
    public static int CopyTreeMissing(string srcHive, string srcPath, string dstHive, string dstPath)
    {
        UIntPtr src;
        if (RegOpenKeyEx(Roots[srcHive], srcPath, 0, 0x20019, out src) != 0) return 0;
        int added = 0;
        try
        {
            UIntPtr dst; int disp;
            Check(RegCreateKeyEx(Roots[dstHive], dstPath, 0, null, 0, KEY_ALL_ACCESS, IntPtr.Zero, out dst, out disp), "RegCreateKeyEx " + dstHive + "\\" + dstPath);
            try
            {
                for (int i = 0; ; i++)
                {
                    StringBuilder name = new StringBuilder(16384);
                    int nameLen = name.Capacity;
                    int type;
                    int dataLen = 0;
                    int rc = RegEnumValue(src, i, name, ref nameLen, IntPtr.Zero, out type, null, ref dataLen);
                    if (rc == 259) break;
                    Check(rc, "RegEnumValue " + srcPath);
                    byte[] data = new byte[dataLen];
                    nameLen = name.Capacity;
                    Check(RegEnumValue(src, i, name, ref nameLen, IntPtr.Zero, out type, data, ref dataLen), "RegEnumValue " + srcPath);
                    int existingType; int existingSize = 0;
                    if (RegQueryValueEx(dst, name.ToString(), IntPtr.Zero, out existingType, null, ref existingSize) == 0) continue;
                    Check(RegSetValueEx(dst, name.ToString(), 0, type, data, dataLen), "RegSetValueEx " + dstPath + "\\" + name);
                    added++;
                }
            }
            finally { RegCloseKey(dst); }

            List<string> children = new List<string>();
            for (int i = 0; ; i++)
            {
                StringBuilder name = new StringBuilder(512);
                int nameLen = name.Capacity;
                int rc = RegEnumKeyEx(src, i, name, ref nameLen, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
                if (rc == 259) break;
                Check(rc, "RegEnumKeyEx " + srcPath);
                children.Add(name.ToString());
            }
            foreach (string child in children) added += CopyTreeMissing(srcHive, srcPath + "\\" + child, dstHive, dstPath + "\\" + child);
        }
        finally { RegCloseKey(src); }
        return added;
    }

    public static void CreateKey(string hive, string path)
    {
        UIntPtr key; int disp;
        Check(RegCreateKeyEx(Roots[hive], path, 0, null, 0, KEY_ALL_ACCESS, IntPtr.Zero, out key, out disp), "RegCreateKeyEx " + hive + "\\" + path);
        RegCloseKey(key);
        if (Trace != null) Trace("Key " + hive + "\\" + path);
    }

    public static void SetMultiString(string hive, string path, string name, string[] items)
    {
        StringBuilder sb = new StringBuilder();
        foreach (string item in items) sb.Append(item).Append('\0');
        sb.Append('\0');
        SetRaw(hive, path, name, 7, Encoding.Unicode.GetBytes(sb.ToString()));
    }

    public static void SetBinary(string hive, string path, string name, byte[] data)
    {
        SetRaw(hive, path, name, 3, data);
    }

    // Sets a value directly (used for the keys text-mode setup writes itself)
    public static void SetDword(string hive, string path, string name, uint value)
    {
        SetRaw(hive, path, name, 4, BitConverter.GetBytes(value));
    }

    public static void SetString(string hive, string path, string name, string value, bool expand)
    {
        SetRaw(hive, path, name, expand ? 2 : 1, Unicode(value));
    }

    public static void SetQword(string hive, string path, string name, ulong value)
    {
        SetRaw(hive, path, name, 11, BitConverter.GetBytes(value));
    }

    // Sets a value of any type (a REG_* number). The data is written as it is: texts need their UTF-16 bytes and final null
    public static void SetValue(string hive, string path, string name, int type, byte[] data)
    {
        SetRaw(hive, path, name, type, data);
    }

    // Deletes a value. Returns false if the key or the value does not exist, and never creates the key
    public static bool DeleteValue(string hive, string path, string name)
    {
        UIntPtr key;
        int rc = RegOpenKeyEx(Roots[hive], path, 0, KEY_ALL_ACCESS, out key);
        if (rc == 2) return false; // ERROR_FILE_NOT_FOUND
        Check(rc, "RegOpenKeyEx " + hive + "\\" + path);
        try
        {
            rc = RegDeleteValue(key, name);
            if (rc == 2) return false;
            Check(rc, "RegDeleteValue " + path + "\\" + name);
        }
        finally { RegCloseKey(key); }
        if (Trace != null) TraceValue("Delete", hive, path, name, null);
        return true;
    }

    static void SetRaw(string hive, string path, string name, int type, byte[] data)
    {
        UIntPtr key; int disp;
        Check(RegCreateKeyEx(Roots[hive], path, 0, null, 0, KEY_ALL_ACCESS, IntPtr.Zero, out key, out disp), "RegCreateKeyEx " + hive + "\\" + path);
        try { Check(RegSetValueEx(key, name, 0, type, data, data.Length), "RegSetValueEx " + path + "\\" + name); }
        finally { RegCloseKey(key); }
        if (Trace != null) TraceValue("Set", hive, path, name, Describe(type, data));
    }

    // ---- Reader for hive files that current Windows versions refuse to load (SETUPREG.HIV)

    const int HiveBase = 4096;

    static int U16(byte[] b, int o) { return BitConverter.ToUInt16(b, o); }
    static int I32(byte[] b, int o) { return BitConverter.ToInt32(b, o); }
    static int Cell(int offset) { return HiveBase + offset + 4; }

    static string CellName(byte[] b, int offset, int length, bool ansi)
    {
        return ansi ? Encoding.GetEncoding(28591).GetString(b, offset, length) : Encoding.Unicode.GetString(b, offset, length);
    }

    static string FileKeyName(byte[] b, int key)
    {
        int c = Cell(key);
        return CellName(b, c + 0x4C, U16(b, c + 0x48), (U16(b, c + 2) & 0x20) != 0);
    }

    static void AddSubkeys(byte[] b, int list, List<int> result)
    {
        int c = Cell(list);
        string type = Encoding.ASCII.GetString(b, c, 2);
        int count = U16(b, c + 2);
        for (int i = 0; i < count; i++)
        {
            if (type == "lf" || type == "lh") result.Add(I32(b, c + 4 + i * 8));
            else if (type == "li") result.Add(I32(b, c + 4 + i * 4));
            else if (type == "ri") AddSubkeys(b, I32(b, c + 4 + i * 4), result);
            else throw new InvalidDataException("Unknown subkey list type " + type);
        }
    }

    static List<int> FileSubkeys(byte[] b, int key)
    {
        List<int> result = new List<int>();
        int c = Cell(key);
        if (I32(b, c + 0x14) != 0) AddSubkeys(b, I32(b, c + 0x1C), result);
        return result;
    }

    static byte[] ReadHiveFile(string file)
    {
        byte[] b = File.ReadAllBytes(file);
        if (b.Length < HiveBase || Encoding.ASCII.GetString(b, 0, 4) != "regf") throw new InvalidDataException(file + " is not a registry hive");
        return b;
    }

    static int FindFileKey(byte[] b, string path)
    {
        int key = I32(b, 36);
        foreach (string part in path.Split('\\'))
        {
            int next = -1;
            foreach (int child in FileSubkeys(b, key))
                if (FileKeyName(b, child).Equals(part, StringComparison.OrdinalIgnoreCase)) { next = child; break; }
            if (next == -1) return -1;
            key = next;
        }
        return key;
    }

    static string FileValueName(byte[] b, int v)
    {
        return CellName(b, v + 20, U16(b, v + 2), (U16(b, v + 16) & 1) != 0);
    }

    static byte[] FileValueData(byte[] b, int v)
    {
        int size = I32(b, v + 4) & 0x7FFFFFFF;
        byte[] data = new byte[size];
        // Data of up to 4 bytes is kept in the offset field itself
        int from = I32(b, v + 4) < 0 ? v + 8 : (size > 0 ? Cell(I32(b, v + 8)) : 0);
        Buffer.BlockCopy(b, from, data, 0, size);
        return data;
    }

    // Returns the data of a value of a hive file, or null if it is not there
    public static byte[] ReadHiveFileValue(string file, string path, string name)
    {
        byte[] b = ReadHiveFile(file);
        int key = FindFileKey(b, path);
        if (key == -1) return null;
        int c = Cell(key);
        int count = I32(b, c + 0x24);
        int list = count > 0 ? Cell(I32(b, c + 0x28)) : 0;
        for (int i = 0; i < count; i++)
        {
            int v = Cell(I32(b, list + i * 4));
            if (FileValueName(b, v).Equals(name, StringComparison.OrdinalIgnoreCase)) return FileValueData(b, v);
        }
        return null;
    }

    // The 8 bytes of Setup\SystemPrefix, as text-mode setup makes them: the evaluation time in minutes from bit 13 (0 on
    // media that is not an evaluation copy), the licensed processors in bits 5 to 9, the server flag in bit 58, and random
    // bits in the rest. GUI setup does not check the size, and takes whatever it reads as the evaluation time
    public static byte[] MakeSystemPrefix(uint evaluationMinutes, uint processors, bool server)
    {
        byte[] noise = new byte[8];
        new Random().NextBytes(noise);
        ulong value = BitConverter.ToUInt64(noise, 0) & 0xFBFFE0000000181FUL;
        value |= (ulong)evaluationMinutes << 13;
        if (processors > 32) { processors = 32; value |= 0x400; }
        value |= (~(processors - 1) & 0x1F) << 5;
        if (server) value |= 1UL << 58;
        return BitConverter.GetBytes(value);
    }

    // The same for NT 5.2 (Server 2003 and the x64 editions). Its text-mode setup writes the processors as a power of two,
    // and stops if they are not one. The most it can count is 32 on x86 and 64 on x64, and bit 10 says that there are more
    public static byte[] MakeSystemPrefix52(uint evaluationMinutes, uint processors, bool server, bool x64)
    {
        byte[] value = MakeSystemPrefix(evaluationMinutes, 1, server);
        uint max = x64 ? 64u : 32u;
        bool more = processors > max;
        if (more) processors = max;
        if (processors == 0 || (processors & (processors - 1)) != 0) throw new InvalidDataException("The media has a licence for " + processors + " processors, which is not a power of two");
        uint log = 0;
        while (processors >> (int)log > 1) log++;
        uint low = BitConverter.ToUInt32(value, 0) & ~0x7E0u;
        low |= log << 5;
        if (more) low |= 0x400;
        BitConverter.GetBytes(low).CopyTo(value, 0);
        return value;
    }

    // Copies a key tree of a hive file to an open hive, keeping the values that already exist there.
    // Returns the number of values added, or -1 if the hive file does not have the key
    public static int ImportFromHiveFile(string file, string srcPath, string dstHive, string dstPath)
    {
        byte[] b = ReadHiveFile(file);
        int key = FindFileKey(b, srcPath);
        return key == -1 ? -1 : ImportFileKey(b, key, dstHive, dstPath);
    }

    static int ImportFileKey(byte[] b, int fileKey, string dstHive, string dstPath)
    {
        int added = 0;
        int c = Cell(fileKey);
        UIntPtr key; int disp;
        Check(RegCreateKeyEx(Roots[dstHive], dstPath, 0, null, 0, KEY_ALL_ACCESS, IntPtr.Zero, out key, out disp), "RegCreateKeyEx " + dstHive + "\\" + dstPath);
        try
        {
            int count = I32(b, c + 0x24);
            int list = count > 0 ? Cell(I32(b, c + 0x28)) : 0;
            for (int i = 0; i < count; i++)
            {
                int v = Cell(I32(b, list + i * 4));
                string name = FileValueName(b, v);
                byte[] data = FileValueData(b, v);
                int existingType; int existingSize = 0;
                if (RegQueryValueEx(key, name, IntPtr.Zero, out existingType, null, ref existingSize) == 0) continue;
                Check(RegSetValueEx(key, name, 0, I32(b, v + 12), data, data.Length), "RegSetValueEx " + dstPath + "\\" + name);
                added++;
                if (Trace != null) TraceValue("Import", dstHive, dstPath, name, Describe(I32(b, v + 12), data));
            }
        }
        finally { RegCloseKey(key); }
        foreach (int child in FileSubkeys(b, fileKey)) added += ImportFileKey(b, child, dstHive, dstPath + "\\" + FileKeyName(b, child));
        return added;
    }
}
