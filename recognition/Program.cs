using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text.Json;
using SherpaOnnx;

if (args.Length != 1) return 2;
try
{
    var directory = Path.Combine(args[0], "reazonspeech-k2-v2-int8");
    Directory.CreateDirectory(directory);
    using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(10) };
    var encoder = await ModelFile("encoder-epoch-99-avg-1.int8.onnx", "2c7bd08a8a99f9ddd0d9e458456577b1f6279214e51426f114f9eced44c54e1d");
    var decoder = await ModelFile("decoder-epoch-99-avg-1.int8.onnx", "8f0bff94d38797b03b762634ed03211a8e303d06cc4603cdd0cf4199d6eb1485");
    var joiner = await ModelFile("joiner-epoch-99-avg-1.int8.onnx", "49cc7ea1d3d35a40a27442db5e89996da64bf0e683a903dce76e99e57a12e4de");
    var tokens = await ModelFile("tokens.txt", "2c3ac659818a48a0c04010e0593bbc4d7c8a24a054340b01131499c05fd52def");
    var config = new OfflineRecognizerConfig();
    config.FeatConfig.SampleRate = 16000;
    config.FeatConfig.FeatureDim = 80;
    config.ModelConfig.Transducer.Encoder = encoder;
    config.ModelConfig.Transducer.Decoder = decoder;
    config.ModelConfig.Transducer.Joiner = joiner;
    config.ModelConfig.Tokens = tokens;
    config.ModelConfig.NumThreads = Math.Min(2, Environment.ProcessorCount);
    using var recognizer = new OfflineRecognizer(config);
    Reply("ready");
    while (Console.ReadLine() is { } line)
    {
        try
        {
            var pcm = Convert.FromBase64String(line);
            var samples = new float[pcm.Length / 2];
            for (var index = 0; index < samples.Length; index++)
                samples[index] = BinaryPrimitives.ReadInt16LittleEndian(pcm.AsSpan(index * 2, 2)) / 32768f;
            using var stream = recognizer.CreateStream();
            stream.AcceptWaveform(16000, samples);
            recognizer.Decode(stream);
            Reply("transcript", stream.Result.Text.Trim());
        }
        catch (Exception error) { Reply("error", error.Message); }
    }
    return 0;

    async Task<string> ModelFile(string name, string hash)
    {
        var path = Path.Combine(directory, name);
        if (File.Exists(path)) return path;
        Reply("progress", $"Downloading ReazonSpeech INT8 · {name}");
        var temporary = path + Guid.NewGuid().ToString("N") + ".part";
        try
        {
            using var response = await http.GetAsync(
                $"https://huggingface.co/reazon-research/reazonspeech-k2-v2/resolve/main/{name}",
                HttpCompletionOption.ResponseHeadersRead);
            response.EnsureSuccessStatusCode();
            await using (var destination = File.Create(temporary))
                await response.Content.CopyToAsync(destination);
            await using (var downloaded = File.OpenRead(temporary))
                if (!Convert.ToHexString(await SHA256.HashDataAsync(downloaded)).Equals(hash, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException($"ReazonSpeech checksum mismatch for {name}.");
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
        return path;
    }
}
catch (Exception error)
{
    Reply("error", error.Message);
    return 1;
}

static void Reply(string kind, string text = "") => Console.WriteLine(JsonSerializer.Serialize(new { kind, text }));
