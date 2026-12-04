/// Shared protocol constants for Sounds Flutter Android app.
class SoundsProtocol {
  static const int magic = 0x534E4453; // SNDS
  static const int version = 2;

  static const int discoveryPort = 51200;
  static const int defaultAudioPort = 51201;
  static const int controlPort = 51202;
  static const int micPort = 51203;
  static const int cameraPort = 51204;

  static const int typeHello = 1;
  static const int typeAck = 2;
  static const int typeBye = 3;
  static const int typeAudio = 10;
  static const int typeMic = 11;
  static const int typeVideoJpeg = 20;

  static const int capSpeaker = 1 << 0;
  static const int capMic = 1 << 1;
  static const int capCamera = 1 << 2;

  static const int flagPcm = 1;

  static const int sampleRate = 48000;
  static const int channels = 2;
  static const int micChannels = 1;
  static const int frameMs = 10;
  static const int frameSamples = sampleRate * frameMs ~/ 1000;
  static const int pcmBytesPerFrame = frameSamples * channels * 2;
  static const int micPcmBytesPerFrame = frameSamples * micChannels * 2;

  static const int audioHeaderSize = 22;
  static const int discoveryHeaderSize = 10;
  static const int videoHeaderSize = 20;

  static const int cameraDefaultWidth = 640;
  static const int cameraDefaultHeight = 480;
  static const int cameraDefaultFps = 15;
}
