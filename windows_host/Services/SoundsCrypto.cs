using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using Sounds.Protocol;

namespace SoundsHost.Services;

/// <summary>
/// Ghép cặp + AES-GCM nhanh cho payload media (không mã hóa header định tuyến).
/// </summary>
public sealed class SoundsCrypto : IDisposable
{
    private byte[]? _key;
    private AesGcm? _aes;

    public bool HasKey => _key != null;

    public void SetPairCode(string code)
    {
        var normalized = NormalizeCode(code);
        _key = DeriveKey(normalized);
        _aes?.Dispose();
        _aes = new AesGcm(_key, SoundsProtocol.AesTagLength);
    }

    public void Clear()
    {
        _aes?.Dispose();
        _aes = null;
        if (_key != null)
        {
            CryptographicOperations.ZeroMemory(_key);
            _key = null;
        }
    }

    public void Dispose() => Clear();

    public static string GeneratePairCode(int length = SoundsProtocol.PairCodeLength)
    {
        const string alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // bỏ dễ nhầm I,O,0,1
        var bytes = RandomNumberGenerator.GetBytes(length);
        var chars = new char[length];
        for (var i = 0; i < length; i++)
        {
            chars[i] = alphabet[bytes[i] % alphabet.Length];
        }
        return new string(chars);
    }

    public static string NormalizeCode(string code) =>
        new string((code ?? string.Empty).Trim().ToUpperInvariant()
            .Where(c => char.IsLetterOrDigit(c)).ToArray());

    public static byte[] DeriveKey(string pairCode)
    {
        // SHA256 nhanh hơn PBKDF2 — phù hợp LAN + mật khẩu ngắn đã đủ entropy ngẫu nhiên 8 ký tự
        var material = Encoding.UTF8.GetBytes("SoundsPairV3|" + NormalizeCode(pairCode));
        return SHA256.HashData(material);
    }

    /// <summary>Token cố định theo khóa ghép cặp (không phụ thuộc tên/caps để tránh lệch nền tảng).</summary>
    public byte[] ComputeAuthToken()
    {
        if (_key == null) throw new InvalidOperationException("Chưa có mã ghép cặp");
        var mac = HMACSHA256.HashData(_key, "SNDS-PAIR-V3"u8.ToArray());
        var token = new byte[SoundsProtocol.AuthTokenLength];
        Buffer.BlockCopy(mac, 0, token, 0, token.Length);
        return token;
    }

    public bool VerifyAuthToken(ReadOnlySpan<byte> token)
    {
        if (_key == null || token.Length < SoundsProtocol.AuthTokenLength) return false;
        var expected = ComputeAuthToken();
        return CryptographicOperations.FixedTimeEquals(
            expected.AsSpan(0, SoundsProtocol.AuthTokenLength),
            token[..SoundsProtocol.AuthTokenLength]);
    }

    /// <summary>Mã hóa plaintext → nonce(12) + cipher + tag(16)</summary>
    public byte[] Encrypt(uint seq, byte channelId, ReadOnlySpan<byte> plain)
    {
        if (_key == null) throw new InvalidOperationException("Chưa có mã ghép cặp");
        var nonce = new byte[SoundsProtocol.AesNonceLength];
        BinaryPrimitives.WriteUInt32LittleEndian(nonce.AsSpan(0, 4), seq);
        nonce[4] = channelId;
        RandomNumberGenerator.Fill(nonce.AsSpan(5));

        var cipher = new byte[plain.Length];
        var tag = new byte[SoundsProtocol.AesTagLength];
        var aes = _aes ?? throw new InvalidOperationException("Chưa có mã ghép cặp");
        aes.Encrypt(nonce, plain, cipher, tag);

        var result = new byte[nonce.Length + cipher.Length + tag.Length];
        Buffer.BlockCopy(nonce, 0, result, 0, nonce.Length);
        Buffer.BlockCopy(cipher, 0, result, nonce.Length, cipher.Length);
        Buffer.BlockCopy(tag, 0, result, nonce.Length + cipher.Length, tag.Length);
        return result;
    }

    public byte[]? Decrypt(uint seq, byte channelId, ReadOnlySpan<byte> payload)
    {
        if (_key == null) return null;
        var min = SoundsProtocol.AesNonceLength + SoundsProtocol.AesTagLength;
        if (payload.Length <= min) return null;

        var nonce = payload[..SoundsProtocol.AesNonceLength];
        var tag = payload[^SoundsProtocol.AesTagLength..];
        var cipher = payload[SoundsProtocol.AesNonceLength..^SoundsProtocol.AesTagLength];
        var plain = new byte[cipher.Length];
        try
        {
            var aes = _aes ?? throw new InvalidOperationException("Chưa có mã ghép cặp");
            aes.Decrypt(nonce, cipher, tag, plain);
            return plain;
        }
        catch (CryptographicException ex)
        {
            Console.Error.WriteLine($"[SoundsCrypto] Decrypt lỗi seq={seq} ch={channelId}: {ex.Message}");
            return null;
        }
    }
}
