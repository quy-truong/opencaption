using System.Globalization;
using System.IO;
using System.Text.Json;

namespace OpenCaption;

internal static class TranslationLanguages
{
    private static readonly Catalog Data = JsonSerializer.Deserialize<Catalog>(
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "translation-languages.json")),
        new JsonSerializerOptions { PropertyNameCaseInsensitive = true })
        ?? throw new InvalidDataException("The translation language catalog is empty.");

    public static Dictionary<string, string> Whisper => Data.Whisper;
    public static string[] M2M100 => Data.M2M100;
    public static string[] Nllb => Data.Nllb;
    public static string NllbCode(string code) => Data.Aliases.GetValueOrDefault(code, code);

    public static string DisplayName(string code)
    {
        var whisperCode = Data.Aliases.FirstOrDefault(item => item.Value == code).Key;
        if (Whisper.TryGetValue(whisperCode ?? code, out var name)) return name;
        return new CultureInfo(code.Replace('_', '-')).EnglishName;
    }

    private sealed record Catalog(Dictionary<string, string> Whisper, string[] M2M100,
        string[] Nllb, Dictionary<string, string> Aliases);
}
