using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;

namespace OpenCaption;

public partial class MainWindow : Window, INotifyPropertyChanged
{
    private readonly ObservableCollection<CaptionEntry> _history = [];
    private readonly GlossaryLibrary _glossaries = new();
    private CaptionEntry? _currentCaption;
    private readonly Stopwatch _clock = new();
    private CancellationTokenSource? _session;
    private CancellationTokenSource? _captureCancellation;
    private string? _whisperPath;
    private bool _paused;
    private int _captureRevision;
    private bool _ready;
    private bool _closeAfterStop;

    private static readonly string PreferencesPath = Path.Combine(Whisper.DataDirectory, "windows-settings.json");
    private static readonly LanguageChoice[] Languages = TranslationLanguages.Whisper
        .Select(item => new LanguageChoice(item.Value, item.Key))
        .OrderBy(item => item.Name).Prepend(new("Automatic", "auto")).ToArray();

    private string _whisperLanguage = "ja";
    private bool UseReazon => (RecognitionMode.SelectedItem as ComboBoxItem)?.Tag as string == "reazon";

    private void UpdateRecognitionSource()
    {
        if (UseReazon)
        {
            if (RecognitionLanguageSelector.SelectedValue is string selected)
                _whisperLanguage = selected;
            RecognitionLanguageSelector.ItemsSource = Languages.Where(language => language.Code == "ja");
            RecognitionLanguageSelector.SelectedValue = "ja";
        }
        else
        {
            RecognitionLanguageSelector.ItemsSource = Languages;
            RecognitionLanguageSelector.SelectedValue = _whisperLanguage;
        }
        RecognitionLanguageSelector.IsEnabled = !UseReazon;
    }

    private bool UseNllb => (RecognitionMode.SelectedItem as ComboBoxItem)?.Tag as string == "nllb";

    private void UpdateTargets(string? selected)
    {
        var languages = UseNllb ? TranslationLanguages.Nllb : OfflineTranslator.LanguageCodes;
        var targets = languages.Select(code => new LanguageChoice(TranslationLanguages.DisplayName(code), code))
            .OrderBy(item => item.Name).Append(new("Original only", "original")).ToArray();
        TargetMode.ItemsSource = targets;
        var normalized = UseNllb ? TranslationLanguages.NllbCode(selected ?? "en") : selected;
        if (!UseNllb && normalized is not null && !targets.Any(item => item.Code == normalized))
            normalized = TranslationLanguages.Whisper.Keys.FirstOrDefault(code =>
                TranslationLanguages.NllbCode(code) == normalized);
        normalized = normalized is null ? null : OfflineTranslator.NormalizeLanguage(normalized);
        TargetMode.SelectedValue = targets.Any(item => item.Code == normalized)
            ? normalized : UseNllb ? "eng_Latn" : "en";
    }

    public MainWindow()
    {
        InitializeComponent();
        DataContext = this;
        HistoryList.ItemsSource = _history;
        RecognitionLanguageSelector.ItemsSource = Languages;
        RestorePreferences();
        RecognitionMode.SelectionChanged += (_, args) =>
        {
            UpdateRecognitionSource();
            UpdateTargets(TargetLanguage);
            SavePreferences();
        };
        SourceInitialized += (_, _) => ApplyPin();
        Deactivated += (_, _) =>
        {
            if (Pin.IsChecked == true) ApplyPin();
        };
        _ready = true;
        BilingualChanged(this, new RoutedEventArgs());
        try { _glossaries.Reload(); UpdateGlossaryStatus(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            GlossaryButton.ToolTip = error.Message;
        }
    }

    public event PropertyChangedEventHandler? PropertyChanged;
    private string TargetLanguage => (string?)TargetMode.SelectedValue ?? (UseNllb ? "eng_Latn" : "en");
    private static string TranslationSource(string source, bool nllb) => nllb
        ? TranslationLanguages.NllbCode(source) : OfflineTranslator.NormalizeLanguage(source);
    public bool ShowOriginal => Bilingual.IsChecked == true &&
        TargetLanguage != "original" && TranslationSource((string?)RecognitionLanguageSelector.SelectedValue ?? "", UseNllb) != TargetLanguage;

    private async void Start(object sender, RoutedEventArgs args)
    {
        if (_session is not null) return;
        var reazon = UseReazon;
        var nllb = UseNllb;
        var modelName = nllb ? "NLLB-200" : "M2M100";
        var executable = reazon ? null : Whisper.FindExecutable(_whisperPath);
        if (!reazon && executable is null)
        {
            MessageBox.Show(this, "Select whisper-cli.exe from the Windows whisper.cpp release using Whisper setup.",
                $"Whisper + {modelName}", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        string? file = null;
        if (SourceMode.SelectedIndex == 1)
        {
            var picker = new OpenFileDialog { Filter = "Audio files|*.wav;*.mp3;*.m4a;*.aac;*.wma|All files|*.*" };
            if (picker.ShowDialog(this) != true) return;
            file = picker.FileName;
        }
        if (!reazon && !System.IO.File.Exists(Whisper.ModelPath) &&
            MessageBox.Show(this, "Download the multilingual Whisper Base model (approximately 142 MiB)?",
                $"Whisper + {modelName}", MessageBoxButton.OKCancel, MessageBoxImage.Question) != MessageBoxResult.OK)
            return;

        var language = (string?)RecognitionLanguageSelector.SelectedValue ?? "ja";
        var target = TargetLanguage;
        var translate = target != "original" && TranslationSource(language, nllb) != target;
        string? translationNotice = null;
        if (translate && language != "auto" && !OfflineTranslator.Supports(language, nllb))
        {
            translationNotice = "Translation unavailable for this source";
            translate = false;
        }
        GlossaryTerms? glossaryTerms = null;
        if (translate)
        {
            try { _glossaries.Reload(); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
            {
                MessageBox.Show(this, error.Message, "Could not load glossaries", MessageBoxButton.OK, MessageBoxImage.Error);
                return;
            }
            if (_glossaries.Active is { } glossary)
                glossaryTerms = new GlossaryTerms(GlossaryMarkdown.Terms(glossary.Markdown,
                    TranslationLanguages.DisplayName(target), target));
        }
        using var session = new CancellationTokenSource();
        _session = session;
        _paused = false;
        var token = session.Token;
        OfflineTranslator? translator = null;
        ReazonRecognition? recognizer = null;
        var preparingTranslation = false;
        var translationProgress = new Progress<string>(message =>
        {
            if (preparingTranslation && !token.IsCancellationRequested) SetStatus(message);
        });
        SetSessionControls(running: true, starting: true);
        try
        {
            if (!reazon && !System.IO.File.Exists(Whisper.ModelPath))
            {
                SetStatus("Downloading Whisper…");
                await Whisper.DownloadModel(new Progress<string>(text =>
                {
                    if (_session == session && !session.IsCancellationRequested && !PauseButton.IsEnabled)
                        SetStatus(text);
                }), token);
            }
            if (reazon)
            {
                SetStatus("Preparing ReazonSpeech…");
                recognizer = new ReazonRecognition();
                await recognizer.Prepare(new Progress<string>(message => SetStatus(message)), token);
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

            using var captureCancellation = CancellationTokenSource.CreateLinkedTokenSource(token);
            _captureCancellation = captureCancellation;
            var captureToken = captureCancellation.Token;
            var recognized = Channel.CreateUnbounded<(CaptionEntry Caption, string? Language)>(
                new UnboundedChannelOptions { SingleReader = true, SingleWriter = true });
            var recognition = Task.Run(async () =>
            {
                try
                {
                    var sequence = 0;
                    var quietBytes = 0;
                    var lastPreview = 0L;
                    var checkedPause = false;
                    var revision = Volatile.Read(ref _captureRevision);
                    using var audio = new MemoryStream();
                    var chunks = file is null ? Audio.Playback(captureToken) : Audio.File(file, captureToken);

                    async Task RecognizeSegment(bool force, bool pauseCandidate)
                    {
                        if (audio.Length == 0) return;
                        var pcm = audio.ToArray();
                        var (original, detected) = recognizer is null
                            ? await Whisper.Recognize(executable!, Audio.ToWave(pcm), language, token)
                            : (await recognizer.Recognize(pcm, token), "ja");
                        if (revision != Volatile.Read(ref _captureRevision)) return;
                        var final = force || (pauseCandidate && original.Length > 0 && "。！？!?.".Contains(original[^1]));
                        lastPreview = audio.Length;
                        checkedPause |= pauseCandidate;
                        if (final)
                        {
                            audio.SetLength(0);
                            quietBytes = 0;
                            lastPreview = 0;
                            checkedPause = false;
                        }
                        var elapsed = _clock.Elapsed;
                        var timestamp = elapsed.ToString(elapsed.TotalHours >= 1 ? @"h\:mm\:ss" : @"mm\:ss");
                        var sentences = final
                            ? System.Text.RegularExpressions.Regex.Replace(original, @"([。！？!?]+|\.(?=\s|$))(?=[^。！？!?])", "$1\n")
                                .Split('\n', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
                            : [original];
                        foreach (var sentence in sentences)
                        {
                            if (string.IsNullOrWhiteSpace(sentence)) continue;
                            var caption = new CaptionEntry(timestamp, sentence, "", sequence++, final);
                            if (final) await Dispatcher.InvokeAsync(() => StoreHistory(caption));
                            recognized.Writer.TryWrite((caption, detected));
                        }
                    }

                    try
                    {
                        await foreach (var chunk in chunks.WithCancellation(captureToken))
                        {
                            var currentRevision = Volatile.Read(ref _captureRevision);
                            if (revision != currentRevision)
                            {
                                revision = currentRevision;
                                audio.SetLength(0);
                                quietBytes = 0;
                                lastPreview = 0;
                                checkedPause = false;
                            }
                            if (Volatile.Read(ref _paused)) continue;
                            if (Audio.ContainsAudio(chunk))
                            {
                                quietBytes = 0;
                                checkedPause = false;
                            }
                            else
                            {
                                if (audio.Length == 0) continue;
                                quietBytes += chunk.Length;
                            }
                            audio.Write(chunk);
                            var forced = audio.Length >= 384_000 || quietBytes >= 32_000;
                            var pauseCandidate = quietBytes >= 17_600 && !checkedPause;
                            if (forced || pauseCandidate || audio.Length - lastPreview >= 64_000)
                                await RecognizeSegment(forced, pauseCandidate);
                        }
                    }
                    catch (OperationCanceledException) when (captureToken.IsCancellationRequested && !token.IsCancellationRequested)
                    {
                    }
                    if (!token.IsCancellationRequested && !_paused) await RecognizeSegment(true, false);
                    recognized.Writer.TryComplete();
                }
                catch (Exception) when (captureToken.IsCancellationRequested)
                {
                    recognized.Writer.TryComplete();
                }
                catch (Exception error)
                {
                    recognized.Writer.TryComplete(error);
                }
            });

            try
            {
                await Task.Run(async () =>
                {
                    var pending = new List<(CaptionEntry Caption, string? Language)>();
                    while (pending.Count > 0 || await recognized.Reader.WaitToReadAsync(token))
                    {
                        while (recognized.Reader.TryRead(out var item))
                        {
                            if (pending.Count > 0 && !pending[^1].Caption.Final) pending.RemoveAt(pending.Count - 1);
                            pending.Add(item);
                        }
                        var newest = pending[^1];
                        pending.RemoveAt(pending.Count - 1);
                        var batch = pending.Take(2).Prepend(newest).ToArray();
                        pending.RemoveRange(0, batch.Length - 1);
                        var completed = batch.Select(item => item.Caption with { Translation = item.Caption.Original }).ToArray();
                        if (translate)
                        {
                            var supported = batch.Select((item, index) => (item.Language, Index: index))
                                .Where(item => item.Language is not null && OfflineTranslator.Supports(item.Language, nllb))
                                .ToArray();
                            translationNotice = newest.Language is null ? "Select a source language to translate"
                                : !OfflineTranslator.Supports(newest.Language, nllb) ? "Translation unavailable for this source"
                                : null;
                            foreach (var group in supported.GroupBy(item => TranslationSource(item.Language!, nllb)))
                            {
                                if (group.Key == target) continue;
                                translator ??= await PrepareTranslation(translationProgress, token);
                                var indices = group.Select(item => item.Index).ToArray();
                                var texts = indices.Select(index => completed[index].Original).ToArray();
                                var outputs = translator.TranslateBatch(texts, group.Key, target, token);
                                for (var row = 0; row < indices.Length; row++)
                                {
                                    var index = indices[row];
                                    var original = texts[row];
                                    var output = outputs[row];
                                    string Translate(string fragment) => fragment == original ? output :
                                        translator.Translate(fragment, group.Key, target, token);
                                    var result = glossaryTerms?.Translate(original, group.Key, target, Translate) ?? output;
                                    if (string.IsNullOrWhiteSpace(result) && index == 0)
                                        translationNotice = "No translation for this caption";
                                    completed[index] = completed[index] with
                                    {
                                        Translation = string.IsNullOrWhiteSpace(result) ? original : result
                                    };
                                }
                            }
                        }

                        await Dispatcher.InvokeAsync(() =>
                        {
                            if (token.IsCancellationRequested) return;
                            if (!captureToken.IsCancellationRequested && !_paused) SetStatus(translationNotice ?? "Listening");
                            foreach (var caption in completed) AppendCaption(caption);
                        });
                    }
                }, token);
            }
            finally
            {
                captureCancellation.Cancel();
                await recognition;
                _captureCancellation = null;
            }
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
            recognizer?.Dispose();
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
                SetStatus($"Preparing {modelName}…");
            });
            try
            {
                await TranslationModel.Prepare(progress, ct, nllb).ConfigureAwait(false);
                return await Task.Run(() => new OfflineTranslator(nllb), ct).ConfigureAwait(false);
            }
            finally
            {
                await Dispatcher.InvokeAsync(() =>
                {
                    preparingTranslation = false;
                    PauseButton.IsEnabled = !ct.IsCancellationRequested && _captureCancellation?.IsCancellationRequested != true;
                });
            }
        }
    }

    private void StoreHistory(CaptionEntry caption)
    {
        var index = _history.Count;
        while (index > 0 && _history[index - 1].Sequence > caption.Sequence) index--;
        if (index > 0 && _history[index - 1].Sequence == caption.Sequence)
        {
            _history[index - 1] = caption;
            return;
        }

        var scroll = FindScrollViewer(HistoryList);
        var follow = scroll is null || scroll.ScrollableHeight - scroll.VerticalOffset <= 12;
        _history.Insert(index, caption);
        if (follow && HistoryList.Visibility == Visibility.Visible && index == _history.Count - 1)
            HistoryList.ScrollIntoView(caption);
    }

    private void AppendCaption(CaptionEntry caption)
    {
        if (_currentCaption is { } current)
        {
            if (current.Sequence > caption.Sequence)
            {
                if (caption.Final) StoreHistory(caption);
                return;
            }
            if (current.Final) StoreHistory(current);
        }

        var pending = _history.FirstOrDefault(item => item.Sequence == caption.Sequence);
        if (pending is not null) _history.Remove(pending);
        _currentCaption = caption;
        OriginalCaption.Text = caption.Original;
        OriginalCaption.Visibility = ShowOriginal && caption.Original != caption.Translation ? Visibility.Visible : Visibility.Collapsed;
        Caption.Text = caption.Translation;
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
        if (_captureCancellation is { } capture)
        {
            PauseButton.IsEnabled = false;
            SetStatus("Finishing translations…");
            capture.Cancel();
        }
        else _session?.Cancel();
    }

    private void SetSessionControls(bool running, bool starting)
    {
        Options.IsEnabled = RuntimeButton.IsEnabled = !running;
        GlossaryButton.IsEnabled = !running;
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
        var expand = HistoryList.Visibility != Visibility.Visible;
        if (!expand)
        {
            if (WindowState == WindowState.Maximized) WindowState = WindowState.Normal;
            Height = MinHeight;
        }
        else if (WindowState == WindowState.Normal)
        {
            var delta = Math.Max(0, Math.Min(240, SystemParameters.WorkArea.Height - ActualHeight));
            Height = ActualHeight + delta;
        }
        HistoryList.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
        HistoryTitle.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
        HistoryButton.Content = expand ? "Hide history" : "Show history";
        if (expand && _history.Count > 0) HistoryList.ScrollIntoView(_history[^1]);
    }

    private void SaveTranscript(object sender, RoutedEventArgs args)
    {
        if (_currentCaption is not { } current) return;
        var dialog = new SaveFileDialog { Filter = "Text file|*.txt", FileName = "OpenCaption-Transcript.txt" };
        if (dialog.ShowDialog(this) != true) return;
        var text = string.Join("\n\n", _history.Append(current).Where(item => item.Final).OrderBy(item => item.Sequence).Select(item =>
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

    private void OpenGlossaries(object sender, RoutedEventArgs args)
    {
        try
        {
            _glossaries.Reload();
            new GlossaryWindow(_glossaries) { Owner = this }.ShowDialog();
            UpdateGlossaryStatus();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            MessageBox.Show(this, error.Message, "Could not load glossaries", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void UpdateGlossaryStatus()
    {
        var active = _glossaries.Active;
        GlossaryButton.ToolTip = active is null ? "No active glossary" : $"Active glossary: {active.Name}";
        SetStatus(active is null ? "Ready" : $"Glossary: {active.Name}");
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
        _whisperLanguage = Languages.Any(language => language.Code == preferences?.Language)
            ? preferences!.Language! : "ja";
        RecognitionLanguageSelector.SelectedValue = _whisperLanguage;
        RecognitionLanguageSelector.SelectionChanged += (_, args) => BilingualChanged(this, args);
        _whisperPath = preferences?.WhisperPath;
        SourceMode.SelectedIndex = preferences?.FileSource == true ? 1 : 0;
        var target = preferences?.TargetLanguage ?? (preferences?.OriginalOnly == true ? "original" : "en");
        RecognitionMode.SelectedIndex = preferences?.TranslationModel switch
        {
            "reazon" => 1,
            "m2m100" => 0,
            _ => preferences is null && System.IO.File.Exists(Path.Combine(AppContext.BaseDirectory,
                "Recognition", "OpenCaption.Recognition.exe")) ? 1 : 0
        };
        UpdateRecognitionSource();
        UpdateTargets(target);
        Bilingual.IsChecked = preferences?.Bilingual ?? true;
        Pin.IsChecked = preferences?.Pinned ?? false;
    }

    private void SavePreferences()
    {
        try
        {
            Directory.CreateDirectory(Whisper.DataDirectory);
            var json = JsonSerializer.Serialize(new Preferences(_whisperPath, UseReazon ? _whisperLanguage : (string?)RecognitionLanguageSelector.SelectedValue,
                SourceMode.SelectedIndex == 1, TargetLanguage == "original", Bilingual.IsChecked == true, Topmost, TargetLanguage, UseReazon ? "reazon" : UseNllb ? "nllb" : "m2m100"));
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

    public sealed record CaptionEntry(string Timestamp, string Original, string Translation, int Sequence, bool Final);
    private sealed record LanguageChoice(string Name, string Code);
    private sealed record Preferences(string? WhisperPath, string? Language, bool FileSource, bool OriginalOnly,
        bool Bilingual, bool Pinned, string? TargetLanguage = null, string? TranslationModel = null);
}
