using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;

namespace OpenCaption;

internal static class TranslationModel
{
    private const string BaseUrl = "https://huggingface.co/kein5/m2m100_418M-onnx-int8/resolve/edfdb3e670e257cee60858861031fe40e2e17934/";
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(30) };
    private static readonly ModelFile[] Files =
    [
        new("encoder_model_quantized.onnx", 152962633, "10682bd44f3f3712e07d132d8f419812da9d71dfed1983db1144300b3e8ac7be"),
        new("decoder_model_merged_quantized.onnx", 204415021, "6b2dedcb10e06a2d5217ab42f521e751ded0a25dab3dcea8c469712409e629ce"),
        new("vocabulary.data", 131186688, "9b005d492b924caa229f01b946a396453da0c18a3a0177957d781a49077ba5a1"),
        new("LICENSE", 1086, "52412d7bc7ce4157ea628bbaacb8829e0a9cb3c58f57f99176126bc8cf2bfc85")
    ];

    public static string DirectoryPath { get; } = Path.Combine(Whisper.DataDirectory, "m2m100-418m-int8-edfdb3e");

    private static bool IsReady => Files.All(file =>
    {
        var info = new FileInfo(Path.Combine(DirectoryPath, file.Name));
        return info.Exists && info.Length == file.Length;
    });

    public static async Task Prepare(IProgress<string> progress, CancellationToken cancellationToken)
    {
        if (IsReady) return;

        var staging = DirectoryPath + "." + Guid.NewGuid().ToString("N") + ".part";
        Directory.CreateDirectory(staging);
        try
        {
            var total = Files.Sum(file => file.Length);
            long received = 0;
            var watch = Stopwatch.StartNew();
            var buffer = new byte[65536];
            foreach (var file in Files)
            {
                using var response = await Http.GetAsync(BaseUrl + file.Name,
                    HttpCompletionOption.ResponseHeadersRead, cancellationToken).ConfigureAwait(false);
                response.EnsureSuccessStatusCode();
                using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                await using var source = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
                await using var destination = System.IO.File.Create(Path.Combine(staging, file.Name));
                long length = 0;
                int count;
                while ((count = await source.ReadAsync(buffer, cancellationToken).ConfigureAwait(false)) > 0)
                {
                    length += count;
                    if (length > file.Length)
                        throw new InvalidDataException($"Invalid M2M100 download size: {file.Name}.");
                    await destination.WriteAsync(buffer.AsMemory(0, count), cancellationToken).ConfigureAwait(false);
                    hash.AppendData(buffer, 0, count);
                    received += count;
                    if (watch.ElapsedMilliseconds < 200) continue;
                    progress.Report($"M2M100 {received / (double)total:P0} · {received / 1048576d:0} / {total / 1048576d:0} MiB");
                    watch.Restart();
                }
                if (length != file.Length ||
                    !Convert.ToHexString(hash.GetHashAndReset()).Equals(file.Sha256, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException($"M2M100 download verification failed: {file.Name}.");
            }

            cancellationToken.ThrowIfCancellationRequested();
            // Serialize publication if two copies of the app download the model at the same time.
            using var ready = new Mutex(false, @"Local\OpenCaption-M2M100-edfdb3e");
            try { ready.WaitOne(); }
            catch (AbandonedMutexException) { }
            try
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (!IsReady)
                {
                    if (Directory.Exists(DirectoryPath)) Directory.Delete(DirectoryPath, recursive: true);
                    Directory.Move(staging, DirectoryPath);
                }
            }
            finally { ready.ReleaseMutex(); }
        }
        finally
        {
            if (Directory.Exists(staging)) Directory.Delete(staging, recursive: true);
        }
    }

    private sealed record ModelFile(string Name, long Length, string Sha256);
}
