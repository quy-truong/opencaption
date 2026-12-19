using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;

namespace OpenCaption;

public partial class MainWindow : Window, INotifyPropertyChanged
{
    private readonly ObservableCollection<CaptionEntry> _history = [];
    private CaptionEntry? _currentCaption;
    private readonly Stopwatch _clock = new();
    private CancellationTokenSource? _session;
    private string? _whisperPath;
    private bool _paused;
    private int _captureRevision;
    private bool _ready;
    private bool _closeAfterStop;

    private static readonly string PreferencesPath = Path.Combine(Whisper.DataDirectory, "windows-settings.json");
    private static readonly LanguageChoice[] Languages =
    [
        new("Automatic", "auto"), new("Chinese", "zh"), new("English", "en"),
        new("French", "fr"), new("German", "de"), new("Japanese", "ja"),
        new("Korean", "ko"), new("Spanish", "es"), new("Vietnamese", "vi")
    ];

    public MainWindow()
    {
        InitializeComponent();
        DataContext = this;
        HistoryList.ItemsSource = _history;
        RecognitionLanguageSelector.ItemsSource = Languages;
        RestorePreferences();
        SourceInitialized += (_, _) => ApplyPin();
        Deactivated += (_, _) =>
        {
            if (Pin.IsChecked == true) ApplyPin();
        };
        _ready = true;
        BilingualChanged(this, new RoutedEventArgs());
    }

    public event PropertyChangedEventHandler? PropertyChanged;
    public bool ShowOriginal => Bilingual.IsChecked == true &&
        TargetMode.SelectedIndex == 0 && (RecognitionLanguageSelector.SelectedValue as string) != "en";

    private async void Start(object sender, RoutedEventArgs args)
    {
        if (_session is not null) return;
        var executable = Whisper.FindExecutable(_whisperPath);
        if (executable is null)
        {
            MessageBox.Show(this, "Select whisper-cli.exe from the Windows whisper.cpp release using Whisper setup.",
                "Whisper Local", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        string? file = null;
        if (SourceMode.SelectedIndex == 1)
        {
            var picker = new OpenFileDialog { Filter = "Audio files|*.wav;*.mp3;*.m4a;*.aac;*.wma|All files|*.*" };
            if (picker.ShowDialog(this) != true) return;
            file = picker.FileName;
        }
        if (!System.IO.File.Exists(Whisper.ModelPath) &&
            MessageBox.Show(this, "Download the multilingual Whisper Base model (approximately 142 MiB)?",
                "Whisper Local", MessageBoxButton.OKCancel, MessageBoxImage.Question) != MessageBoxResult.OK)
            return;

        var language = (string?)RecognitionLanguageSelector.SelectedValue ?? "ja";
        var translate = TargetMode.SelectedIndex == 0 && language != "en";
        using var session = new CancellationTokenSource();
        _session = session;
        _paused = false;
        var token = session.Token;
        SetSessionControls(running: true, starting: true);
        try
        {
            if (!System.IO.File.Exists(Whisper.ModelPath))
            {
                SetStatus("Downloading Whisper…");
                await Whisper.DownloadModel(new Progress<string>(text =>
                {
                    if (_session == session && !session.IsCancellationRequested && !PauseButton.IsEnabled)
                        SetStatus(text);
                }), token);
            }
            _history.Clear();
            _currentCaption = null;
            ExportButton.IsEnabled = false;
            OriginalCaption.Text = "";
            Caption.Text = "Waiting for audio…";
            SetSessionControls(running: true, starting: false);
            _clock.Restart();
            SetStatus("Listening");

            await Task.Run(async () =>
            {
                var chunks = file is null ? Audio.Playback(token) : Audio.File(file, token);
                await foreach (var chunk in chunks.WithCancellation(token))
                {
                    var revision = Volatile.Read(ref _captureRevision);
                    if (Volatile.Read(ref _paused) || !Audio.ContainsAudio(chunk)) continue;
                    var wave = Audio.ToWave(chunk);
                    var original = await Whisper.Recognize(executable, wave, language, false, token);
                    if (string.IsNullOrWhiteSpace(original)) continue;
                    var translation = translate
                        ? await Whisper.Recognize(executable, wave, language, true, token)
                        : original;
                    if (string.IsNullOrWhiteSpace(translation)) translation = original;
                    await Dispatcher.InvokeAsync(() =>
                    {
                        if (!token.IsCancellationRequested && !_paused && revision == _captureRevision)
                            AppendCaption(original, translation);
                    });
                }
            }, token);
            SetStatus("Finished");
        }
        catch (Exception) when (token.IsCancellationRequested)
        {
            SetStatus("Ready");
        }
        catch (Exception error)
        {
            SetStatus("Session error");
            MessageBox.Show(this, error.Message, "OpenCaption", MessageBoxButton.OK, MessageBoxImage.Error);
        }
        finally
        {
            _clock.Stop();
            _session = null;
            SetSessionControls(running: false, starting: false);
            if (_closeAfterStop) Close();
        }
    }

    private void AppendCaption(string original, string translation)
    {
        if (_currentCaption is { } previous)
        {
            var scroll = FindScrollViewer(HistoryList);
            var follow = scroll is null || scroll.ScrollableHeight - scroll.VerticalOffset <= 12;
            _history.Add(previous);
            if (follow && HistoryRow.Height.Value > 0) HistoryList.ScrollIntoView(previous);
        }
        var timestamp = _clock.Elapsed.ToString(_clock.Elapsed.TotalHours >= 1 ? @"h\:mm\:ss" : @"mm\:ss");
        _currentCaption = new CaptionEntry(timestamp, original, translation);
        OriginalCaption.Text = original;
        Caption.Text = translation;
        ExportButton.IsEnabled = true;
    }

    private void Pause(object sender, RoutedEventArgs args)
    {
        _paused = !_paused;
        Interlocked.Increment(ref _captureRevision);
        PauseButton.Content = _paused ? "Resume" : "Pause";
        SetStatus(_paused ? "Paused" : "Listening");
    }

    private void Stop(object sender, RoutedEventArgs args)
    {
        StopButton.IsEnabled = false;
        _session?.Cancel();
    }

    private void SetSessionControls(bool running, bool starting)
    {
        Options.IsEnabled = RuntimeButton.IsEnabled = !running;
        StartButton.Visibility = running ? Visibility.Collapsed : Visibility.Visible;
        PauseButton.Visibility = StopButton.Visibility = running ? Visibility.Visible : Visibility.Collapsed;
        PauseButton.IsEnabled = running && !starting;
        PauseButton.Content = "Pause";
        StopButton.IsEnabled = running;
    }

    private void SetStatus(string text)
    {
        Status.Text = text;
        Status.ToolTip = text;
    }

    private void ToggleHistory(object sender, RoutedEventArgs args)
    {
        var expand = HistoryRow.Height.Value == 0;
        var delta = expand ? 240 : -240;
        if (WindowState == WindowState.Normal)
        {
            Top = Math.Max(SystemParameters.VirtualScreenTop, Top - delta);
            Height += delta;
        }
        HistoryRow.Height = new GridLength(expand ? 240 : 0);
        HistoryTitle.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
        HistoryButton.Content = expand ? "Hide history" : "Show history";
        if (expand && _history.Count > 0) HistoryList.ScrollIntoView(_history[^1]);
    }

    private void SaveTranscript(object sender, RoutedEventArgs args)
    {
        if (_currentCaption is not { } current) return;
        var dialog = new SaveFileDialog { Filter = "Text file|*.txt", FileName = "OpenCaption-Transcript.txt" };
        if (dialog.ShowDialog(this) != true) return;
        var text = string.Join("\n\n", _history.Append(current).Select(item =>
            $"[{item.Timestamp}]\n{item.Original}\n{item.Translation}"));
        try { System.IO.File.WriteAllText(dialog.FileName, text + "\n", new UTF8Encoding(false)); }
        catch (IOException error) { MessageBox.Show(this, error.Message, "Could not save transcript"); }
        catch (UnauthorizedAccessException error) { MessageBox.Show(this, error.Message, "Could not save transcript"); }
    }

    private void ChooseRuntime(object sender, RoutedEventArgs args)
    {
        var picker = new OpenFileDialog { Filter = "Whisper CLI|whisper-cli.exe", CheckFileExists = true };
        if (picker.ShowDialog(this) != true) return;
        _whisperPath = picker.FileName;
        SavePreferences();
    }

    private void WindowClosing(object? sender, CancelEventArgs args)
    {
        SavePreferences();
        if (_session is null) return;
        args.Cancel = true;
        _closeAfterStop = true;
        _session.Cancel();
    }

    private void PinChanged(object sender, RoutedEventArgs args)
    {
        ApplyPin();
    }

    private void ApplyPin()
    {
        if (Pin is null) return;
        var pinned = Pin.IsChecked == true;
        Topmost = pinned;
        var handle = new WindowInteropHelper(this).Handle;
        if (handle == IntPtr.Zero) return;

        const uint noSize = 0x0001;
        const uint noMove = 0x0002;
        const uint noActivate = 0x0010;
        var topmost = new IntPtr(-1);
        var notTopmost = new IntPtr(-2);
        SetWindowPos(handle, pinned ? topmost : notTopmost, 0, 0, 0, 0, noSize | noMove | noActivate);
    }

    [DllImport("user32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowPos(IntPtr window, IntPtr insertAfter,
        int x, int y, int width, int height, uint flags);

    private void SourceChanged(object sender, SelectionChangedEventArgs args)
    {
        if (_ready) SavePreferences();
    }

    private void BilingualChanged(object sender, RoutedEventArgs args)
    {
        if (!_ready) return;
        OriginalCaption.Visibility = ShowOriginal ? Visibility.Visible : Visibility.Collapsed;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(ShowOriginal)));
    }

    private void RestorePreferences()
    {
        Preferences? preferences = null;
        try
        {
            if (System.IO.File.Exists(PreferencesPath))
                preferences = JsonSerializer.Deserialize<Preferences>(System.IO.File.ReadAllText(PreferencesPath));
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        catch (JsonException) { }
        RecognitionLanguageSelector.SelectedValue = Languages.Any(language => language.Code == preferences?.Language)
            ? preferences!.Language : "ja";
        RecognitionLanguageSelector.SelectionChanged += (_, args) => BilingualChanged(this, args);
        _whisperPath = preferences?.WhisperPath;
        SourceMode.SelectedIndex = preferences?.FileSource == true ? 1 : 0;
        TargetMode.SelectedIndex = preferences?.OriginalOnly == true ? 1 : 0;
        Bilingual.IsChecked = preferences?.Bilingual ?? true;
        Pin.IsChecked = preferences?.Pinned ?? false;
    }

    private void SavePreferences()
    {
        try
        {
            Directory.CreateDirectory(Whisper.DataDirectory);
            var json = JsonSerializer.Serialize(new Preferences(_whisperPath, (string?)RecognitionLanguageSelector.SelectedValue,
                SourceMode.SelectedIndex == 1, TargetMode.SelectedIndex == 1, Bilingual.IsChecked == true, Topmost));
            System.IO.File.WriteAllText(PreferencesPath, json);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private static ScrollViewer? FindScrollViewer(DependencyObject parent)
    {
        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(parent); index++)
        {
            var child = VisualTreeHelper.GetChild(parent, index);
            if (child is ScrollViewer scroll) return scroll;
            if (FindScrollViewer(child) is { } nested) return nested;
        }
        return null;
    }

    public sealed record CaptionEntry(string Timestamp, string Original, string Translation);
    private sealed record LanguageChoice(string Name, string Code);
    private sealed record Preferences(string? WhisperPath, string? Language, bool FileSource, bool OriginalOnly,
        bool Bilingual, bool Pinned);
}
