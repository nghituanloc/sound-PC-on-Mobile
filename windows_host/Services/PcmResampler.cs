using Sounds.Protocol;

namespace SoundsHost.Services;

/// <summary>
/// PCM16 LE stereo/mono → PCM16 stereo 48 kHz (linear).
/// </summary>
internal static class PcmResampler
{
    public static byte[] Pcm16To48kStereo(byte[] src, int bytes, int sampleRate, int channels)
    {
        if (bytes <= 0 || sampleRate <= 0 || channels <= 0)
            return Array.Empty<byte>();

        var srcFrames = bytes / (2 * channels);
        if (srcFrames <= 0) return Array.Empty<byte>();

        if (sampleRate == SoundsProtocol.SampleRate && channels == SoundsProtocol.Channels)
        {
            var copy = new byte[bytes];
            Buffer.BlockCopy(src, 0, copy, 0, bytes);
            return copy;
        }

        if (sampleRate == SoundsProtocol.SampleRate)
        {
            // Chỉ đổi channel
            var outLen = srcFrames * SoundsProtocol.Channels * 2;
            var dst = new byte[outLen];
            var o = 0;
            for (var i = 0; i < srcFrames; i++)
            {
                short l = BitConverter.ToInt16(src, (i * channels) * 2);
                short r = channels >= 2
                    ? BitConverter.ToInt16(src, (i * channels + 1) * 2)
                    : l;
                dst[o++] = (byte)(l & 0xff);
                dst[o++] = (byte)((l >> 8) & 0xff);
                dst[o++] = (byte)(r & 0xff);
                dst[o++] = (byte)((r >> 8) & 0xff);
            }
            return dst;
        }

        var ratio = (double)SoundsProtocol.SampleRate / sampleRate;
        var dstFrames = Math.Max(1, (int)(srcFrames * ratio));
        var result = new byte[dstFrames * SoundsProtocol.Channels * 2];
        var outIdx = 0;

        for (var i = 0; i < dstFrames; i++)
        {
            var srcPos = i / ratio;
            var i0 = (int)srcPos;
            if (i0 >= srcFrames) i0 = srcFrames - 1;
            var i1 = Math.Min(i0 + 1, srcFrames - 1);
            var t = (float)(srcPos - i0);

            short l0 = BitConverter.ToInt16(src, (i0 * channels) * 2);
            short r0 = channels >= 2
                ? BitConverter.ToInt16(src, (i0 * channels + 1) * 2)
                : l0;
            short l1 = BitConverter.ToInt16(src, (i1 * channels) * 2);
            short r1 = channels >= 2
                ? BitConverter.ToInt16(src, (i1 * channels + 1) * 2)
                : l1;

            // Headroom ~0.85 — tránh full-scale sau resample làm loa ĐT clip/rè
            const float gain = 0.85f;
            var l = (short)Math.Clamp((int)Math.Round((l0 + (l1 - l0) * t) * gain), short.MinValue, short.MaxValue);
            var r = (short)Math.Clamp((int)Math.Round((r0 + (r1 - r0) * t) * gain), short.MinValue, short.MaxValue);
            result[outIdx++] = (byte)(l & 0xff);
            result[outIdx++] = (byte)((l >> 8) & 0xff);
            result[outIdx++] = (byte)(r & 0xff);
            result[outIdx++] = (byte)((r >> 8) & 0xff);
        }

        return result;
    }

    public static void ApplyGainInPlace(byte[] pcm, int bytes, float gain)
    {
        if (pcm == null || bytes <= 1 || Math.Abs(gain - 1f) < 0.001f) return;
        for (var i = 0; i + 1 < bytes; i += 2)
        {
            var s = (short)(pcm[i] | (pcm[i + 1] << 8));
            var v = (int)Math.Round(s * gain);
            v = Math.Clamp(v, short.MinValue, short.MaxValue);
            pcm[i] = (byte)(v & 0xff);
            pcm[i + 1] = (byte)((v >> 8) & 0xff);
        }
    }
}
