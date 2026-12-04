using Concentus;
using Concentus.Enums;
using Sounds.Protocol;

namespace SoundsHost.Services;

public sealed class OpusEncoderService : IDisposable
{
    private readonly IOpusEncoder _encoder;

    public OpusEncoderService()
    {
        // 160 kbps + complexity cao: chất lượng tốt trên LAN, gói vẫn nhỏ hơn PCM nhiều
        _encoder = OpusCodecFactory.CreateEncoder(
            SoundsProtocol.SampleRate,
            SoundsProtocol.Channels,
            OpusApplication.OPUS_APPLICATION_AUDIO);
        _encoder.Bitrate = 160000;
        _encoder.Complexity = 8;
        _encoder.UseVBR = true;
    }

    public int EncodeFrame(short[] pcm, byte[] opusOut)
    {
        if (pcm.Length < SoundsProtocol.FrameSamples * SoundsProtocol.Channels)
        {
            return 0;
        }
        try
        {
            return _encoder.Encode(
                pcm.AsSpan(0, SoundsProtocol.FrameSamples * SoundsProtocol.Channels),
                SoundsProtocol.FrameSamples,
                opusOut.AsSpan(),
                opusOut.Length);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[OpusEncoder] Encode lỗi: {ex.Message}");
            return 0;
        }
    }

    public void Dispose()
    {
        // IOpusEncoder từ Concentus 2.x không luôn IDisposable
    }
}
