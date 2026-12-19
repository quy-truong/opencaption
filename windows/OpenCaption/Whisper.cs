using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace OpenCaption;

internal static class Whisper
{
    private const string ModelUrl = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin";
    private const string ModelSha1 = "465707469ff3a37a2b9b8d8f89f2f99de7299dac";
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(20) };

    public static string DataDirectory { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OpenCaption");
    public static string ModelPath { get; } = Path.Combine(DataDirectory, "ggml-base.bin");

    public static string? FindExecutable(string? selected)
    {
        if (System.IO.File.Exists(selected)) return selected;
        var bundled = Path.Combine(AppContext.BaseDirectory, "whisper", "whisper-cli.exe");
        if (System.IO.File.Exists(bundled)) return bundled;
        foreach (var directory in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
        {
            var path = directory.Trim().Trim('"');
            if (path.Length == 0) continue;
            var candidate = Path.Combine(path, "whisper-cli.exe");
            if (System.IO.File.Exists(candidate)) return Path.GetFullPath(candidate);
        }
        return null;
    }

    public static async Task DownloadModel(IProgress<string> progress, CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(DataDirectory);
        var temporary = ModelPath + "." + Guid.NewGuid().ToString("N") + ".part";
        try
        {
            using var response = await Http.GetAsync(ModelUrl, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
            response.EnsureSuccessStatusCode();
            var total = response.Content.Headers.ContentLength;
            using var sha1 = IncrementalHash.CreateHash(HashAlgorithmName.SHA1);
            await using var source = await response.Content.ReadAsStreamAsync(cancellationToken);
            await using (var destination = System.IO.File.Create(temporary))
            {
                var buffer = new byte[65536];
                var watch = Stopwatch.StartNew();
                long received = 0;
                int count;
                while ((count = await source.ReadAsync(buffer, cancellationToken)) > 0)
                {
                    await destination.WriteAsync(buffer.AsMemory(0, count), cancellationToken);
                    sha1.AppendData(buffer, 0, count);
                    received += count;
                    if (watch.ElapsedMilliseconds < 200) continue;
                    progress.Report(total is > 0
                        ? $"Downloading {received / (double)total:P0} · {MiB(received)} / {MiB(total.Value)}"
                        : $"Downloading · {MiB(received)}");
                    watch.Restart();
                }
            }
            if (!Convert.ToHexString(sha1.GetHashAndReset()).Equals(ModelSha1, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("The Whisper model checksum does not match.");
            System.IO.File.Move(temporary, ModelPath, overwrite: true);
        }
        finally
        {
            System.IO.File.Delete(temporary);
        }
    }

    public static async Task<(string Text, string? Language)> Recognize(string executable, byte[] wave,
        string language, CancellationToken cancellationToken)
    {
        var info = new ProcessStartInfo(executable)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8
        };
        foreach (var argument in new[] { "-m", ModelPath, "-f", "-", "-l", language, "-nt", "-otxt", "-of", "-" })
            info.ArgumentList.Add(argument);
        // Whisper writes its detected language to stderr when CLI logging is enabled.
        if (language != "auto") info.ArgumentList.Add("-np");

        using var process = Process.Start(info) ?? throw new InvalidOperationException("Could not start Whisper.");
        using var stop = cancellationToken.Register(() =>
        {
            try { if (!process.HasExited) process.Kill(entireProcessTree: true); }
            catch (InvalidOperationException) { }
            catch (System.ComponentModel.Win32Exception) { }
        });
        var output = process.StandardOutput.ReadToEndAsync(cancellationToken);
        var errors = process.StandardError.ReadToEndAsync(cancellationToken);
        try
        {
            await process.StandardInput.BaseStream.WriteAsync(wave, cancellationToken);
            process.StandardInput.Close();
        }
        catch (IOException) when (!cancellationToken.IsCancellationRequested)
        {
            process.StandardInput.Close();
        }
        await process.WaitForExitAsync(cancellationToken);
        var diagnostic = await errors;
        if (process.ExitCode != 0)
            throw new InvalidOperationException($"Whisper exited with code {process.ExitCode}. Check whisper-cli and its runtime DLLs.");
        if (language == "auto")
        {
            var detected = Regex.Match(diagnostic, @"auto-detected language:\s*([a-z]+)");
            return ((await output).Trim(), detected.Success ? detected.Groups[1].Value : null);
        }
        return ((await output).Trim(), language);
    }

    private static string MiB(long bytes) => $"{bytes / 1048576d:0.0} MiB";
}
