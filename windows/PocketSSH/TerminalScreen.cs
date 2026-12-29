using System.Text;
using System.Text.Json;

namespace PocketSSH;

// A wide glyph occupies two columns, but the terminal sends just one cell.
internal sealed class TerminalScreen
{
    internal readonly record struct Cell(int Column, string Text, uint Foreground, uint Background, bool Bold, bool Underline, bool Wide)
    {
        public int Width => Wide ? 2 : 1;
    }
    private readonly List<List<Cell>> lines = [];
    public int Columns { get; private set; }
    public int Rows => lines.Count;
    public string Text { get; private set; } = "";
    public IReadOnlyList<Cell> this[int row] => lines[row];
    public bool Replace(JsonElement frame, HashSet<int> dirty)
    {
        int rows = frame.GetProperty("rows").GetInt32(), columns = frame.GetProperty("cols").GetInt32();
        string text = frame.GetProperty("text").GetString() ?? "";
        bool changed = rows != Rows || Columns != columns || Text != text;
        Columns = columns;
        Text = text;
        while (lines.Count < rows) lines.Add(new(columns));
        if (lines.Count > rows) lines.RemoveRange(rows, lines.Count - rows);
        Span<int> counts = stackalloc int[rows];
        counts.Clear();
        foreach (var cell in frame.GetProperty("cells").EnumerateArray())
        {
            int row = cell[0].GetInt32();
            var line = lines[row];
            int i = counts[row]++;
            string value = i < line.Count && cell[2].ValueEquals(line[i].Text) ? line[i].Text : cell[2].GetString() ?? "";
            var next = new Cell(cell[1].GetInt32(), value, cell[3].GetUInt32(), cell[4].GetUInt32(), cell[5].GetBoolean(), cell[6].GetBoolean(), cell[7].GetBoolean());
            if (i == line.Count) line.Add(next);
            else if (line[i] == next) continue;
            else line[i] = next;
            dirty.Add(row);
        }
        for (int row = 0; row < rows; row++)
        {
            if (lines[row].Count == counts[row]) continue;
            lines[row].RemoveRange(counts[row], lines[row].Count - counts[row]);
            dirty.Add(row);
        }
        return changed;
    }
    public string Selection(int anchor, int end)
    {
        if (Columns == 0 || Math.Min(anchor, end) < 0 || Math.Max(anchor, end) >= Columns * Rows) return "";
        int lo = Math.Min(anchor, end), hi = Math.Max(anchor, end);
        var result = new StringBuilder();
        for (int row = lo / Columns; row <= hi / Columns; row++)
        {
            if (row > lo / Columns) result.Append('\n');
            int start = result.Length;
            foreach (var cell in lines[row])
            {
                int column = row * Columns + cell.Column;
                if (column > hi) break;
                if (column + cell.Width <= lo) continue;
                result.Append(cell.Text.Length == 0 ? " " : cell.Text);
            }
            while (result.Length > start && result[^1] == ' ') result.Length--;
        }
        return result.ToString();
    }
}
internal static class TerminalKeys
{
    // Rust accepts symbolic names for mode-dependent keys. All other
    // controls, including Enter and Ctrl+C, must be sent as raw text.
    public static string? Named(string key) => key switch
    {
        "Up" or "Down" or "Right" or "Left" or "Home" or "End" or "Delete" or "PageUp" or "PageDown" => key.ToLowerInvariant(),
        "Next" => "pagedown",
        "Prior" => "pageup",
        _ => null
    };

    public static string? Control(string key, bool shift)
    {
        if (!shift && key.Length == 1 && key[0] is >= 'A' and <= 'Z')
            return ((char)(key[0] - 'A' + 1)).ToString();
        // WPF's OEM key names have aliases. Keep both spellings because
        // Enum.ToString() does not guarantee which alias it returns.
        return (key, shift) switch
        {
            // Leave Ctrl+Space to the input method. Ctrl+@ also sends NUL.
            ("D2", true) => "\0",
            ("Oem4" or "OemOpenBrackets", false) => "\u001b",
            ("Oem5" or "OemPipe" or "Oem102" or "OemBackslash", false) => "\u001c",
            ("Oem6" or "OemCloseBrackets", false) => "\u001d",
            ("D6", true) => "\u001e",
            ("OemMinus", true) or ("Oem2" or "OemQuestion", false) => "\u001f",
            ("Oem2" or "OemQuestion", true) => "\u007f",
            _ => null
        };
    }

    public static string? Meta(string text, bool leftAlt, bool altGrOrControl) =>
        leftAlt && !altGrOrControl && text.Length > 0 && text != " " && !text.Any(char.IsControl)
            ? "\u001b" + text : null;
}

internal sealed class HistorySearch
{
    private readonly List<int> hits = [];
    public int Count => hits.Count;
    public int Position { get; private set; }
    public int Offset => Count == 0 ? -1 : hits[Position - 1];

    public void Find(string text, string query)
    {
        hits.Clear();
        if (query.Length > 0)
            for (int start = 0; start < text.Length;)
            {
                int index = text.IndexOf(query, start, StringComparison.OrdinalIgnoreCase);
                if (index < 0) break;
                hits.Add(index);
                start = index + query.Length;
            }
        Position = Count == 0 ? 0 : 1;
    }

    public void Move(bool previous)
    {
        if (Count > 0) Position = (Position - 1 + (previous ? Count - 1 : 1)) % Count + 1;
    }
}

internal static class TerminalPalette
{
    // Match the native macOS view: only substitute the core's default pair.
    public static uint Resolve(uint color, bool light) => color switch
    {
        0x12151c => light ? 0xfafbf7u : 0x121920u,
        0xe5e5e5 when light => 0x202326,
        _ => color
    };
}
