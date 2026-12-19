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
        new("Automatic", "auto"), new("Afrikaans", "af"), new("Albanian", "sq"),
        new("Amharic", "am"), new("Arabic", "ar"), new("Armenian", "hy"),
        new("Assamese", "as"), new("Azerbaijani", "az"), new("Bashkir", "ba"),
        new("Basque", "eu"), new("Belarusian", "be"), new("Bengali", "bn"),
        new("Bosnian", "bs"), new("Breton", "br"), new("Bulgarian", "bg"),
        new("Cantonese", "yue"), new("Catalan", "ca"), new("Chinese", "zh"),
        new("Croatian", "hr"), new("Czech", "cs"), new("Danish", "da"),
        new("Dutch", "nl"), new("English", "en"), new("Estonian", "et"),
        new("Faroese", "fo"), new("Finnish", "fi"), new("French", "fr"),
        new("Galician", "gl"), new("Georgian", "ka"), new("German", "de"),
        new("Greek", "el"), new("Gujarati", "gu"), new("Haitian Creole", "ht"),
        new("Hausa", "ha"), new("Hawaiian", "haw"), new("Hebrew", "he"),
        new("Hindi", "hi"), new("Hungarian", "hu"), new("Icelandic", "is"),
        new("Indonesian", "id"), new("Italian", "it"), new("Japanese", "ja"),
        new("Javanese", "jw"), new("Kannada", "kn"), new("Kazakh", "kk"),
        new("Khmer", "km"), new("Korean", "ko"), new("Lao", "lo"),
        new("Latin", "la"), new("Latvian", "lv"), new("Lingala", "ln"),
        new("Lithuanian", "lt"), new("Luxembourgish", "lb"), new("Macedonian", "mk"),
        new("Malagasy", "mg"), new("Malay", "ms"), new("Malayalam", "ml"),
        new("Maltese", "mt"), new("Maori", "mi"), new("Marathi", "mr"),
        new("Mongolian", "mn"), new("Myanmar", "my"), new("Nepali", "ne"),
        new("Norwegian", "no"), new("Nynorsk", "nn"), new("Occitan", "oc"),
        new("Pashto", "ps"), new("Persian", "fa"), new("Polish", "pl"),
        new("Portuguese", "pt"), new("Punjabi", "pa"), new("Romanian", "ro"),
        new("Russian", "ru"), new("Sanskrit", "sa"), new("Serbian", "sr"),
        new("Shona", "sn"), new("Sindhi", "sd"), new("Sinhala", "si"),
        new("Slovak", "sk"), new("Slovenian", "sl"), new("Somali", "so"),
        new("Spanish", "es"), new("Sundanese", "su"), new("Swahili", "sw"),
        new("Swedish", "sv"), new("Tagalog", "tl"), new("Tajik", "tg"),
        new("Tamil", "ta"), new("Tatar", "tt"), new("Telugu", "te"),
        new("Thai", "th"), new("Tibetan", "bo"), new("Turkish", "tr"),
        new("Turkmen", "tk"), new("Ukrainian", "uk"), new("Urdu", "ur"),
        new("Uzbek", "uz"), new("Vietnamese", "vi"), new("Welsh", "cy"),
        new("Yiddish", "yi"), new("Yoruba", "yo"),
    ];

    private static readonly LanguageChoice[] TargetLanguages =
    [
        new("English", "en"), new("Vietnamese", "vi"), new("Japanese", "ja"),
        new("Malay", "ms"), new("Chinese", "zh"), new("Korean", "ko"),
        new("Thai", "th"), new("Indonesian", "id"), new("Hindi", "hi"),
        new("Bengali", "bn"), new("Arabic", "ar"), new("Spanish", "es"),
        new("French", "fr"), new("German", "de"), new("Portuguese", "pt"),
        new("Russian", "ru"), new("Italian", "it"), new("Turkish", "tr"),
        new("Dutch", "nl"), new("Polish", "pl"), new("Original only", "original"),
    ];

    public MainWindow()
    {
        InitializeComponent();
        DataContext = this;
        HistoryList.ItemsSource = _history;
        RecognitionLanguageSelector.ItemsSource = Languages;
        TargetMode.ItemsSource = TargetLanguages;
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
    private string TargetLanguage => (string?)TargetMode.SelectedValue ?? "en";
    public bool ShowOriginal => Bilingual.IsChecked == true &&
        TargetLanguage != "original" && (RecognitionLanguageSelector.SelectedValue as string) != TargetLanguage;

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
        var target = TargetLanguage;
        var translate = target != "original" && OfflineTranslator.NormalizeLanguage(language) != target;
        string? translationNotice = null;
        if (translate && language != "auto" && !OfflineTranslator.Supports(language))
        {
            translationNotice = "Translation unavailable for this source";
            translate = false;
        }
        using var session = new CancellationTokenSource();
        _session = session;
        _paused = false;
        var token = session.Token;
        OfflineTranslator? translator = null;
        var preparingTranslation = false;
        var translationProgress = new Progress<string>(message =>
        {
            if (preparingTranslation && !token.IsCancellationRequested) SetStatus(message);
        });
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
            if (translate && language != "auto")
                translator = await PrepareTranslation(translationProgress, token);
            _history.Clear();
            _currentCaption = null;
            ExportButton.IsEnabled = false;
            OriginalCaption.Text = "";
            Caption.Text = "Waiting for audio…";
            SetSessionControls(running: true, starting: false);
            _clock.Restart();
            SetStatus(translationNotice ?? "Listening");

            await Task.Run(async () =>
            {
                var chunks = file is null ? Audio.Playback(token) : Audio.File(file, token);
                await foreach (var chunk in chunks.WithCancellation(token))
                {
                    var revision = Volatile.Read(ref _captureRevision);
                    if (Volatile.Read(ref _paused) || !Audio.ContainsAudio(chunk)) continue;
                    var wave = Audio.ToWave(chunk);
                    var (original, detectedLanguage) = await Whisper.Recognize(executable, wave, language, token);
                    if (string.IsNullOrWhiteSpace(original)) continue;
                    var translation = original;
                    if (translate)
                    {
                        translationNotice = detectedLanguage is null ? "Select a source language to translate"
                            : !OfflineTranslator.Supports(detectedLanguage) ? "Translation unavailable for this source"
                            : null;
                        if (translationNotice is null && OfflineTranslator.NormalizeLanguage(detectedLanguage!) != target)
                        {
                            translator ??= await PrepareTranslation(translationProgress, token);
                            translation = translator.Translate(original, detectedLanguage!, target, token);
                            if (string.IsNullOrWhiteSpace(translation))
                            {
                                translation = original;
                                translationNotice = "No translation for this caption";
                            }
                        }
                    }
                    await Dispatcher.InvokeAsync(() =>
                    {
                        if (!token.IsCancellationRequested && !_paused && revision == _captureRevision)
                        {
                            SetStatus(translationNotice ?? "Listening");
                            AppendCaption(original, translation);
                        }
                    });
                }
            }, token);
            SetStatus(translationNotice is null ? "Finished" : $"Finished · {translationNotice}");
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
            translator?.Dispose();
            _clock.Stop();
            _session = null;
            SetSessionControls(running: false, starting: false);
            if (_closeAfterStop) Close();
        }

        async Task<OfflineTranslator> PrepareTranslation(IProgress<string> progress, CancellationToken ct)
        {
            await Dispatcher.InvokeAsync(() =>
            {
                preparingTranslation = true;
                PauseButton.IsEnabled = false;
                SetStatus("Preparing M2M100…");
            });
            try
            {
                await TranslationModel.Prepare(progress, ct).ConfigureAwait(false);
                return await Task.Run(() => new OfflineTranslator(), ct).ConfigureAwait(false);
            }
            finally
            {
                await Dispatcher.InvokeAsync(() =>
                {
                    preparingTranslation = false;
                    PauseButton.IsEnabled = !ct.IsCancellationRequested;
                });
            }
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
        OriginalCaption.Visibility = ShowOriginal && original != translation ? Visibility.Visible : Visibility.Collapsed;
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
        OriginalCaption.Visibility = ShowOriginal && _currentCaption is { } current && current.Original != current.Translation
            ? Visibility.Visible : Visibility.Collapsed;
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
        var target = preferences?.TargetLanguage ?? (preferences?.OriginalOnly == true ? "original" : "en");
        TargetMode.SelectedValue = TargetLanguages.Any(item => item.Code == target) ? target : "en";
        Bilingual.IsChecked = preferences?.Bilingual ?? true;
        Pin.IsChecked = preferences?.Pinned ?? false;
    }

    private void SavePreferences()
    {
        try
        {
            Directory.CreateDirectory(Whisper.DataDirectory);
            var json = JsonSerializer.Serialize(new Preferences(_whisperPath, (string?)RecognitionLanguageSelector.SelectedValue,
                SourceMode.SelectedIndex == 1, TargetLanguage == "original", Bilingual.IsChecked == true, Topmost, TargetLanguage));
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
        bool Bilingual, bool Pinned, string? TargetLanguage = null);
}
