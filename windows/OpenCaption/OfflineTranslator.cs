using System.IO;
using System.Text.Json;
using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.Tokenizers;

namespace OpenCaption;

internal sealed class OfflineTranslator : IDisposable
{
    public static string[] LanguageCodes => TranslationLanguages.M2M100;

    private readonly bool _nllb;
    private readonly SentencePieceTokenizer _tokenizer;
    private readonly Dictionary<string, int> _vocabulary;
    private readonly Dictionary<int, int> _pieceIds;
    private readonly InferenceSession _encoder;
    private readonly InferenceSession _decoder;

    public static string NormalizeLanguage(string code) => code == "jw" ? "jv" : code;
    public static bool Supports(string code, bool nllb = false) => nllb
        ? TranslationLanguages.Nllb.Contains(TranslationLanguages.NllbCode(code))
        : Array.IndexOf(TranslationLanguages.M2M100, NormalizeLanguage(code)) >= 0;

    public OfflineTranslator(bool nllb = false)
    {
        _nllb = nllb;
        var directory = TranslationModel.DirectoryPath(nllb);
        var tokenizerPath = nllb ? directory : Path.Combine(AppContext.BaseDirectory, "translation");
        using var model = System.IO.File.OpenRead(Path.Combine(tokenizerPath, "sentencepiece.bpe.model"));
        _tokenizer = SentencePieceTokenizer.Create(model, false, false);
        if (nllb)
        {
            using var document = JsonDocument.Parse(System.IO.File.ReadAllBytes(Path.Combine(directory, "tokenizer.json")));
            _vocabulary = new Dictionary<string, int>(StringComparer.Ordinal);
            var vocabulary = document.RootElement.GetProperty("model").GetProperty("vocab");
            if (vocabulary.ValueKind == JsonValueKind.Array)
            {
                var index = 0;
                foreach (var piece in vocabulary.EnumerateArray()) _vocabulary[piece[0].GetString()!] = index++;
            }
            else
            {
                foreach (var piece in vocabulary.EnumerateObject()) _vocabulary[piece.Name] = piece.Value.GetInt32();
            }
            foreach (var token in document.RootElement.GetProperty("added_tokens").EnumerateArray())
                _vocabulary[token.GetProperty("content").GetString()!] = token.GetProperty("id").GetInt32();
        }
        else
        {
            using var vocabulary = System.IO.File.OpenRead(Path.Combine(tokenizerPath, "vocab.json"));
            _vocabulary = JsonSerializer.Deserialize<Dictionary<string, int>>(vocabulary)
                ?? throw new InvalidDataException("The M2M100 vocabulary is empty.");
        }
        _pieceIds = _vocabulary
            .Where(entry => _tokenizer.Vocabulary.ContainsKey(entry.Key))
            .ToDictionary(entry => entry.Value, entry => _tokenizer.Vocabulary[entry.Key]);
        using var options = new SessionOptions
        {
            IntraOpNumThreads = Math.Clamp(Environment.ProcessorCount / 2, 1, 4),
            EnableCpuMemArena = false
        };
        _encoder = new InferenceSession(Path.Combine(directory, "encoder_model_quantized.onnx"), options);
        try
        {
            _decoder = new InferenceSession(Path.Combine(directory, "decoder_model_merged_quantized.onnx"), options);
        }
        catch
        {
            _encoder.Dispose();
            throw;
        }
    }

    public string Translate(string text, string source, string target, CancellationToken cancellationToken) =>
        TranslateBatch([text], source, target, cancellationToken)[0];

    public string[] TranslateBatch(IReadOnlyList<string> texts, string source, string target,
        CancellationToken cancellationToken)
    {
        if (texts.Count == 0) return [];
        var end = _vocabulary["</s>"];
        var unknown = _vocabulary["<unk>"];
        var sourceId = LanguageId(source);
        var targetId = LanguageId(target);
        var encodedTexts = texts.Select(text => _tokenizer.EncodeToTokens(text, out _)).ToArray();
        var batch = texts.Count;
        var width = encodedTexts.Max(pieces => pieces.Count) + 2;
        var input = Enumerable.Repeat((long)_vocabulary["<pad>"], batch * width).ToArray();
        var attention = new long[input.Length];
        for (var row = 0; row < batch; row++)
        {
            var offset = row * width;
            var pieces = encodedTexts[row];
            input[offset] = sourceId;
            for (var index = 0; index < pieces.Count; index++)
                input[offset + index + 1] = _vocabulary.GetValueOrDefault(pieces[index].Value, unknown);
            input[offset + pieces.Count + 1] = end;
            Array.Fill(attention, 1L, offset, pieces.Count + 2);
        }
        using var options = new RunOptions();
        using var cancellation = cancellationToken.Register(() => options.Terminate = true);
        cancellationToken.ThrowIfCancellationRequested();

        using var ids = OrtValue.CreateTensorValueFromMemory(input, [batch, width]);
        using var mask = OrtValue.CreateTensorValueFromMemory(attention, [batch, width]);
        using var encoded = _encoder.Run(options,
            new Dictionary<string, OrtValue> { ["input_ids"] = ids, ["attention_mask"] = mask },
            _encoder.OutputNames);
        using var emptyCache = OrtValue.CreateTensorValueFromMemory(Array.Empty<float>(), [batch, 16, 0, 64]);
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
        var output = texts.Select(_ => new List<int>()).ToArray();
        IDisposableReadOnlyCollection<OrtValue>? initial = null;
        IDisposableReadOnlyCollection<OrtValue>? previous = null;
        try
        {
            // M2M100 starts at EOS and forces the requested language as its first token.
            var tokens = Enumerable.Repeat((long)end, batch).ToArray();
            for (var step = 0; step < 256; step++)
            {
                cancellationToken.ThrowIfCancellationRequested();
                using var current = OrtValue.CreateTensorValueFromMemory(tokens, [batch, 1]);
                inputs["input_ids"] = current;
                inputs["use_cache_branch"] = previous is null ? withoutCache : withCache;
                foreach (var cache in cacheInputs)
                    inputs[cache.Input] = previous is null ? emptyCache :
                        (cache.CrossAttention ? initial! : previous).ElementAt(cache.Output);

                var result = _decoder.Run(options, inputs, names);
                if (previous is not null && previous != initial) previous.Dispose();
                previous = result;
                initial ??= result;
                var logits = result.First().GetTensorDataAsSpan<float>();
                var vocabularySize = logits.Length / batch;
                for (var row = 0; row < batch; row++)
                {
                    if (step > 0 && tokens[row] == end) continue;
                    var token = step == 0 ? targetId : BestToken(logits.Slice(row * vocabularySize, vocabularySize));
                    tokens[row] = token;
                    if (token != end && _pieceIds.TryGetValue(token, out var piece)) output[row].Add(piece);
                }
                if (tokens.All(token => token == end)) break;
            }
        }
        finally
        {
            if (previous != initial) previous?.Dispose();
            initial?.Dispose();
        }

        return output.Select(pieces => _tokenizer.Decode(pieces).Trim()).ToArray();
    }

    private int LanguageId(string code) => _nllb
        ? _vocabulary[TranslationLanguages.NllbCode(code)]
        : _vocabulary.Count + Array.IndexOf(TranslationLanguages.M2M100, NormalizeLanguage(code));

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
