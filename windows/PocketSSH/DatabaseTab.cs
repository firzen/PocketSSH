using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Data;

namespace PocketSSH;

public partial class MainWindow
{
    private sealed record DbObject(string Schema, string Table, string Kind)
    {
        public override string ToString() => $"{Schema}.{Table}";
    }

    private void DatabaseTab(JsonObject profile, ulong id, bool writable)
    {
        bool mysql = profile["engine"]?.ToString() == "mysql";
        string name = profile["name"]!.ToString(), database = profile["database"]!.ToString();
        bool busy = false, closed = false;
        AttachDatabaseObjects();
        var panel = new DockPanel();
        var header = new DockPanel();
        DbDock(panel, DbBar(header, true), Dock.Top);
        var badge = DbText(writable ? "Warning" : "Accent");
        badge.FontWeight = FontWeights.Medium;
        var chip = new Border { CornerRadius = new CornerRadius(6), Padding = new Thickness(9, 4, 9, 4), VerticalAlignment = VerticalAlignment.Center, Child = badge };
        DbDock(header, chip, Dock.Right);
        var tls = DbText("Warning"); DbDock(header, tls, Dock.Right);
        var connectionLabel = DbText();
        var modes = new DockPanel();
        DbDock(panel, DbBar(modes), Dock.Top);
        var toolbar = new DockPanel();
        DbDock(panel, DbBar(toolbar), Dock.Top);
        var tools = new StackPanel { Orientation = Orientation.Horizontal };
        DbDock(toolbar, tools, Dock.Right);
        var objectTitle = DbText("Primary"); objectTitle.FontWeight = FontWeights.SemiBold;
        var footer = new DockPanel { MinHeight = 32 };
        DbDock(panel, DbBar(footer, true), Dock.Bottom);
        var pages = new StackPanel { Orientation = Orientation.Horizontal };
        DbDock(footer, pages, Dock.Left);
        var range = DbText();
        var warning = DbText(); warning.SetResourceReference(TextBlock.FontSizeProperty, "CaptionSize");
        var progress = new ProgressBar { Width = 48, Height = 4, IsIndeterminate = true, Margin = new Thickness(0, 0, 8, 0) };
        progress.SetResourceReference(ForegroundProperty, "Accent");
        DbDock(footer, progress, Dock.Left);
        var status = DbText(); status.TextAlignment = TextAlignment.Right;
        status.SetResourceReference(TextBlock.FontSizeProperty, "CaptionSize");
        status.SetBinding(ToolTipProperty, new Binding("Text") { Source = status });
        footer.Children.Add(status);
        var sidebar = new DockPanel { Margin = new Thickness(12, 0, 12, 4) };
        var sideHead = new DockPanel();
        DbDock(sidebar, sideHead, Dock.Top);
        var caption = DbText("Primary"); caption.FontWeight = FontWeights.SemiBold;
        var search = new TextBox { Padding = new Thickness(8, 4, 8, 4), Margin = new Thickness(0, 4, 0, 6) };
        var searchArea = new Grid();
        searchArea.Children.Add(search);
        var placeholder = DbText(); placeholder.Margin = new Thickness(9, 0, 8, 2); placeholder.IsHitTestVisible = false;
        searchArea.Children.Add(placeholder);
        DbDock(sidebar, searchArea, Dock.Top);
        var objectStatus = DbText(); objectStatus.SetResourceReference(TextBlock.FontSizeProperty, "CaptionSize");
        objectStatus.SetBinding(ToolTipProperty, new Binding("Text") { Source = objectStatus });
        DbDock(sidebar, objectStatus, Dock.Top);
        int mode = 3;
        DbObject? current = null;
        var objects = new TreeView { BorderThickness = new Thickness(0) };
        objects.SetResourceReference(BackgroundProperty, "Sidebar"); objects.SetResourceReference(ForegroundProperty, "Primary");
        sidebar.Children.Add(objects);
        var entries = new List<DbObject>();
        var collapsed = new HashSet<(string, string)>();
        void Filter()
        {
            var selected = current;
            placeholder.Visibility = search.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
            objects.Items.Clear();
            TreeViewItem Branch(string schema, string kind, string label)
            {
                var node = new TreeViewItem { Header = label, IsExpanded = search.Text.Length > 0 || !collapsed.Contains((schema, kind)) };
                node.Expanded += (_, e) => { if (e.OriginalSource == node && search.Text.Length == 0) collapsed.Remove((schema, kind)); };
                node.Collapsed += (_, e) => { if (e.OriginalSource == node && search.Text.Length == 0) collapsed.Add((schema, kind)); };
                return node;
            }
            foreach (var group in entries.Where(x => x.ToString().Contains(search.Text, StringComparison.OrdinalIgnoreCase)).GroupBy(x => x.Schema))
            {
                var schema = Branch(group.Key, "", group.Key); objects.Items.Add(schema);
                foreach (var kind in group.GroupBy(x => x.Kind))
                {
                    var folder = Branch(group.Key, kind.Key, kind.Key switch { "BASE TABLE" => Tr("表", "Tables"), "VIEW" => Tr("视图", "Views"), _ => kind.Key }); schema.Items.Add(folder);
                    foreach (var obj in kind)
                    {
                        var leaf = new TreeViewItem { Header = obj.Table, Tag = obj, ToolTip = obj.ToString(), ContextMenu = new ContextMenu() };
                        folder.Items.Add(leaf);
                        if (obj == selected) leaf.IsSelected = true;
                        leaf.PreviewMouseLeftButtonDown += (_, e) => { if (!busy) { leaf.IsSelected = true; leaf.Focus(); Browse(0); } e.Handled = true; };
                        leaf.PreviewMouseRightButtonDown += (_, _) => leaf.IsSelected = true;
                        void Entry(string label, Action action)
                        {
                            var menu = new MenuItem { Header = label };
                            menu.Click += (_, _) => { try { leaf.IsSelected = true; action(); } catch (Exception ex) { status.Text = Localization.Translate(ex.Message); } };
                            leaf.ContextMenu.Items.Add(menu);
                        }
                        Entry(Tr("数据"), () => Browse(0)); Entry(Tr("结构"), () => Browse(1)); Entry(Tr("索引"), () => Browse(2));
                        Entry(Tr("复制表名", "Copy table name"), () => Clipboard.SetText(obj.ToString()));
                    }
                }
            }
            objectStatus.Text = objects.Items.Count > 0 ? "" : entries.Count == 0 ? Tr("没有可用的表或视图", "No tables or views available") : Tr("没有匹配的表或视图", "No matching tables or views");
            objectStatus.Visibility = objectStatus.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        }

        var body = new Grid();
        body.RowDefinitions.Add(new RowDefinition { Height = new GridLength(160), MinHeight = 100 });
        body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        body.RowDefinitions.Add(new RowDefinition { Height = new GridLength(2, GridUnitType.Star), MinHeight = 150 });
        panel.Children.Add(body);
        var editor = new ICSharpCode.AvalonEdit.TextEditor
        {
            ShowLineNumbers = true,
            Padding = new Thickness(6),
            FontFamily = new FontFamily("Cascadia Mono, Consolas"),
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        System.Windows.Automation.AutomationProperties.SetName(editor, "SQL");
        editor.SetResourceReference(BackgroundProperty, "Sidebar");
        editor.SetResourceReference(ForegroundProperty, "Primary");
        editor.SetResourceReference(ICSharpCode.AvalonEdit.TextEditor.LineNumbersForegroundProperty, "Secondary");
        var highlight = new DatabaseColorizer { Light = workspace.Light };
        editor.TextArea.TextView.LineTransformers.Add(highlight);
        DatabaseColorizer.AttachCompletion(editor, () => entries.SelectMany(x => new[] { x.Schema, x.Table }));
        editor.ToolTip = Tr("Ctrl+空格 补全 SQL", "Ctrl+Space to complete SQL");
        body.Children.Add(editor);
        var splitter = new GridSplitter { VerticalAlignment = VerticalAlignment.Top, Height = 5, HorizontalAlignment = HorizontalAlignment.Stretch, ResizeDirection = GridResizeDirection.Rows, ResizeBehavior = GridResizeBehavior.PreviousAndNext, Background = Brushes.Transparent };
        Grid.SetRow(splitter, 1); body.Children.Add(splitter); splitter.SetResourceReference(BackgroundProperty, "Divider");

        var table = new DataGrid
        {
            AutoGenerateColumns = false,
            IsReadOnly = true,
            CanUserAddRows = false,
            CanUserSortColumns = false,
            EnableColumnVirtualization = true,
            EnableRowVirtualization = true,
            SelectionUnit = DataGridSelectionUnit.CellOrRowHeader,
            ClipboardCopyMode = DataGridClipboardCopyMode.IncludeHeader,
            HeadersVisibility = DataGridHeadersVisibility.Column,
            BorderThickness = new Thickness(0),
            GridLinesVisibility = DataGridGridLinesVisibility.Horizontal
        };
        table.SetResourceReference(BackgroundProperty, "Panel"); table.SetResourceReference(DataGrid.RowBackgroundProperty, "Panel");
        table.SetResourceReference(ForegroundProperty, "Primary"); table.SetResourceReference(DataGrid.HorizontalGridLinesBrushProperty, "Divider");
        var columnStyle = new Style(typeof(System.Windows.Controls.Primitives.DataGridColumnHeader));
        columnStyle.Setters.Add(new Setter(ForegroundProperty, new DynamicResourceExtension("Primary")));
        columnStyle.Setters.Add(new Setter(BackgroundProperty, new DynamicResourceExtension("Sidebar")));
        columnStyle.Setters.Add(new Setter(PaddingProperty, new Thickness(8, 5, 8, 5)));
        Grid.SetRow(table, 2); body.Children.Add(table);
        var empty = DbText(); empty.HorizontalAlignment = HorizontalAlignment.Center; empty.IsHitTestVisible = false;
        Grid.SetRow(empty, 2); body.Children.Add(empty);
        (int Mode, DbObject? Table) resultKey = (3, null);
        var positions = new Dictionary<(int, DbObject?), (double[] Widths, double X, double Y)>();
        void SavePosition()
        {
            if (table.Columns.Count == 0) return;
            var scroll = DbScroll(table);
            positions[resultKey] = (table.Columns.Select(c => c.ActualWidth).ToArray(), scroll?.HorizontalOffset ?? 0, scroll?.VerticalOffset ?? 0);
        }
        var browseOptions = new Dictionary<DbObject, (int Offset, string Sort, bool Desc, string Filter, string Value)>();
        int offset = 0;
        var criteria = new StackPanel { Width = 268 };
        var filter = new ComboBox();
        var value = new TextBox { Margin = new Thickness(0, 6, 0, 8), IsEnabled = false };
        var sort = new ComboBox();
        var desc = new CheckBox { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 8, 0, 6) };
        var filterLabel = DbText();
        var sortLabel = DbText();
        foreach (var c in new FrameworkElement[] { sortLabel, sort, desc, filterLabel, filter, value }) criteria.Children.Add(c);
        filter.SelectionChanged += (_, _) => value.IsEnabled = filter.SelectedIndex > 0;
        var filterButton = DbAction(tools, "", () => { });
        var popup = new System.Windows.Controls.Primitives.Popup
        {
            PlacementTarget = filterButton,
            Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom,
            StaysOpen = false,
            Child = DbBar(criteria, true)
        };
        ((Border)popup.Child).Padding = new Thickness(16);
        ((Border)popup.Child).BorderThickness = new Thickness(1);
        filterButton.Click += (_, _) =>
        {
            if (current != null && browseOptions.TryGetValue(current, out var active))
            {
                sort.SelectedItem = active.Sort;
                filter.SelectedItem = active.Filter;
                if (sort.SelectedIndex < 0) sort.SelectedIndex = 0;
                if (filter.SelectedIndex < 0) filter.SelectedIndex = 0;
                desc.IsChecked = active.Desc;
                value.Text = active.Value;
            }
            popup.IsOpen = true; sort.Focus();
        };
        panel.IsVisibleChanged += (_, _) => { if (!panel.IsVisible) popup.IsOpen = false; };
        panel.Unloaded += (_, _) => popup.IsOpen = false;
        string[] columns = [];
        string?[] locators = [];
        string?[][] exported = [];
        Button cancel = null!, prev = null!, next = null!, refresh = null!, refreshButton = null!, editButton = null!, run = null!, allButton = null!, export = null!;
        Button[] buttons = [];
        var editorHeight = body.RowDefinitions[0].Height;
        refresh = DbAction(tools, "", () => Preview(offset));
        export = DbAction(tools, Tr("导出 CSV"), () =>
        {
            if (columns.Length == 0) return;
            var picker = new Microsoft.Win32.SaveFileDialog { Filter = "CSV|*.csv", FileName = (mysql ? "mysql" : "postgres") + (mode == 0 ? "-preview.csv" : "-result.csv"), Title = Tr("仅导出当前显示的结果，长文本可能已截断", "Export displayed results only. Long text may be truncated.") };
            if (picker.ShowDialog(this) != true) return;
            string temp = picker.FileName + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                using (var output = new System.IO.StreamWriter(temp, false, new UTF8Encoding(false)))
                {
                    output.Write(DatabaseSql.CsvRow(columns));
                    foreach (var row in exported) { output.Write("\r\n"); output.Write(DatabaseSql.CsvRow(row)); }
                }
                System.IO.File.Move(temp, picker.FileName, true);
            }
            finally { System.IO.File.Delete(temp); }
        });
        export.IsEnabled = false;
        table.ContextMenu = new ContextMenu();
        table.PreviewMouseRightButtonDown += (_, e) =>
        {
            var target = e.OriginalSource as DependencyObject;
            while (target is Visual && target is not DataGridCell) target = VisualTreeHelper.GetParent(target);
            if (target is not DataGridCell) { e.Handled = true; return; }
            if (target is DataGridCell cell)
            {
                if (!cell.IsSelected) { table.UnselectAllCells(); cell.IsSelected = true; }
                if (!cell.IsSelected) return;
                table.CurrentCell = new DataGridCellInfo(cell);
            }
        };
        void CopyRows(bool headers)
        {
            var selected = table.SelectedCells.Select(c => c.Item).OfType<string[]>().ToHashSet();
            if (selected.Count == 0) return;
            var lines = table.Items.OfType<string[]>().Where(selected.Contains).Select(r => string.Join("\t", r));
            if (headers) lines = lines.Prepend(string.Join("\t", columns));
            Clipboard.SetText(string.Join(Environment.NewLine, lines));
        }
        void CopyItem(string label, Action copy)
        {
            var item = new MenuItem { Header = label };
            item.Click += (_, _) => { try { copy(); } catch (Exception ex) { status.Text = Localization.Translate(ex.Message); } };
            table.ContextMenu.Items.Add(item);
        }
        CopyItem(Tr("复制单元格"), () =>
        {
            if (table.CurrentCell.Item is string[] row && table.CurrentColumn != null) Clipboard.SetText(row[table.Columns.IndexOf(table.CurrentColumn)]);
        });
        CopyItem(Tr("复制所选行"), () => CopyRows(false));
        CopyItem(Tr("复制所选行及表头"), () => CopyRows(true));
        editButton = DbAction(header, "编辑连接…", () =>
        {
            var persisted = workspace.Postgres.FirstOrDefault(x =>
                string.Equals(x["id"]?.ToString(), profile["id"]?.ToString(), StringComparison.OrdinalIgnoreCase));
            if (persisted != null) EditDatabase(persisted);
            else DatabaseDialog(null, false, DatabaseProfiles.Copy(profile, NewId(), name),
                savedId => profile["id"] = savedId);
        });
        editButton.SetResourceReference(ForegroundProperty, "Accent");
        editButton.FontWeight = FontWeights.SemiBold;
        editButton.MaxWidth = 250;
        editButton.Content = new TextBlock { Text = name + "  ⌄", TextTrimming = TextTrimming.CharacterEllipsis };
        header.Children.Add(connectionLabel);
        run = DbAction(toolbar, "运行 SQL", () => Run(false), "Accent");
        run.ToolTip = "Ctrl+Enter";
        allButton = DbAction(toolbar, "运行全部", () => Run(true));
        allButton.ToolTip = "Ctrl+Shift+Enter";
        toolbar.Children.Add(objectTitle);
        refreshButton = DbAction(sideHead, "", () => _ = Execute(new { op = "pg_objects", id }, list: true));
        DockPanel.SetDock(refreshButton, Dock.Right);
        sideHead.Children.Add(caption);
        cancel = DbAction(modes, "停止", () =>
        {
            Core.Call(new { op = "pg_cancel", id }); status.Text = Tr("正在取消");
        });
        DockPanel.SetDock(cancel, Dock.Right);
        cancel.ToolTip = "Ctrl+.";
        panel.PreviewKeyDown += (_, e) =>
        {
            if (busy && Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.OemPeriod) { e.Handled = true; cancel.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); }
        };
        var tabs = new StackPanel { Orientation = Orientation.Horizontal };
        modes.Children.Add(tabs);
        buttons = Enumerable.Range(0, 4).Select(i => DbAction(tabs, "", () => SelectMode(i))).ToArray();
        var filterActions = new DockPanel();
        criteria.Children.Add(filterActions);
        var clear = DbAction(filterActions, "清除", () => { sort.SelectedIndex = filter.SelectedIndex = 0; desc.IsChecked = false; value.Clear(); popup.IsOpen = false; Preview(0, true); });
        var applyButton = ButtonFor(filterActions, "应用", () => { popup.IsOpen = false; Preview(0, true); });
        applyButton.HorizontalAlignment = HorizontalAlignment.Right;
        applyButton.IsDefault = true;
        criteria.PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) { popup.IsOpen = false; filterButton.Focus(); e.Handled = true; } };
        prev = DbAction(pages, "", () => Preview(Math.Max(0, offset - 20)));
        pages.Children.Add(range);
        next = DbAction(pages, "", () => Preview(offset + 20));
        pages.Children.Add(warning);
        void SelectMode(int requested)
        {
            if (busy) return;
            if (requested != 3) { Browse(requested); return; }
            if (mode != 3)
            {
                SavePosition(); mode = 3; State(false);
                columns = []; exported = []; locators = []; table.ItemsSource = null; table.Columns.Clear();
                export.IsEnabled = false; status.Text = empty.Text = "";
            }
            editor.Focus();
        }
        void UpdateRun() => run.IsEnabled = allButton.IsEnabled = !busy && !string.IsNullOrWhiteSpace(editor.Text);
        editor.TextChanged += (_, _) => UpdateRun();
        void State(bool running)
        {
            busy = running;
            progress.Visibility = running ? Visibility.Visible : Visibility.Collapsed;
            bool sql = mode == 3;
            if (!sql && editor.Visibility == Visibility.Visible) editorHeight = body.RowDefinitions[0].Height;
            if (sql && editor.Visibility == Visibility.Collapsed) body.RowDefinitions[0].Height = editorHeight;
            body.RowDefinitions[0].MinHeight = sql ? 100 : 0;
            if (!sql) body.RowDefinitions[0].Height = new GridLength(0);
            editor.Visibility = splitter.Visibility = run.Visibility = allButton.Visibility = sql ? Visibility.Visible : Visibility.Collapsed;
            objectTitle.Visibility = sql ? Visibility.Collapsed : Visibility.Visible;
            objectTitle.Text = current?.ToString();
            filterButton.Visibility = refresh.Visibility = pages.Visibility = mode == 0 ? Visibility.Visible : Visibility.Collapsed;
            for (int i = 0; i < 4; i++)
            {
                var button = buttons[i];
                button.IsEnabled = !running && (i == 3 || current != null);
                button.SetResourceReference(ForegroundProperty, i == mode ? "Accent" : "Secondary");
                button.SetResourceReference(BorderBrushProperty, "Accent");
                button.BorderThickness = new Thickness(0, 0, 0, i == mode ? 2 : 0);
                button.Padding = new Thickness(14, 3, 14, 3);
            }
            cancel.IsEnabled = running;
            export.IsEnabled = !running && columns.Length > 0;
            filterButton.IsEnabled = !running && sort.Items.Count > 0;
            refresh.IsEnabled = pages.IsEnabled = refreshButton.IsEnabled = editButton.IsEnabled = criteria.IsEnabled = objects.IsEnabled = !running;
            UpdateRun();
        }
        async Task Execute(object request, bool list = false, bool preview = false)
        {
            if (busy || closed) return;
            State(true); status.Text = Tr("正在执行");
            if (!list) { SavePosition(); empty.Text = range.Text = ""; prev.IsEnabled = next.IsEnabled = false; export.IsEnabled = false; columns = []; exported = []; table.ItemsSource = null; table.Columns.Clear(); locators = []; }
            try
            {
                var response = await Task.Run(() => Core.Call(request));
                if (closed) return;
                var raw = response.GetProperty("rows").EnumerateArray().Select(row => row.EnumerateArray().Select(x => x.GetString()).ToArray()).ToArray();
                var rows = raw.Select(row => row.Select(v => v ?? "NULL").ToArray()).ToArray();
                var limited = response.GetProperty("limited").GetBoolean();
                if (list)
                {
                    entries = rows.Select(x => new DbObject(x[0], x[1], x[2])).ToList(); Filter();
                    status.Text = $"{entries.Count} " + Tr("对象") + (limited ? " · " + Tr("对象列表已达到上限") : ""); return;
                }
                columns = response.GetProperty("columns").EnumerateArray().Select(x => x.GetProperty("name").GetString() ?? "").ToArray();
                for (int i = 0; i < columns.Length; i++)
                    table.Columns.Add(new DataGridTextColumn { Header = columns[i], Binding = new Binding($"[{i}]"), MinWidth = 80, MaxWidth = 340 });
                table.ItemsSource = rows; exported = raw; export.IsEnabled = columns.Length > 0;
                resultKey = (mode, mode == 3 ? null : current);
                if (positions.TryGetValue(resultKey, out var previous))
                {
                    for (int i = 0; i < Math.Min(previous.Widths.Length, table.Columns.Count); i++)
                        if (previous.Widths[i] > 0) table.Columns[i].Width = new DataGridLength(previous.Widths[i]);
                    _ = table.Dispatcher.InvokeAsync(() =>
                    {
                        if (closed || table.ItemsSource != rows) return;
                        var scroll = DbScroll(table);
                        scroll?.ScrollToHorizontalOffset(previous.X);
                        scroll?.ScrollToVerticalOffset(previous.Y);
                    }, System.Windows.Threading.DispatcherPriority.Loaded);
                }
                if (preview)
                {
                    locators = response.TryGetProperty("locators", out var keys) ? keys.EnumerateArray().Select(k => k.GetString()).ToArray() : [];
                    foreach (var combo in new[] { sort, filter })
                    {
                        var applied = browseOptions[current!];
                        string old = combo == sort ? applied.Sort : applied.Filter;
                        combo.ItemsSource = new[] { Tr(combo == sort ? "默认排序" : "不限列") }.Concat(columns).ToArray();
                        combo.SelectedItem = old; if (combo.SelectedIndex < 0) combo.SelectedIndex = 0;
                    }
                    range.Text = rows.Length == 0 ? "—" : $"{offset + 1}–{offset + rows.Length}"; prev.IsEnabled = offset > 0; next.IsEnabled = limited;
                }
                empty.Text = rows.Length == 0 && columns.Length > 0 ? Tr("没有结果", "No results") : "";
                status.Text =
                    (columns.Length > 0 || response.GetProperty("row_result").GetBoolean() ? $"{rows.Length} " + Tr("行") : Tr("影响行数") + " " + response.GetProperty("affected")) +
                    (limited && !preview ? " · " + Tr("结果已达到上限") : "") + (response.GetProperty("mixed").GetBoolean() ? " · " + Tr("多组结果，仅显示首组") : "");
            }
            catch (Exception ex) { if (!closed) { status.Text = Tr(ex.Message); if (list) { objectStatus.Text = status.Text; objectStatus.Visibility = Visibility.Visible; } } }
            finally { State(false); }
        }
        void Run(bool all)
        {
            if (busy || closed) return;
            var sql = all ? editor.Text : editor.SelectionLength > 0 ? editor.SelectedText : DatabaseSql.Current(editor.Text, editor.CaretOffset, mysql);
            if (string.IsNullOrWhiteSpace(sql)) { status.Text = Tr("请选择 SQL，或点击运行全部"); return; }
            var scope = all ? Tr("运行全部", "Run all") : editor.SelectionLength > 0
                ? Tr("选中语句", "Selection") : Tr("当前语句", "Current statement");
            if (writable && Core.Call(new { op = "pg_review", sql }).GetProperty("confirm").GetBoolean() &&
               MessageBox.Show(this, $"{name} / {database}\n{scope}\n" + Tr("此操作可能更改数据，执行后无法保证撤销。"), Tr("确认执行 SQL？"),
               MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
            _ = Execute(new { op = "pg_query", id, sql });
        }
        editor.PreviewKeyDown += (_, e) =>
        {
            bool all = Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift);
            if (e.Key != Key.Enter || (!all && Keyboard.Modifiers != ModifierKeys.Control)) return;
            e.Handled = true;
            try { Run(all); } catch (Exception ex) { status.Text = Localization.Translate(ex.Message); }
        };
        void Preview(int start, bool apply = false)
        {
            if (current == null || busy) return;
            offset = start;
            if (apply || !browseOptions.ContainsKey(current))
                browseOptions[current] = (offset, sort.SelectedIndex > 0 ? sort.SelectedItem!.ToString()! : "", desc.IsChecked == true, filter.SelectedIndex > 0 ? filter.SelectedItem!.ToString()! : "", value.Text);
            var options = browseOptions[current] with { Offset = offset };
            browseOptions[current] = options;
            desc.IsChecked = options.Desc;
            value.Text = options.Value;
            _ = Execute(new
            {
                op = "pg_preview",
                id,
                schema = current.Schema,
                table = current.Table,
                offset,
                sort_column = options.Sort,
                descending = options.Desc,
                filter_column = options.Filter,
                filter_value = options.Value
            }, preview: true);
        }
        string Literal(string s) => mysql ? "X'" + Convert.ToHexString(Encoding.UTF8.GetBytes(s)) + "'" : "E'" + s.Replace("\\", "\\\\").Replace("'", "''") + "'";
        void Browse(int target)
        {
            if (busy || ((objects.SelectedItem as TreeViewItem)?.Tag as DbObject ?? current) is not DbObject obj) return;
            mode = target;
            if (current != obj) { offset = browseOptions.GetValueOrDefault(obj).Offset; sort.SelectedIndex = filter.SelectedIndex = -1; desc.IsChecked = false; value.Clear(); }
            current = obj;
            if (mode == 0) { Preview(offset); return; }
            string schema = Literal(obj.Schema), relation = Literal(obj.Table);
            string sql = mode == 1 ? $"SELECT column_name,data_type,is_nullable,column_default FROM information_schema.columns WHERE table_schema={schema} AND table_name={relation} ORDER BY ordinal_position" :
                mysql ? $"SELECT INDEX_NAME,COLUMN_NAME,SEQ_IN_INDEX,NON_UNIQUE,INDEX_TYPE FROM information_schema.statistics WHERE table_schema={schema} AND table_name={relation} ORDER BY INDEX_NAME,SEQ_IN_INDEX" :
                $"SELECT indexname,indexdef FROM pg_catalog.pg_indexes WHERE schemaname={schema} AND tablename={relation} ORDER BY indexname";
            _ = Execute(new { op = "pg_query", id, sql });
        }
        columnStyle.Setters.Add(new EventSetter(Button.ClickEvent, new RoutedEventHandler((sender, _) =>
        {
            if (mode != 0 || busy || sender is not System.Windows.Controls.Primitives.DataGridColumnHeader cell || cell.Column == null) return;
            int column = table.Columns.IndexOf(cell.Column);
            if (column < 0 || column >= columns.Length) return;
            desc.IsChecked = sort.SelectedIndex == column + 1 && desc.IsChecked != true;
            sort.SelectedIndex = column + 1;
            Preview(0, true);
        })));
        table.ColumnHeaderStyle = columnStyle;
        objects.KeyDown += (_, e) => { if (e.Key == Key.Enter) { Browse(0); e.Handled = true; } };
        table.MouseDoubleClick += async (_, e) =>
        {
            var target = e.OriginalSource as DependencyObject;
            while (target is Visual && target is not DataGridCell) target = VisualTreeHelper.GetParent(target);
            if (target is not DataGridCell) return;
            if (busy || closed || table.CurrentItem is not string[] values || table.CurrentColumn == null) return;
            int row = table.Items.IndexOf(values), col = table.Columns.IndexOf(table.CurrentColumn);
            if (col < 0 || col >= values.Length) return;
            var text = values[col];
            if (row >= 0 && row < locators.Length && locators[row] is string locator && current != null)
            {
                State(true);
                var request = new { op = "pg_preview", id, schema = current.Schema, table = current.Table, locator, detail_column = columns[col] };
                try
                {
                    var detail = await Task.Run(() => Core.Call(request));
                    if (closed || locked) return;
                    text = (detail.GetProperty("value").GetString() ?? "NULL") + (detail.GetProperty("limited").GetBoolean() ? "\n" + Tr("长文本详情已达到显示上限") : "");
                }
                catch (Exception ex) { status.Text = Localization.Translate(ex.Message); return; }
                finally { State(false); }
            }
            var detailDialog = Sheet(Tr("单元格详情", "Cell details"), out var fields);
            ((TextBlock)fields.Children[0]).Text = columns[col];
            detailDialog.SetResourceReference(BackgroundProperty, "Panel");
            detailDialog.Width = 510;
            var detailText = new TextBox { IsReadOnly = true, Text = text, FontFamily = editor.FontFamily, TextWrapping = TextWrapping.Wrap, Height = 180, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            System.Windows.Automation.AutomationProperties.SetName(detailText, columns[col]);
            fields.Children.Add(detailText);
            var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            fields.Children.Add(actions);
            ButtonFor(actions, "复制", () => Clipboard.SetText(text));
            ButtonFor(actions, "关闭", detailDialog.Close).IsDefault = true;
            detailDialog.ShowDialog();
        };
        void Relabel()
        {
            header.Height = workspace.Display.Compact ? 36 : 44;
            modes.Height = toolbar.Height = workspace.Display.Compact ? 32 : 39;
            badge.Text = writable ? Tr("读写", "Read/write") : Tr("只读");
            var shade = ((SolidColorBrush)FindResource(writable ? "Warning" : "Accent")).Clone();
            shade.Opacity = 0.11; chip.Background = shade;
            tls.Text = profile["tls"]?.ToString() == "disable" ? Tr("TLS 已关闭", "TLS off") + "   " : "";
            connectionLabel.Text = "/  " + database;
            editButton.ToolTip = Tr("编辑连接…");
            caption.Text = Tr("数据库对象", "Database objects");
            search.ToolTip = placeholder.Text = Tr("搜索表或视图", "Search tables or views");
            System.Windows.Automation.AutomationProperties.SetName(search, placeholder.Text);
            allButton.Content = Tr("运行全部");
            DbIcon(refreshButton, "\uE72C", Tr("刷新对象"));
            DbIcon(refresh, "\uE72C", Tr("刷新", "Refresh"));
            DbIcon(filterButton, "\uE71C", Tr("筛选", "Filter"));
            DbIcon(prev, "\uE76B", Tr("上一页"));
            DbIcon(next, "\uE76C", Tr("下一页"));
            warning.Text = Tr("预览值可能已截断", "Preview may be truncated");
            for (int i = 0; i < 4; i++) buttons[i].Content = Tr(new[] { "数据", "结构", "索引", "SQL" }[i]);
            applyButton.Content = Tr("应用"); clear.Content = Tr("清除", "Clear");
            sortLabel.Text = Tr("排序", "Sort"); filterLabel.Text = Tr("筛选", "Filter");
            desc.Content = Tr("降序"); desc.Foreground = Foreground;
            filter.ToolTip = Tr("筛选列"); sort.ToolTip = Tr("排序列"); value.ToolTip = Tr("筛选值");
            foreach (var combo in new[] { sort, filter })
            {
                if (combo.ItemsSource == null) continue;
                int index = combo.SelectedIndex;
                combo.ItemsSource = new[] { Tr(combo == sort ? "默认排序" : "不限列") }.Concat(columns).ToArray();
                combo.SelectedIndex = index;
            }
            int position = 0;
            foreach (MenuItem option in table.ContextMenu.Items) option.Header = Tr(new[] { "复制单元格", "复制所选行", "复制所选行及表头" }[position++]);
            highlight.Light = workspace.Light; editor.TextArea.TextView.Redraw();
            foreach (var input in new Control[] { sort, filter, value }) System.Windows.Automation.AutomationProperties.SetName(input, input.ToolTip.ToString());
            export.Content = Tr("导出 CSV"); run.Content = "▶  " + Tr("运行 SQL", "Run SQL"); cancel.Content = Tr("停止", "Stop");
            Filter();
        }
        Relabel(); PreferencesChanged += Relabel;
        panel.Tag = new DatabaseState(profile, mysql ? "MySQL" : "PostgreSQL", sidebar, () => !string.IsNullOrWhiteSpace(editor.Text), () => busy);
        AddToolTab(name, panel, () => { PreferencesChanged -= Relabel; closed = true; Core.Call(new { op = "pg_close", id }); });
        search.TextChanged += (_, _) => Filter();
        State(false); _ = Execute(new { op = "pg_objects", id }, list: true);
    }
}
