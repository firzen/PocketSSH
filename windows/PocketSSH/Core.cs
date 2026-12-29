using System.Runtime.InteropServices;
using System.Text.Json;
namespace PocketSSH;

internal static class Core
{
    [DllImport("pocketssh_core", CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr pocketssh_call([MarshalAs(UnmanagedType.LPUTF8Str)] string input);
    [DllImport("pocketssh_core", CallingConvention = CallingConvention.Cdecl)]
    private static extern void pocketssh_free(IntPtr pointer);
    public static JsonElement Call(object request)
    {
        var pointer = pocketssh_call(JsonSerializer.Serialize(request));
        if (pointer == IntPtr.Zero) throw new InvalidOperationException("核心未返回结果");
        try
        {
            using var doc = JsonDocument.Parse(Marshal.PtrToStringUTF8(pointer) ?? "{}");
            var root = doc.RootElement;
            if (!root.GetProperty("ok").GetBoolean())
                throw new InvalidOperationException(root.GetProperty("error").GetString());
            return root.GetProperty("data").Clone();
        }
        finally { pocketssh_free(pointer); }
    }
}
