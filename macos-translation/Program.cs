using System.Runtime.InteropServices;
using System.Text.Json;
using OpenCaption;

if (args.Length != 2) return 2;
var nllb = args[1] == "nllb";
Whisper.DataDirectory = args[0];
try
{
    using (var preparation = new CancellationTokenSource())
    {
        using var terminate = PosixSignalRegistration.Create(PosixSignal.SIGTERM, signal =>
        {
            signal.Cancel = true;
            preparation.Cancel();
        });
        await TranslationModel.Prepare(new DownloadProgress(), preparation.Token, nllb);
        preparation.Token.ThrowIfCancellationRequested();
    }
    using var translator = new OfflineTranslator(nllb);
    Reply("ready", "");
    string? line;
    GlossaryTerms? glossary = null;
    (string Markdown, string Name, string Target)? current = null;
    while ((line = Console.ReadLine()) is not null)
    {
        try
        {
            var request = JsonSerializer.Deserialize<Request>(line) ?? throw new InvalidDataException("Empty translation request.");
            if (!OfflineTranslator.Supports(request.source, nllb) || !OfflineTranslator.Supports(request.target, nllb))
                throw new InvalidDataException("The translation model does not support the selected language pair.");
            var settings = (request.glossary, request.targetName, request.target);
            if (current != settings)
            {
                glossary = new GlossaryTerms(GlossaryMarkdown.Terms(request.glossary, request.targetName, request.target));
                current = settings;
            }
            string Translate(string text) => translator.Translate(text, request.source, request.target, CancellationToken.None);
            if (request.texts is { } texts)
            {
                var outputs = translator.TranslateBatch(texts, request.source, request.target, CancellationToken.None);
                for (var index = 0; index < texts.Length; index++)
                {
                    var original = texts[index];
                    var translation = outputs[index];
                    outputs[index] = glossary!.Translate(original, request.source, request.target,
                        fragment => fragment == original ? translation : Translate(fragment));
                }
                Console.WriteLine(JsonSerializer.Serialize(new { kind = "batch", text = "", outputs }));
            }
            else Reply("translation", glossary!.Translate(request.text, request.source, request.target, Translate));
        }
        catch (Exception error) { Reply("error", error.Message); }
    }
    return 0;
}
catch (Exception error)
{
    Reply("error", error.Message);
    return 1;
}

static void Reply(string kind, string text) => Console.WriteLine(JsonSerializer.Serialize(new { kind, text }));

sealed record Request(string text, string source, string target, string targetName, string glossary, string[]? texts = null);
sealed class DownloadProgress : IProgress<string>
{
    public void Report(string value) => Console.WriteLine(JsonSerializer.Serialize(new { kind = "progress", text = value }));
}

static class Whisper
{
    public static string DataDirectory { get; set; } = "";
}
