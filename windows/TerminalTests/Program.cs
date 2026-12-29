using PocketSSH;
using System.Text.Json;

void Check(bool ok, string requirement)
{
    if (!ok) throw new InvalidOperationException(requirement);
}
JsonElement Frame(string last, int color = 11, int width = 4) => JsonSerializer.SerializeToElement(new
{
    rows = 2,
    cols = width,
    text = "A中\n" + last,
    cells = new object[][] {
        [0,0,"A",1,2,false,false,false],
        [0,1,"中",1,2,false,false,true],
        [0,3,"",1,2,false,false,false],
        [1,0,last,color,2,false,false,false],
        [1,1,"",1,2,false,false,false]
    }
});
var screen = new TerminalScreen();
HashSet<int> dirty = [];
Check(screen.Replace(Frame("B"), dirty) && dirty.SetEquals([0, 1]), "First frame draws all rows");
Check(screen.Selection(2, 2) == "中", "Selecting continuation column copies the full glyph once");
Check(screen.Selection(4, 1) == "中\nB", "Reverse selection trims line padding");
dirty.Clear();
Check(!screen.Replace(Frame("B"), dirty) && dirty.Count == 0, "Cursor-only frame reuses row drawings");
Check(!screen.Replace(Frame("B", 12), dirty) && dirty.SetEquals([1]), "A color change redraws just one row without clearing selection");
dirty.Clear();
Check(screen.Replace(Frame("C", 12), dirty) && dirty.SetEquals([1]), "New output invalidates the previous selection");
Check(screen.Replace(Frame("C", 12, 5), dirty), "Resizing invalidates the previous selection");
Check(TerminalKeys.Named("Prior") == "pageup" && TerminalKeys.Named("Next") == "pagedown" && TerminalKeys.Named("Left") == "left", "WPF navigation names must match the Rust symbolic input protocol");
Check(TerminalKeys.Named("Return") == null && TerminalKeys.Named("C") == null && TerminalKeys.Named("F5") == null, "Control bytes and escape sequences must use raw mode");
Check(TerminalKeys.Control("C", false) == "\x03" && TerminalKeys.Control("C", true) == null, "Respect application shortcuts");
Check(TerminalKeys.Control("OemOpenBrackets", false) == "\x1b" && TerminalKeys.Control("Oem4", false) == "\x1b", "Ctrl+[ escapes with either enum alias");
Check(TerminalKeys.Control("OemPipe", false) == "\x1c" && TerminalKeys.Control("OemBackslash", false) == "\x1c", "Ctrl+backslash");
Check(TerminalKeys.Control("OemCloseBrackets", false) == "\x1d" && TerminalKeys.Control("D6", true) == "\x1e", "Ctrl+] and Ctrl+^");
Check(TerminalKeys.Control("OemMinus", true) == "\x1f" && TerminalKeys.Control("Oem2", true) == "\x7f", "Ctrl+_ and Ctrl+?");
Check(TerminalKeys.Control("Space", false) == null, "Keep Ctrl+Space available to the input method");
Check(TerminalKeys.Control("D2", true) == "\0" && TerminalKeys.Control("D2", false) == null, "Ctrl+@ sends NUL, Ctrl+2 is a tab shortcut");
Check(TerminalKeys.Meta("f", true, false) == "\u001bf" && TerminalKeys.Meta("Ä", true, false) == "\u001bÄ", "Meta prefixes layout-dependent characters with ESC");
Check(TerminalKeys.Meta("@", false, true) == null && TerminalKeys.Meta("@", true, true) == null, "Do not swallow AltGr or Ctrl+Alt");
Check(TerminalKeys.Meta(" ", true, false) == null && TerminalKeys.Meta("\t", true, false) == null, "Preserve system shortcuts");
var search = new HistorySearch();
search.Find("A中\r\n😀a中A中", "a中");
Check(search.Count == 3 && search.Position == 1 && search.Offset == 0, "Live search selects first match");
search.Move(true);
Check(search.Position == 3 && search.Offset == 8, "Search wraps backwards in UTF-16 offsets");
search.Move(false);
Check(search.Position == 1 && search.Offset == 0, "Search wraps forwards");
search.Find("aaa", "aa");
Check(search.Count == 1, "Do not count overlapping matches");
search.Find("xyz", "z");
Check(search.Count == 1 && search.Offset == 2, "New snapshot replaces stale positions");
search.Find("xyz", "abc");
search.Move(true);
Check(search.Count == 0 && search.Position == 0 && search.Offset == -1, "Empty results do not navigate");
search.Find("xyz", "");
Check(search.Count == 0 && search.Offset == -1, "Empty query clears results");
Check(TerminalPalette.Resolve(0x12151c, true) == 0xfafbf7 && TerminalPalette.Resolve(0xe5e5e5, true) == 0x202326, "macOS light terminal palette");
Check(TerminalPalette.Resolve(0x12151c, false) == 0x121920 && TerminalPalette.Resolve(0xe5e5e5, false) == 0xe5e5e5, "macOS dark terminal palette");
Check(TerminalPalette.Resolve(0x112233, true) == 0x112233, "Preserve application colors");
Console.WriteLine("PASS: palette, terminal selection, row invalidation, navigation, controls, Meta and history search");
