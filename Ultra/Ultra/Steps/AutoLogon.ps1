# Keeps Windows signing in by itself while setup is unfinished. Loaded by Ultra.ps1.
# The answer file signs in once. Its own first sign-in script then sets the count to 0, which makes
# Windows forget the password at the next start, so a restart mid-setup would stop at the password screen.
# The password is kept the way Windows keeps it (an encrypted "LSA secret"), never as plain text.

$WinlogonKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class UltraSecret {
    [StructLayout(LayoutKind.Sequential)]
    struct LsaString { public ushort Length, MaximumLength; public IntPtr Buffer; }
    [StructLayout(LayoutKind.Sequential)]
    struct LsaAttributes { public int Length; public IntPtr Root, Name; public uint Attributes; public IntPtr Security, Quality; }
    [DllImport("advapi32.dll")] static extern uint LsaOpenPolicy(IntPtr system, ref LsaAttributes attributes, uint access, out IntPtr handle);
    [DllImport("advapi32.dll")] static extern uint LsaStorePrivateData(IntPtr handle, ref LsaString key, IntPtr data);
    [DllImport("advapi32.dll")] static extern uint LsaRetrievePrivateData(IntPtr handle, ref LsaString key, out IntPtr data);
    [DllImport("advapi32.dll")] static extern uint LsaClose(IntPtr handle);
    [DllImport("advapi32.dll")] static extern uint LsaFreeMemory(IntPtr buffer);

    static LsaString Make(string s) {
        var r = new LsaString();
        r.Buffer = Marshal.StringToHGlobalUni(s);
        r.Length = (ushort)(s.Length * 2);
        r.MaximumLength = (ushort)(s.Length * 2 + 2);
        return r;
    }
    static IntPtr Open() {
        var a = new LsaAttributes(); IntPtr h;
        uint status = LsaOpenPolicy(IntPtr.Zero, ref a, 0x000F0FFF, out h);
        if (status != 0) throw new Exception("LsaOpenPolicy failed: 0x" + status.ToString("X8"));
        return h;
    }
    public static bool Exists(string name) {
        IntPtr h = Open(), data = IntPtr.Zero; var key = Make(name);
        try { return LsaRetrievePrivateData(h, ref key, out data) == 0 && data != IntPtr.Zero; }
        finally { if (data != IntPtr.Zero) LsaFreeMemory(data); Marshal.FreeHGlobal(key.Buffer); LsaClose(h); }
    }
    // value null removes the secret
    public static void Set(string name, string value) {
        IntPtr h = Open(), data = IntPtr.Zero; var key = Make(name); var text = new LsaString();
        try {
            if (value != null) {
                text = Make(value);
                data = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(LsaString)));
                Marshal.StructureToPtr(text, data, false);
            }
            uint status = LsaStorePrivateData(h, ref key, data);
            if (status != 0 && value != null) throw new Exception("LsaStorePrivateData failed: 0x" + status.ToString("X8"));
        } finally {
            if (data != IntPtr.Zero) Marshal.FreeHGlobal(data);
            if (text.Buffer != IntPtr.Zero) Marshal.FreeHGlobal(text.Buffer);
            Marshal.FreeHGlobal(key.Buffer); LsaClose(h);
        }
    }
}
"@

function Enable-AutoLogon([string]$Password) {
    # keep the password Windows already has; only fill it in when it is gone
    $plain = (Get-ItemProperty -Path $WinlogonKey -Name DefaultPassword -ErrorAction SilentlyContinue).DefaultPassword
    if (-not $plain -and -not [UltraSecret]::Exists('DefaultPassword')) { [UltraSecret]::Set('DefaultPassword', $Password) }
    Set-ItemProperty -Path $WinlogonKey -Name AutoAdminLogon -Value '1' -Type String
    Set-ItemProperty -Path $WinlogonKey -Name DefaultUserName -Value $env:USERNAME -Type String
    Set-ItemProperty -Path $WinlogonKey -Name DefaultDomainName -Value $env:COMPUTERNAME -Type String
    Set-ItemProperty -Path $WinlogonKey -Name AutoLogonCount -Value 10 -Type DWord
}
function Disable-AutoLogon {
    Set-ItemProperty -Path $WinlogonKey -Name AutoAdminLogon -Value '0' -Type String
    Remove-ItemProperty -Path $WinlogonKey -Name AutoLogonCount, DefaultPassword -ErrorAction SilentlyContinue
    [UltraSecret]::Set('DefaultPassword', $null)
}