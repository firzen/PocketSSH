using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Rendering;
using ICSharpCode.AvalonEdit.CodeCompletion;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Media;
using System.Windows.Input;

namespace PocketSSH;

internal sealed class DatabaseColorizer : DocumentColorizingTransformer
{
    public bool Light;
    protected override void ColorizeLine(DocumentLine line)
    {
        foreach (Match token in DatabaseSql.Token.Matches(CurrentContext.Document.GetText(line)))
        {
            Brush brush = token.Groups["note"].Success ? (Light ? Brushes.DimGray : Brushes.LightSlateGray) :
                token.Groups["text"].Success ? (Light ? Brushes.DarkGreen : Brushes.LightGreen) :
                token.Groups["number"].Success ? (Light ? Brushes.SaddleBrown : Brushes.PeachPuff) :
                Light ? Brushes.DarkBlue : Brushes.LightSkyBlue;
            ChangeLinePart(line.Offset + token.Index, line.Offset + token.Index + token.Length, element => element.TextRunProperties.SetForegroundBrush(brush));
        }
    }

    private sealed class Suggestion(string value) : ICompletionData
    {
        public ImageSource? Image => null;
        public string Text => value;
        public object Content => value;
        public object Description => value;
        public double Priority => 0;
        public void Complete(ICSharpCode.AvalonEdit.Editing.TextArea area, ISegment segment, EventArgs args) => area.Document.Replace(segment, value);
    }

    public static void AttachCompletion(TextEditor editor, Func<IEnumerable<string>> candidates)
    {
        CompletionWindow? popup = null;
        editor.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Space || Keyboard.Modifiers != ModifierKeys.Control) return;
            e.Handled = true;
            popup?.Close();
            int start = editor.CaretOffset;
            while (start > 0 && (char.IsLetterOrDigit(editor.Document.GetCharAt(start - 1)) || editor.Document.GetCharAt(start - 1) == '_')) start--;
            string prefix = editor.Document.GetText(start, editor.CaretOffset - start);
            var choices = DatabaseSql.Keywords.Concat(candidates()).Where(x => x.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)).Distinct().Take(200).ToArray();
            if (choices.Length == 0) return;
            popup = new CompletionWindow(editor.TextArea) { StartOffset = start };
            foreach (var value in choices) popup.CompletionList.CompletionData.Add(new Suggestion(value));
            popup.Closed += (_, _) => popup = null;
            popup.Show();
        };
    }
}
