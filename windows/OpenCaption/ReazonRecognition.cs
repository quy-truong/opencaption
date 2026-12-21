using System.Diagnostics;
using System.IO;
using System.Text.Json;

namespace OpenCaption;

internal sealed class ReazonRecognition : IDisposable
{
    private readonly Process _process = new()
    {
        StartInfo = new ProcessStartInfo(Path.Combine(AppContext.BaseDirectory,
            "Recognition", "OpenCaption.Recognition.exe"))
        {
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        }
    };

    public ReazonRecognition()
    {
        _process.StartInfo.ArgumentList.Add(Whisper.DataDirectory);
        _process.Start();
    }

    public async Task Prepare(IProgress<string> progress, CancellationToken token)
    {
        while (true)
        {
            var reply = await ReadReply(token);
            if (reply.Kind == "ready") return;
            if (reply.Kind == "progress") progress.Report(reply.Text);
        }
    }

    public async Task<string> Recognize(byte[] pcm, CancellationToken token)
    {
        await _process.StandardInput.WriteLineAsync(Convert.ToBase64String(pcm).AsMemory(), token);
        var reply = await ReadReply(token);
        if (reply.Kind != "transcript") throw new InvalidDataException("Unexpected ReazonSpeech response.");
        return reply.Text;
    }

    private async Task<(string Kind, string Text)> ReadReply(CancellationToken token)
    {
        var line = await _process.StandardOutput.ReadLineAsync(token)
            ?? throw new InvalidDataException("ReazonSpeech stopped unexpectedly.");
        using var json = JsonDocument.Parse(line);
        var kind = json.RootElement.GetProperty("kind").GetString() ?? "";
        var text = json.RootElement.GetProperty("text").GetString() ?? "";
        if (kind == "error") throw new InvalidDataException(text);
        return (kind, text);
    }

    public void Dispose()
    {
        if (!_process.HasExited) _process.Kill();
        _process.Dispose();
    }
}
