using System.IO;
using System.Runtime.CompilerServices;
using System.Threading.Channels;
using NAudio.Wave;

namespace OpenCaption;

internal static class Audio
{
    private static readonly WaveFormat Output = new(16000, 16, 1);
    private const int FramesPerSecond = 10;

    public static async IAsyncEnumerable<byte[]> Playback(
        [EnumeratorCancellation] CancellationToken cancellationToken)
    {
        using var capture = new WasapiLoopbackCapture();
        var chunks = Channel.CreateBounded<byte[]>(new BoundedChannelOptions(180)
        {
            SingleReader = true,
            SingleWriter = true,
            FullMode = BoundedChannelFullMode.DropOldest
        });

        using var buffer = new MemoryStream();
        var format = capture.WaveFormat;
        var threshold = format.AverageBytesPerSecond / FramesPerSecond / format.BlockAlign * format.BlockAlign;
        capture.DataAvailable += (_, data) =>
        {
            buffer.Write(data.Buffer, 0, data.BytesRecorded);
            if (buffer.Length < threshold) return;
            chunks.Writer.TryWrite(buffer.ToArray());
            buffer.SetLength(0);
        };
        capture.RecordingStopped += (_, args) => chunks.Writer.TryComplete(args.Exception);
        capture.StartRecording();

        try
        {
            await foreach (var chunk in chunks.Reader.ReadAllAsync(cancellationToken))
            {
                using var raw = new RawSourceWaveStream(new MemoryStream(chunk), format);
                using var converter = new MediaFoundationResampler(raw, Output);
                using var pcm = new MemoryStream();
                var scratch = new byte[16384];
                int count;
                while ((count = converter.Read(scratch, 0, scratch.Length)) > 0)
                    pcm.Write(scratch, 0, count);
                yield return pcm.ToArray();
            }
        }
        finally
        {
            capture.StopRecording();
        }
    }

    public static async IAsyncEnumerable<byte[]> File(
        string path, [EnumeratorCancellation] CancellationToken cancellationToken)
    {
        using var source = new MediaFoundationReader(path);
        using var converter = new MediaFoundationResampler(source, Output);
        while (!cancellationToken.IsCancellationRequested)
        {
            var buffer = new byte[Output.AverageBytesPerSecond / FramesPerSecond];
            var count = converter.Read(buffer, 0, buffer.Length);
            if (count == 0) yield break;
            yield return count == buffer.Length ? buffer : buffer[..count];
            await Task.Yield();
        }
    }

    public static bool ContainsAudio(byte[] samples)
    {
        for (var index = 0; index + 1 < samples.Length; index += 2)
        {
            if (Math.Abs((int)BitConverter.ToInt16(samples, index)) > 150) return true;
        }
        return false;
    }

    public static byte[] ToWave(byte[] samples)
    {
        using var data = new MemoryStream();
        using (var writer = new WaveFileWriter(new NAudio.Utils.IgnoreDisposeStream(data), Output))
            writer.Write(samples, 0, samples.Length);
        return data.ToArray();
    }

}
