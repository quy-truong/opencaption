using System.ComponentModel;
using System.IO;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;

namespace OpenCaption;

public partial class GlossaryWindow : Window
{
    private readonly GlossaryLibrary _library;
    private GlossaryFile? _selected;
    private bool _updating;

    internal GlossaryWindow(GlossaryLibrary library)
    {
        _library = library;
        InitializeComponent();
        Open(library.Active ?? library.Files.FirstOrDefault());
    }

    private bool IsSaved => _selected is { } selected && _library.Files.Any(file => file.Id == selected.Id);
    private bool HasChanges => _selected is { } selected &&
        (!IsSaved || FileNameInput.Text != selected.Name ||
         Editor.Text.ReplaceLineEndings("\n") != selected.Markdown.ReplaceLineEndings("\n"));

    private void RefreshList()
    {
        _updating = true;
        var files = _library.Files.AsEnumerable();
        if (_selected is { } draft && !IsSaved) files = files.Append(draft);
        var rows = files.Select(file => new FileRow(file, file.Id == _library.Active?.Id ? "✓" : "")).ToArray();
        FileList.ItemsSource = rows;
        FileList.SelectedItem = rows.FirstOrDefault(row => row.File.Id == _selected?.Id);
        _updating = false;
        UpdateControls();
    }

    private void UpdateControls()
    {
        if (SaveButton is null) return;
        SaveButton.IsEnabled = HasChanges;
        CancelButton.IsEnabled = HasChanges;
        UseButton.IsEnabled = IsSaved;
        DeleteButton.IsEnabled = IsSaved;
        UseButton.Content = _selected is not null && _selected.Id == _library.Active?.Id
            ? "Stop using glossary" : "Use for translation";
    }

    private void Open(GlossaryFile? file)
    {
        _selected = file;
        _updating = true;
        FileNameInput.Text = file?.Name ?? "";
        Editor.Text = file?.Markdown.ReplaceLineEndings(Environment.NewLine) ?? "";
        Details.Visibility = file is null ? Visibility.Collapsed : Visibility.Visible;
        Empty.Visibility = file is null ? Visibility.Visible : Visibility.Collapsed;
        _updating = false;
        SetPreview(!string.IsNullOrWhiteSpace(Editor.Text));
        RefreshList();
    }

    private void SetPreview(bool visible)
    {
        Editor.Visibility = visible ? Visibility.Collapsed : Visibility.Visible;
        Preview.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
        EditButton.Background = visible ? ColorBrush("#373D42") : ColorBrush("#075FC1");
        PreviewButton.Background = visible ? ColorBrush("#075FC1") : ColorBrush("#373D42");
        if (visible) Preview.Document = Render(Editor.Text);
    }

    private static Brush ColorBrush(string color) =>
        (Brush)new BrushConverter().ConvertFromString(color)!;

    private static FlowDocument Render(string markdown)
    {
        var document = new FlowDocument
        {
            FontFamily = new FontFamily("Segoe UI"), FontSize = 14,
            Foreground = ColorBrush("#FAF7F2"), PagePadding = new Thickness(12)
        };
        if (string.IsNullOrWhiteSpace(markdown))
            document.Blocks.Add(new Paragraph(new Run("No glossary yet")) { Foreground = ColorBrush("#C7CDD1") });
        foreach (var block in GlossaryMarkdown.Parse(markdown))
        {
            if (block.Rows is { } rows)
            {
                var table = new Table { CellSpacing = 1 };
                foreach (var _ in rows[0]) table.Columns.Add(new TableColumn());
                var group = new TableRowGroup();
                table.RowGroups.Add(group);
                foreach (var row in rows)
                {
                    var heading = group.Rows.Count == 0;
                    var tableRow = new TableRow { Background = ColorBrush(heading ? "#50595D" : "#373F43") };
                    foreach (var value in row)
                        tableRow.Cells.Add(new TableCell(new Paragraph(new Run(GlossaryMarkdown.Plain(value))))
                        {
                            Padding = new Thickness(8), FontWeight = heading ? FontWeights.SemiBold : FontWeights.Normal
                        });
                    group.Rows.Add(tableRow);
                }
                document.Blocks.Add(table);
                continue;
            }
            var line = block.Text ?? "";
            if (line.Length == 0 && !block.IsCode) continue;
            var headingMatch = Regex.Match(line, @"^(#{1,6})\s+(.+)$");
            var paragraph = new Paragraph { Margin = new Thickness(0, 0, 0, 6) };
            if (block.IsCode)
            {
                paragraph.FontFamily = new FontFamily("Consolas");
            }
            else if (headingMatch.Success)
            {
                paragraph.FontSize = headingMatch.Groups[1].Length == 1 ? 22 : 16;
                paragraph.FontWeight = FontWeights.SemiBold;
                line = headingMatch.Groups[2].Value;
            }
            else if (Regex.IsMatch(line, @"^[-+*]\s+"))
            {
                line = "•  " + line[2..];
            }
            paragraph.Inlines.Add(new Run(block.IsCode ? line : GlossaryMarkdown.Plain(line)));
            document.Blocks.Add(paragraph);
        }
        return document;
    }

    private bool Save()
    {
        if (_selected is null) return false;
        try
        {
            _selected = _library.Save(_selected with
            {
                Name = FileNameInput.Text,
                Markdown = Editor.Text.ReplaceLineEndings("\n")
            });
            FileNameInput.Text = _selected.Name;
            SetPreview(true);
            RefreshList();
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            ShowError(error);
            return false;
        }
    }

    private bool CanLeave()
    {
        if (!HasChanges) return true;
        return MessageBox.Show(this, "Save this glossary before continuing?", "Save changes?",
            MessageBoxButton.YesNoCancel, MessageBoxImage.Question) switch
        {
            MessageBoxResult.Yes => Save(),
            MessageBoxResult.No => true,
            _ => false
        };
    }

    private void ShowError(Exception error) =>
        MessageBox.Show(this, error.Message, "Glossary", MessageBoxButton.OK, MessageBoxImage.Error);

    private void FileSelected(object sender, SelectionChangedEventArgs args)
    {
        if (_updating || FileList.SelectedItem is not FileRow row || row.File.Id == _selected?.Id) return;
        if (CanLeave()) Open(row.File);
        else RefreshList();
    }

    private void NewClicked(object sender, RoutedEventArgs args)
    {
        if (!CanLeave()) return;
        Open(_library.NewFile());
        FileNameInput.Focus();
        FileNameInput.SelectAll();
    }

    private void UseClicked(object sender, RoutedEventArgs args)
    {
        if (_selected is not { } selected || (HasChanges && !Save())) return;
        try { _library.ToggleActive(selected.Id); RefreshList(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException) { ShowError(error); }
    }

    private void DeleteClicked(object sender, RoutedEventArgs args)
    {
        if (_selected is not { } selected || MessageBox.Show(this, $"Delete “{selected.Name}”?", "Delete glossary?",
            MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        try
        {
            _library.Remove(selected.Id);
            Open(_library.Active ?? _library.Files.FirstOrDefault());
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException) { ShowError(error); }
    }

    private void CancelClicked(object sender, RoutedEventArgs args) =>
        Open(IsSaved ? _selected : _library.Active ?? _library.Files.FirstOrDefault());

    private void DraftChanged(object sender, TextChangedEventArgs args) { if (!_updating) UpdateControls(); }
    private void EditClicked(object sender, RoutedEventArgs args) { SetPreview(false); Editor.Focus(); }
    private void PreviewClicked(object sender, RoutedEventArgs args) => SetPreview(true);
    private void ClearClicked(object sender, RoutedEventArgs args) { Editor.Clear(); SetPreview(false); Editor.Focus(); }
    private void SaveClicked(object sender, RoutedEventArgs args) => Save();
    private void DoneClicked(object sender, RoutedEventArgs args) => Close();
    private void WindowClosing(object? sender, CancelEventArgs args) => args.Cancel = !CanLeave();

    private sealed record FileRow(GlossaryFile File, string Marker)
    {
        public override string ToString() => Marker.Length == 0 ? File.Name : $"{File.Name}, active";
    }
}
