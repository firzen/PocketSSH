using System.Runtime.InteropServices;
using System.Text.Json;
namespace PocketSSH;

internal sealed class CoreFailure(string message, bool rebuildSuggested) : InvalidOperationException(message)
{
    public bool RebuildSuggested { get; } = rebuildSuggested;
}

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
                throw new CoreFailure(root.GetProperty("error").GetString() ?? "核心未返回结果",
                    root.TryGetProperty("rebuildSuggested", out var suggested) && suggested.ValueKind == JsonValueKind.True);
            return root.GetProperty("data").Clone();
        }
        finally { pocketssh_free(pointer); }
    }
}
