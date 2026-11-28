using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using WinForms = System.Windows.Forms;

namespace TaskPanel;

internal sealed class Preferences
{
    public string? ListId { get; set; }
    public bool Night { get; set; }
    public double Opacity { get; set; } = .96;
    private static readonly string PathName = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TaskPanel", "preferences.json");

    public static Preferences Load()
    {
        try { return JsonSerializer.Deserialize<Preferences>(File.ReadAllText(PathName)) ?? new(); }
        catch { return new(); }
    }

    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(PathName)!);
        File.WriteAllText(PathName, JsonSerializer.Serialize(this));
    }
}

internal static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        var application = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        bool smoke = args.Contains("--smoke-test");
        using var window = new Notebook(smoke);
        if (smoke)
        {
            window.ContentRendered += (_, _) =>
            {
                try
                {
                    window.SmokeTest();
                    application.Shutdown(0);
                }
                catch (Exception e)
                {
                    File.WriteAllText("smoke-error.txt", e.ToString());
                    application.Shutdown(1);
                }
            };
        }
        return application.Run(window);
    }
}

internal sealed class Notebook : Window, IDisposable
{
    private const int ExtendedStyle = -20;
    private const int TransparentToInput = 0x20;

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
    private static extern int GetWindowStyle(IntPtr handle, int index);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongW", SetLastError = true)]
    private static extern int SetWindowStyle(IntPtr handle, int index, int style);

    private const string DragFormat = "TaskPanel.TaskRow";
    private readonly GoogleTasks google = new();
    private readonly Preferences prefs;
    private readonly WinForms.NotifyIcon tray = new();
    private readonly DispatcherTimer poll = new() { Interval = TimeSpan.FromSeconds(60) };
    private readonly bool smoke;
    private readonly DockPanel page = new();
    private readonly DockPanel titleBar = new();
    private readonly WrapPanel controls = new();
    private readonly ComboBox chooser = new() { MinWidth = 178, DisplayMemberPath = "Title", SelectedValuePath = "Id" };
    private readonly StackPanel rows = new();
    private readonly ScrollViewer scroll;
    private readonly TextBox draft = new() { MinWidth = 100 };
    private readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap, Margin = new(0, 6, 0, 0), FontSize = 11 };
    private readonly TextBlock parentLabel = new() { TextWrapping = TextWrapping.Wrap };
    private readonly StackPanel footer = new();
    private readonly StackPanel loginArea = new();
    private readonly Border sheet;
    private readonly List<TaskRow> lists = new();
    private List<TaskRow> tasks = new();
    private string? listId;
    private TaskRow? parent;
    private bool busy, choosing, quitting;
    private TaskRow? dragging;
    private Brush Ink => Paint(prefs.Night ? "#EEE7D4" : "#25352C");
    private Brush Accent => Paint(prefs.Night ? "#A4EFDF" : "#165D4E");
    private Brush Rule => Paint(prefs.Night ? "#414A40" : "#DBD1BB");
    private Brush ControlFill => Paint(prefs.Night ? "#34483E" : "#EDE8D5");
    private static Brush Paint(string color) => (Brush)new BrushConverter().ConvertFromString(color)!;

    public Notebook(bool smoke)
    {
        this.smoke = smoke;
        prefs = smoke ? new() : Preferences.Load();
        Title = "TaskPanel";
        Width = 372; Height = 455; MinWidth = 325; MinHeight = 300;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Topmost = true;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        ResizeMode = ResizeMode.CanResizeWithGrip;
        Opacity = Math.Clamp(prefs.Opacity, .35, 1);
        Icon = BitmapFrame.Create(new Uri("pack://application:,,,/TaskPanel.ico"));
        FontFamily = new FontFamily("Segoe UI");
        FontSize = 13;

        var title = new TextBlock { Text = "TaskPanel", FontWeight = FontWeights.SemiBold, FontSize = 15, VerticalAlignment = VerticalAlignment.Center };
        var more = Button("…", () => controls.Visibility = controls.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible);
        more.ToolTip = "Panel controls";
        DockPanel.SetDock(more, Dock.Right); titleBar.Children.Add(more);
        titleBar.Background = Brushes.Transparent;
        titleBar.Children.Add(title);
        title.MouseLeftButtonDown += MoveWindow;
        titleBar.MouseLeftButtonDown += MoveWindow;
        Top(titleBar);
        controls.Visibility = Visibility.Collapsed;
        controls.Children.Add(Button("Day / Night", () => { prefs.Night = !prefs.Night; ApplyTheme(); Save(); }));
        controls.Children.Add(new TextBlock { Text = "Opacity", Margin = new(8, 7, 4, 0) });
        var slider = new Slider { Minimum = .35, Maximum = 1, Value = Opacity, Width = 65, Height = 22, Margin = new(0, 5, 4, 0) };
        System.Windows.Automation.AutomationProperties.SetName(slider, "Opacity");
        slider.ValueChanged += (_, _) => { Opacity = slider.Value; prefs.Opacity = slider.Value; };
        slider.PreviewMouseLeftButtonUp += (_, _) => Save();
        slider.KeyUp += (_, _) => Save();
        controls.Children.Add(slider);
        controls.Children.Add(Button("Hide", Hide));
        Top(controls);

        var listBar = new StackPanel { Orientation = Orientation.Horizontal, Margin = new(0, 8, 0, 4) };
        listBar.Children.Add(new TextBlock { Text = "List", VerticalAlignment = VerticalAlignment.Center, Margin = new(0, 0, 8, 0) });
        listBar.Children.Add(chooser);
        chooser.SelectionChanged += (_, _) =>
        {
            if (!choosing && !busy && chooser.SelectedValue is string id) _ = Work(() => SelectList(id));
        };
        Top(listBar);

        loginArea.Children.Add(new TextBlock { Text = "Your tasks", FontFamily = new FontFamily("Georgia"), FontSize = 21, Margin = new(0, 7, 0, 8) });
        loginArea.Children.Add(Button("Sign in with Google", () => _ = Work(SignIn)));
        loginArea.Children.Add(new TextBlock { Text = "On first use, choose your Google Desktop client JSON.", TextWrapping = TextWrapping.Wrap, Margin = new(0, 5, 0, 8) });
        Top(loginArea);

        footer.Children.Add(parentLabel);
        var compose = new DockPanel { Margin = new(0, 6, 0, 3) };
        var add = Button("Add", Add);
        DockPanel.SetDock(add, Dock.Right); compose.Children.Add(add);
        compose.Children.Add(draft);
        draft.KeyDown += (_, e) => { if (e.Key == Key.Enter) { Add(); e.Handled = true; } };
        footer.Children.Add(compose);
        var footerActions = new StackPanel { Orientation = Orientation.Horizontal };
        footerActions.Children.Add(Button("Refresh", () => _ = Work(Refresh)));
        footerActions.Children.Add(Button("Cancel subtask", () => SetParent(null)));
        footer.Children.Add(footerActions);
        DockPanel.SetDock(status, Dock.Bottom); page.Children.Add(status);
        DockPanel.SetDock(footer, Dock.Bottom); page.Children.Add(footer);
        scroll = new ScrollViewer { Content = rows, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        page.Children.Add(scroll);
        chooser.Tag = listBar;

        var layout = new Grid();
        var margin = new Border { Width = 1, HorizontalAlignment = HorizontalAlignment.Left, Margin = new(13, 1, 0, 0), Background = Paint("#B68F7C") };
        layout.Children.Add(margin);
        page.Margin = new(23, 8, 12, 10);
        layout.Children.Add(page);
        sheet = new Border { Child = layout, BorderThickness = new(1) };
        Content = sheet;
        ApplyTheme();
        UpdateConnection();

        if (!smoke)
        {
            tray.Icon = new System.Drawing.Icon(Application.GetResourceStream(new Uri("TaskPanel.ico", UriKind.Relative)).Stream);
            tray.Text = "TaskPanel";
            tray.ContextMenuStrip = new WinForms.ContextMenuStrip();
            tray.ContextMenuStrip.Items.Add("Show / hide TaskPanel", null, (_, _) => Dispatcher.Invoke(ShowHide));
            var clickThrough = new WinForms.ToolStripMenuItem("Click-through");
            clickThrough.Click += (_, _) => Dispatcher.Invoke(() =>
            {
                bool next = !clickThrough.Checked;
                SetClickThrough(next);
                clickThrough.Checked = next;
            });
            tray.ContextMenuStrip.Items.Add(clickThrough);
            tray.ContextMenuStrip.Items.Add("Disconnect Google", null, (_, _) => Dispatcher.Invoke(() => {
                if (!busy) _ = Work(() => { google.Disconnect(); tasks.Clear(); lists.Clear(); listId = null; RenderRows(); return Task.CompletedTask; });
            }));
            tray.ContextMenuStrip.Items.Add("Quit", null, (_, _) => Dispatcher.Invoke(() => {
                if (!busy) { quitting = true; Close(); Application.Current.Shutdown(); }
            }));
            tray.DoubleClick += (_, _) => Dispatcher.Invoke(ShowHide);
            tray.Visible = true;
            Loaded += (_, _) => { if (google.HasLogin) _ = Work(Refresh); };
            poll.Tick += (_, _) => { if (google.HasLogin && dragging is null) _ = Work(Refresh); };
            poll.Start();
        }
        Deactivated += (_, _) => controls.Visibility = Visibility.Collapsed;
        Closing += (_, e) => { if (!quitting && !smoke) { e.Cancel = true; Hide(); } };
    }

    private void Top(UIElement item) { DockPanel.SetDock(item, Dock.Top); page.Children.Add(item); }
    private void MoveWindow(object sender, MouseButtonEventArgs e)
    {
        if (e.LeftButton != MouseButtonState.Pressed) return;
        e.Handled = true;
        DragMove();
    }
    private void SetClickThrough(bool enabled)
    {
        var handle = new WindowInteropHelper(this).Handle;
        if (handle == IntPtr.Zero) return;
        int style = GetWindowStyle(handle, ExtendedStyle);
        _ = SetWindowStyle(handle, ExtendedStyle, enabled ? style | TransparentToInput : style & ~TransparentToInput);
    }

    private void ShowHide()
    {
        if (IsVisible) Hide();
        else { Show(); Activate(); }
    }
    private void Save() { if (!smoke) prefs.Save(); }

    private Button Button(string label, Action action)
    {
        var b = new Button { Content = label, Margin = new(2, 2, 2, 2), Padding = new(8, 3, 8, 3), MinHeight = 26 };
        b.Click += (_, _) => action();
        return b;
    }

    private void ApplyTheme()
    {
        Foreground = Ink;
        sheet.BorderBrush = Rule;
        sheet.Background = new LinearGradientBrush(
            ((SolidColorBrush)Paint(prefs.Night ? "#292E28" : "#FFFAEB")).Color,
            ((SolidColorBrush)Paint(prefs.Night ? "#191F1B" : "#F4EAD4")).Color, 75);
        var style = new Style(typeof(Button));
        style.Setters.Add(new Setter(Control.ForegroundProperty, Accent));
        style.Setters.Add(new Setter(Control.BackgroundProperty, ControlFill));
        style.Setters.Add(new Setter(Control.BorderBrushProperty, Rule));
        Resources[typeof(Button)] = style;
        RenderRows();
    }

    private void UpdateConnection()
    {
        bool connected = smoke || google.HasLogin;
        loginArea.Visibility = connected ? Visibility.Collapsed : Visibility.Visible;
        ((StackPanel)chooser.Tag).Visibility = connected ? Visibility.Visible : Visibility.Collapsed;
        scroll.Visibility = connected ? Visibility.Visible : Visibility.Collapsed;
        footer.Visibility = connected ? Visibility.Visible : Visibility.Collapsed;
        page.IsEnabled = !busy;
    }

    private async Task Work(Func<Task> operation)
    {
        if (busy) return;
        busy = true;
        UpdateConnection();
        status.Text = "Working…";
        try { await operation(); status.Text = ""; }
        catch (OperationCanceledException) { status.Text = "The request timed out. Try again."; }
        catch (Exception e) { status.Text = e.Message; }
        finally { busy = false; UpdateConnection(); }
    }

    private async Task SignIn()
    {
        if (!google.HasClient)
        {
            var dialog = new OpenFileDialog { Filter = "Google Desktop client (*.json)|*.json", Title = "Choose your Google Desktop client" };
            if (dialog.ShowDialog(this) != true) return;
            google.ImportClient(dialog.FileName);
        }
        await google.Login();
        await Refresh();
    }

    private async Task Refresh()
    {
        var available = await google.Lists();
        var next = available.FirstOrDefault(l => l.Id == (listId ?? prefs.ListId))?.Id ?? available.FirstOrDefault()?.Id;
        var fresh = next is null ? new List<TaskRow>() : await google.List(next);
        lists.Clear(); lists.AddRange(available);
        choosing = true;
        try { chooser.ItemsSource = lists.ToArray(); chooser.SelectedValue = next; }
        finally { choosing = false; }
        if (next != listId) SetParent(null);
        listId = next;
        prefs.ListId = next;
        Save();
        tasks = fresh;
        RenderRows();
    }

    private async Task SelectList(string next)
    {
        try
        {
            tasks = await google.List(next);
            listId = next;
            prefs.ListId = next;
            Save();
            SetParent(null);
            RenderRows();
        }
        catch
        {
            choosing = true;
            try { chooser.SelectedValue = listId; }
            finally { choosing = false; }
            throw;
        }
    }

    private void SetParent(TaskRow? value)
    {
        parent = value;
        parentLabel.Text = value is null ? "" : "Subtask of " + value.Title;
        parentLabel.Visibility = value is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Add()
    {
        if (listId is not { } id || draft.Text.Trim() is not { Length: > 0 } title) return;
        _ = Work(async () =>
        {
            await google.Add(id, title, parent?.Id);
            draft.Clear(); SetParent(null);
            await SelectList(id);
        });
    }

    private void RenderRows()
    {
        rows.Children.Clear();
        var sorted = tasks.OrderBy(t => t.Position, StringComparer.Ordinal).ToArray();
        var seen = new HashSet<string>();
        var children = sorted.Where(t => t.Parent is not null).ToLookup(t => t.Parent);
        void Visit(TaskRow task, int depth)
        {
            if (!seen.Add(task.Id)) return;
            rows.Children.Add(TaskLine(task, depth));
            foreach (var child in children[task.Id]) Visit(child, depth + 1);
        }
        foreach (var row in sorted.Where(t => t.Parent is null)) Visit(row, 0);
        foreach (var row in sorted) Visit(row, 0);
    }

    private Border TaskLine(TaskRow task, int depth)
    {
        var body = new DockPanel { Margin = new(Math.Min(depth, 5) * 14, 2, 0, 2) };
        var line = new Border { Child = body, BorderBrush = Rule, BorderThickness = new(0, 0, 0, 1),
            Background = Brushes.Transparent, AllowDrop = true, Padding = new(0, 5, 0, 5) };
        var grip = new TextBlock { Text = "⠿", FontSize = 19, Width = 22, Cursor = task.Hidden ? Cursors.Arrow : Cursors.Hand, Foreground = Accent,
            VerticalAlignment = VerticalAlignment.Center, Background = Brushes.Transparent };
        grip.ToolTip = task.Hidden ? "Google archives the order of hidden tasks" : "Drag to reorder within this group";
        Point? down = null;
        grip.PreviewMouseLeftButtonDown += (_, e) =>
        {
            if (!busy && !task.Hidden)
            {
                down = e.GetPosition(grip);
                grip.CaptureMouse();
                e.Handled = true;
            }
        };
        grip.PreviewMouseLeftButtonUp += (_, _) => { down = null; grip.ReleaseMouseCapture(); };
        grip.LostMouseCapture += (_, _) => down = null;
        grip.MouseMove += (_, e) =>
        {
            if (down is not { } start || e.LeftButton != MouseButtonState.Pressed || busy
                || (e.GetPosition(grip) - start).Length < SystemParameters.MinimumVerticalDragDistance) return;
            down = null;
            grip.ReleaseMouseCapture();
            dragging = task;
            try { DragDrop.DoDragDrop(grip, new DataObject(DragFormat, task.Id), DragDropEffects.Move); }
            finally { dragging = null; }
        };
        DockPanel.SetDock(grip, Dock.Left); body.Children.Add(grip);
        var box = new CheckBox { IsChecked = task.Done, Margin = new(2, 0, 7, 0), VerticalAlignment = VerticalAlignment.Center };
        System.Windows.Automation.AutomationProperties.SetName(box, task.Title);
        box.Click += (_, _) =>
        {
            box.IsChecked = task.Done;
            if (listId is { } id) _ = Work(async () => { await google.Toggle(id, task); await SelectList(id); });
        };
        DockPanel.SetDock(box, Dock.Left); body.Children.Add(box);
        if (depth == 0 && !task.Hidden)
        {
            var sub = Button("+", () => { SetParent(task); draft.Focus(); });
            sub.ToolTip = "Add subtask";
            DockPanel.SetDock(sub, Dock.Right); body.Children.Add(sub);
        }
        var text = new TextBlock { Text = task.Title, FontFamily = new FontFamily("Georgia"), FontSize = 15, Foreground = Ink,
            TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };
        if (task.Done) text.TextDecorations = TextDecorations.Strikethrough;
        if (task.Notes.Length > 0) text.ToolTip = task.Notes;
        body.Children.Add(text);
        line.DragOver += (_, e) =>
        {
            bool valid = !busy && dragging is { } source && e.Data.GetDataPresent(DragFormat) && TaskOrder.Move(tasks, source, task).CanMove;
            e.Effects = valid ? DragDropEffects.Move : DragDropEffects.None;
            line.Background = valid ? ControlFill : Brushes.Transparent;
            e.Handled = true;
        };
        line.DragLeave += (_, _) => line.Background = Brushes.Transparent;
        line.Drop += (_, e) =>
        {
            line.Background = Brushes.Transparent;
            if (!busy && e.Data.GetDataPresent(DragFormat) && listId is { } id && dragging is { } source
                && TaskOrder.Move(tasks, source, task) is { CanMove: true } move)
                _ = Work(async () => { await google.Move(id, source, move.Previous); await SelectList(id); });
            e.Handled = true;
        };
        return line;
    }

    internal void SmokeTest()
    {
        var a = new TaskRow("a", "Draft the launch post", null, "1", false, "", false);
        var b = new TaskRow("b", "Publish the post", null, "2", false, "", false);
        var child = new TaskRow("c", "Review a screenshot", "a", "1", false, "", false);
        var hidden = b with { Id = "d", Hidden = true };
        tasks = new() { a, b, child, hidden };
        RenderRows();
        if (rows.Children.Count != 4 || TaskOrder.Move(tasks, a, b) != (true, "b")
            || TaskOrder.Move(tasks, b, a) != (true, null) || TaskOrder.Move(tasks, child, b).CanMove
            || TaskOrder.Move(tasks, a, hidden).CanMove)
            throw new InvalidOperationException("Windows window or reorder smoke check failed.");
        prefs.Night = true;
        ApplyTheme();
        page.Measure(new Size(325, 300));
        if (rows.Children.Count != 4) throw new InvalidOperationException("Night mode lost task rows.");
        var handle = new WindowInteropHelper(this).Handle;
        SetClickThrough(true);
        if ((GetWindowStyle(handle, ExtendedStyle) & TransparentToInput) == 0)
            throw new InvalidOperationException("Click-through did not enable.");
        SetClickThrough(false);
        if ((GetWindowStyle(handle, ExtendedStyle) & TransparentToInput) != 0)
            throw new InvalidOperationException("Click-through did not restore input.");
        quitting = true;
    }

    public void Dispose()
    {
        poll.Stop();
        tray.Visible = false;
        tray.Dispose();
    }
}
