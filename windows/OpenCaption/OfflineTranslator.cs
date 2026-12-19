using System.IO;
using System.Text.Json;
using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.Tokenizers;

namespace OpenCaption;

internal sealed class OfflineTranslator : IDisposable
{
    // M2M100 assigns language-token IDs after the base vocabulary, in this order.
    private static readonly string[] LanguageCodes =
        ("af am ar ast az ba be bg bn br bs ca ceb cs cy da de el en es et fa ff fi fr fy ga gd gl gu " +
         "ha he hi hr ht hu hy id ig ilo is it ja jv ka kk km kn ko lb lg ln lo lt lv mg mk ml mn mr " +
         "ms my ne nl no ns oc or pa pl ps pt ro ru sd si sk sl so sq sr ss su sv sw ta th tl tn tr " +
         "uk ur uz vi wo xh yi yo zh zu").Split(' ');

    private readonly SentencePieceTokenizer _tokenizer;
    private readonly Dictionary<string, int> _vocabulary;
    private readonly Dictionary<int, int> _pieceIds;
    private readonly InferenceSession _encoder;
    private readonly InferenceSession _decoder;

    public static string NormalizeLanguage(string code) => code == "jw" ? "jv" : code;
    public static bool Supports(string code) => Array.IndexOf(LanguageCodes, NormalizeLanguage(code)) >= 0;

    public OfflineTranslator()
    {
        var tokenizerPath = Path.Combine(AppContext.BaseDirectory, "translation");
        using var model = System.IO.File.OpenRead(Path.Combine(tokenizerPath, "sentencepiece.bpe.model"));
        _tokenizer = SentencePieceTokenizer.Create(model, addBeginOfSentence: false, addEndOfSentence: false);
        using var vocabulary = System.IO.File.OpenRead(Path.Combine(tokenizerPath, "vocab.json"));
        _vocabulary = JsonSerializer.Deserialize<Dictionary<string, int>>(vocabulary)
            ?? throw new InvalidDataException("The M2M100 vocabulary is empty.");
        _pieceIds = _vocabulary
            .Where(entry => _tokenizer.Vocabulary.ContainsKey(entry.Key))
            .ToDictionary(entry => entry.Value, entry => _tokenizer.Vocabulary[entry.Key]);
        using var options = new SessionOptions
        {
            IntraOpNumThreads = Math.Clamp(Environment.ProcessorCount / 2, 1, 4),
            EnableCpuMemArena = false
        };
        _encoder = new InferenceSession(Path.Combine(TranslationModel.DirectoryPath, "encoder_model_quantized.onnx"), options);
        try
        {
            _decoder = new InferenceSession(Path.Combine(TranslationModel.DirectoryPath, "decoder_model_merged_quantized.onnx"), options);
        }
        catch
        {
            _encoder.Dispose();
            throw;
        }
    }

    public string Translate(string text, string source, string target, CancellationToken cancellationToken)
    {
        var end = _vocabulary["</s>"];
        var unknown = _vocabulary["<unk>"];
        var sourceId = _vocabulary.Count + Array.IndexOf(LanguageCodes, NormalizeLanguage(source));
        var targetId = _vocabulary.Count + Array.IndexOf(LanguageCodes, target);
        var pieces = _tokenizer.EncodeToTokens(text, out _);
        var input = new long[pieces.Count + 2];
        input[0] = sourceId;
        for (var index = 0; index < pieces.Count; index++)
            input[index + 1] = _vocabulary.GetValueOrDefault(pieces[index].Value, unknown);
        input[^1] = end;
        using var options = new RunOptions();
        using var cancellation = cancellationToken.Register(() => options.Terminate = true);
        cancellationToken.ThrowIfCancellationRequested();

        using var ids = OrtValue.CreateTensorValueFromMemory(input, [1, input.Length]);
        using var mask = OrtValue.CreateTensorValueFromMemory(Enumerable.Repeat(1L, input.Length).ToArray(), [1, input.Length]);
        using var encoded = _encoder.Run(options,
            new Dictionary<string, OrtValue> { ["input_ids"] = ids, ["attention_mask"] = mask },
            _encoder.OutputNames);
        using var emptyCache = OrtValue.CreateTensorValueFromMemory(Array.Empty<float>(), [1, 16, 0, 64]);
        using var withoutCache = OrtValue.CreateTensorValueFromMemory(new[] { false }, [1]);
        using var withCache = OrtValue.CreateTensorValueFromMemory(new[] { true }, [1]);
        var names = _decoder.OutputNames.ToArray();
        var cacheInputs = _decoder.InputNames.Where(name => name.StartsWith("past_key_values.", StringComparison.Ordinal))
            .Select(name => (Input: name, Output: Array.IndexOf(names, "present." + name["past_key_values.".Length..]),
                CrossAttention: name.Contains(".encoder.", StringComparison.Ordinal)))
            .ToArray();
        var inputs = new Dictionary<string, OrtValue>
        {
            ["encoder_attention_mask"] = mask,
            ["encoder_hidden_states"] = encoded.First()
        };
        var output = new List<int>();
        IDisposableReadOnlyCollection<OrtValue>? initial = null;
        IDisposableReadOnlyCollection<OrtValue>? previous = null;
        try
        {
            // M2M100 starts at EOS and forces the requested language as its first token.
            var token = end;
            for (var step = 0; step < 256; step++)
            {
                cancellationToken.ThrowIfCancellationRequested();
                using var current = OrtValue.CreateTensorValueFromMemory(new[] { (long)token }, [1, 1]);
                inputs["input_ids"] = current;
                inputs["use_cache_branch"] = previous is null ? withoutCache : withCache;
                foreach (var cache in cacheInputs)
                    inputs[cache.Input] = previous is null ? emptyCache :
                        (cache.CrossAttention ? initial! : previous).ElementAt(cache.Output);

                var result = _decoder.Run(options, inputs, names);
                if (previous is not null && previous != initial) previous.Dispose();
                previous = result;
                initial ??= result;
                token = step == 0 ? targetId : BestToken(result.First().GetTensorDataAsSpan<float>());
                if (token == end) break;
                if (_pieceIds.TryGetValue(token, out var piece)) output.Add(piece);
            }
        }
        finally
        {
            if (previous != initial) previous?.Dispose();
            initial?.Dispose();
        }

        return _tokenizer.Decode(output).Trim();
    }

    private static int BestToken(ReadOnlySpan<float> scores)
    {
        var best = 0;
        for (var index = 1; index < scores.Length; index++)
            if (scores[index] > scores[best]) best = index;
        return best;
    }

    public void Dispose()
    {
        _decoder.Dispose();
        _encoder.Dispose();
    }
}
