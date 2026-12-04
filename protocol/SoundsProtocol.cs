// Shared protocol constants for Sounds Windows Host (.NET)
namespace Sounds.Protocol;

public static class SoundsProtocol
{
    public const uint Magic = 0x534E4453; // "SNDS"
    public const byte Version = 3;

    public const int DiscoveryPort = 51200;
    public const int DefaultAudioPort = 51201;
    public const int ControlPort = 51202;
    public const int MicPort = 51203;
    public const int CameraPort = 51204;

    public const byte TypeHello = 1;
    public const byte TypeAck = 2;
    public const byte TypeBye = 3;
    public const byte TypeAudio = 10;
    public const byte TypeMic = 11;
    public const byte TypeVideoJpeg = 20;

    public const byte CapSpeaker = 1 << 0;
    public const byte CapMic = 1 << 1;
    public const byte CapCamera = 1 << 2;

    /// <summary>flags bit0 = PCM16; bit1 = payload AES-GCM encrypted</summary>
    public const byte FlagPcm = 1;
    public const byte FlagEncrypted = 1 << 1;

    public const int AuthTokenLength = 8;
    public const int PairCodeLength = 8;
    public const int AesKeyLength = 32;
    public const int AesNonceLength = 12;
    public const int AesTagLength = 16;

    public const int SampleRate = 48000;
    public const int Channels = 2;
    public const int MicChannels = 1;
    public const int FrameMs = 10;
    public const int FrameSamples = SampleRate * FrameMs / 1000;
    public const int PcmBytesPerFrame = FrameSamples * Channels * sizeof(short);
    public const int MicPcmBytesPerFrame = FrameSamples * MicChannels * sizeof(short);

    public const int MaxQueueFrames = 16; // ~160ms — hấp thụ burst WASAPI

    public const int AudioHeaderSize = 22;
    public const int DiscoveryHeaderSize = 10;
    public const int VideoHeaderSize = 20;

    public const int CameraDefaultWidth = 640;
    public const int CameraDefaultHeight = 480;
    public const int CameraDefaultFps = 15;

    /// <summary>QR / deep link: sounds:v3:CODE:HOST_IP</summary>
    public static string BuildPairUri(string code, string hostIp) =>
        $"sounds:v3:{code}:{hostIp}";
}
