using System.Text.RegularExpressions;
namespace PocketSSH;

// The editor never silently executes a second statement after an ambiguous delimiter.
internal static class DatabaseSql
{
    internal static readonly string[] Keywords = "SELECT DISTINCT FROM WHERE GROUP BY ORDER HAVING JOIN LEFT RIGHT FULL INNER OUTER ON OFFSET LIMIT AS AND OR NOT IS NULL LIKE ILIKE IN UNION ALL UPDATE SET INSERT INTO VALUES RETURNING DELETE CREATE DROP ALTER TABLE INDEX VIEW SCHEMA DATABASE BEGIN COMMIT ROLLBACK CASE WHEN THEN ELSE END COUNT SUM AVG MIN MAX ASC DESC WITH RECURSIVE EXPLAIN ANALYZE SHOW DESCRIBE PRIMARY KEY UNIQUE TRUE FALSE".Split(' ');

    internal static readonly Regex Token = new(@"(?<note>--.*|/\*.*?\*/)|(?<text>'(?:''|[^'])*'|""(?:""""|[^""])*""|`[^`]*`)|(?<number>\b\d+(?:\.\d+)?\b)|\b(?:" + string.Join("|", DatabaseSql.Keywords) + @")\b", RegexOptions.CultureInvariant | RegexOptions.IgnoreCase | RegexOptions.NonBacktracking);
    internal static string CsvRow(IEnumerable<string?> fields) =>
        string.Join(",", fields.Select(v => v == null ? "" : "\"" + v.Replace("\"", "\"\"") + "\""));

    internal static string Current(string source, int caret, bool mysql)
    {
        int start = 0;
        for (int i = 0; i < source.Length; i++)
        {
            char c = source[i], next = i + 1 < source.Length ? source[i + 1] : '\0';
            if (c == '-' && next == '-' && (!mysql || i + 2 >= source.Length || char.IsWhiteSpace(source[i + 2])) || mysql && c == '#')
            {
                while (i < source.Length && source[i] != '\n' && source[i] != '\r') i++;
                continue;
            }
            if (c == '/' && next == '*')
            {
                if (mysql && i + 2 < source.Length && source[i + 2] == '!') return "";
                int depth = 1; i += 2;
                for (; i < source.Length - 1; i++)
                {
                    if (!mysql && source[i] == '/' && source[i + 1] == '*') { depth++; i++; }
                    else if (source[i] == '*' && source[i + 1] == '/') { i++; if (--depth == 0) break; }
                }
                if (depth != 0) return "";
                continue;
            }
            if (!mysql && c == '$')
            {
                var tag = Regex.Match(source[i..], @"^\$(?:[a-zA-Z_]\w*)?\$");
                if (!tag.Success) continue;
                int close = source.IndexOf(tag.Value, i + tag.Length, StringComparison.Ordinal);
                if (close < 0) return "";
                i = close + tag.Length - 1;
                continue;
            }
            if (c is '\'' or '"' or '`')
            {
                bool closed = false;
                for (i++; i < source.Length; i++)
                {
                    if (source[i] == '\\' && i + 1 < source.Length && source[i + 1] == c) return "";
                    if (source[i] != c) continue;
                    if (i + 1 < source.Length && source[i + 1] == c) { i++; continue; }
                    closed = true; break;
                }
                if (!closed) return "";
                continue;
            }
            if (c == ';')
            {
                if (i >= caret || i + 1 == caret && string.IsNullOrWhiteSpace(source[(i + 1)..])) return source[start..(i + 1)].Trim() is ";" ? "" : source[start..(i + 1)];
                start = i + 1;
            }
        }
        return source[start..];
    }
}
