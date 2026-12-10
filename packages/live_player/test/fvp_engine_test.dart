import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fvp/mdk.dart' as mdk;
import 'package:live_core/live_core.dart';
import 'package:live_media/live_media.dart';
import 'package:live_player/live_player.dart';

import 'support/fake_engine.dart';

/// A 1x1 PNG: enough for the frozen frame, which only has to be a decodable
/// picture at the spot the texture was.
final Uint8List _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  group('G01: the fvp engine', () {
    test('the decoder order: the platform hardware ones first, software behind them', () {
      // 3.x's hardware-decoder order: the platform's hardware decoders first,
      // then FFmpeg's software decoders and the stand-alone dav1d.
      expect(fvpVideoDecoders(FvpPlatform.android, hardwareDecoding: true), [
        'AMediaCodec',
        'MediaCodec',
        'FFmpeg',
        'dav1d',
      ]);
      expect(fvpVideoDecoders(FvpPlatform.ios, hardwareDecoding: true), ['VT', 'FFmpeg', 'dav1d']);
      expect(fvpVideoDecoders(FvpPlatform.macos, hardwareDecoding: true), ['VT', 'hap', 'FFmpeg', 'dav1d']);
      expect(fvpVideoDecoders(FvpPlatform.windows, hardwareDecoding: true), [
        'MFT:d3d=11',
        'D3D11',
        'DXVA',
        'CUDA',
        'hap',
        'FFmpeg',
        'dav1d',
      ]);
      expect(fvpVideoDecoders(FvpPlatform.linux, hardwareDecoding: true), [
        'VAAPI',
        'CUDA',
        'VDPAU',
        'hap',
        'FFmpeg',
        'dav1d',
      ]);
      // 3.x's "硬件解码" off decodes with FFmpeg alone.
      expect(fvpVideoDecoders(FvpPlatform.android, hardwareDecoding: false), ['FFmpeg']);
    });

    test('the headers as libmdk reads them', () {
      expect(fvpHeaderLines(const {}), '');
      expect(
        fvpHeaderLines(const {'User-Agent': 'PureLive/5.0', 'Referer': 'https://live.bilibili.com'}),
        'User-Agent: PureLive/5.0\r\nReferer: https://live.bilibili.com\r\n',
      );
    });

    test('the download speed takes the median, so one burst poll is ignored', () {
      // libmdk's running bit rate tracks the read speed but a single poll can
      // land far above the link (a 1.2 Mbps source once read 3.3 Gbps), and
      // the mean of three samples would carry that spike into the panel.
      expect(medianOf(const []), isNull);
      expect(medianOf(const [2400000]), 2400000);
      expect(medianOf(const [2000000, 2400000]), 2400000);
      expect(medianOf(const [2000000, 3300000000.0, 2400000]), 2400000);
      expect(medianOf(const [908688, 1565781, 2623251, 2400000, 3320394040.0]), 2400000);
    });

    test('the picture size: the sample aspect ratio, then a quarter turn', () {
      expect(fvpDisplaySizeOf(width: 1920, height: 1080), (width: 1920, height: 1080));
      // Anamorphic SD: 720x480 stored, 16:9 shown.
      expect(fvpDisplaySizeOf(width: 720, height: 480, par: 1.5), (width: 720, height: 320));
      // A phone holding the camera upright: a 90 turn swaps the sides.
      expect(fvpDisplaySizeOf(width: 1920, height: 1080, rotation: 90), (width: 1080, height: 1920));
      expect(fvpDisplaySizeOf(width: 1920, height: 1080, rotation: 180), (width: 1920, height: 1080));
      // Not probed yet.
      expect(fvpDisplaySizeOf(width: 0, height: 1080), isNull);
      expect(fvpDisplaySizeOf(width: 1920, height: 0), isNull);
    });

    test('the actual decoder is the name libmdk reports, never the request', () {
      // libmdk names the decoder it opened in the `decoder.video` event's
      // detail; the panel's “实际解码” row shows that, so a hardware decoder
      // that rejected the profile reports the software fallback instead.
      expect(fvpDecoderOf(const mdk.MediaEvent(0, 'decoder.video', 'MediaCodec')), 'MediaCodec');
      expect(fvpDecoderOf(const mdk.MediaEvent(0, 'decoder.video', 'FFmpeg')), 'FFmpeg');
      expect(fvpDecoderOf(const mdk.MediaEvent(0, 'decoder.video', 'VT')), 'VT');
      // The same category also reports the decoder's output size and a failed
      // open; neither names a decoder.
      expect(fvpDecoderOf(const mdk.MediaEvent(0, 'decoder.video', 'size')), isNull);
      expect(fvpDecoderOf(const mdk.MediaEvent(-1, 'decoder.video', 'open')), isNull);
      expect(fvpDecoderOf(const mdk.MediaEvent(1, 'decoder.video', 'MediaCodec')), isNull);
      expect(fvpDecoderOf(const mdk.MediaEvent(0, 'decoder.video', '  ')), isNull);
      // Other categories name no video decoder.
      expect(fvpDecoderOf(const mdk.MediaEvent(0, 'decoder.audio', 'FFmpeg')), isNull);
      expect(fvpDecoderOf(const mdk.MediaEvent(0, 'video', '1st_frame')), isNull);
    });

    test('the stored engine name, and mpv for anything else', () {
      expect(PlaybackEngineKind.of('fvp'), PlaybackEngineKind.fvp);
      expect(PlaybackEngineKind.of('mpv'), PlaybackEngineKind.mpv);
      expect(PlaybackEngineKind.of('ijk'), PlaybackEngineKind.mpv);
      expect(PlaybackEngineKind.of(null), PlaybackEngineKind.mpv);
      expect(PlaybackEngineKind.fvp.name, 'fvp');
    });

    testWidgets('the view draws the engine texture at the picture size with the fit', (tester) async {
      final engine = TextureFakeEngine();
      final session = PlaybackSession(engine: () async => engine, opener: MediaOpener());
      await session.open(
        PlaybackRequest(
          site: 'douyu',
          plan: PlaybackPlan.of(LivePlayUrlResolution.lines(const [LivePlayLine('https://a.example/1.flv')])),
        ),
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: LiveVideoView(session: session, fit: BoxFit.cover, alignment: Alignment.topCenter),
        ),
      );
      // The engine has no picture yet: the fill only, as before the open.
      expect(find.byType(Texture), findsNothing);

      engine.frameSize.value = const Size(1080, 1920);
      engine.textureId.value = 7;
      await tester.pump();

      final texture = tester.widget<Texture>(find.byType(Texture));
      expect(texture.textureId, 7);
      final box = tester.widget<SizedBox>(
        find.ancestor(of: find.byType(Texture), matching: find.byType(SizedBox)).first,
      );
      expect(box.width, 1080);
      expect(box.height, 1920);
      final fitted = tester.widget<FittedBox>(find.byType(FittedBox));
      expect(fitted.fit, BoxFit.cover);
      expect(fitted.alignment, Alignment.topCenter);

      // A two-finger gesture hands over a captured frame instead of the live
      // texture: `Texture.freeze` does not stop libmdk from taking new frames,
      // so the picture kept changing under the zoom.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: LiveVideoView(
            session: session,
            fit: BoxFit.cover,
            alignment: Alignment.topCenter,
            frozenFrame: _onePixelPng,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Texture), findsNothing);
      final frozen = tester.widget<Image>(find.byType(Image));
      expect(frozen.image, isA<MemoryImage>());
      expect(frozen.fit, BoxFit.cover);
      expect(frozen.alignment, Alignment.topCenter);
      expect(frozen.gaplessPlayback, isTrue);

      // The fingers leave: the live picture comes back on the same texture.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: LiveVideoView(session: session, fit: BoxFit.cover),
        ),
      );
      await tester.pump();
      expect(find.byType(Image), findsNothing);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 7);

      // A stopped or disposed engine's picture goes back to the fill.
      engine.textureId.value = null;
      await tester.pump();
      expect(find.byType(Texture), findsNothing);

      await session.stop();
      await tester.pump();
      await session.dispose();
    });
  });

  group("G01: the fvp playback info reads like mpv's", () {
    test('a video track is described the way mpv describes it', () {
      final h264 = mdk.VideoCodecParameters()
        ..codec = 'h264'
        ..profile = 100
        ..formatName = 'yuv420p'
        ..width = 1920
        ..height = 1080;
      expect(fvpVideoCodecDescription(h264), 'h264 (High), yuv420p, 1920x1080');
      // A profile the table does not know stays unnamed rather than a number.
      h264
        ..codec = 'mpeg4'
        ..profile = 999;
      expect(fvpVideoCodecDescription(h264), 'mpeg4, yuv420p, 1920x1080');
      // What libmdk did not fill is left out, never invented.
      expect(fvpVideoCodecDescription(mdk.VideoCodecParameters()..codec = ''), isNull);
      expect(fvpVideoCodecDescription(mdk.VideoCodecParameters()..codec = 'hevc'), 'hevc');
      expect(fvpVideoCodecDescription(null), isNull);
    });

    test('an audio track carries its rate, layout, sample format and bit rate', () {
      final aac = mdk.AudioCodecParameters()
        ..codec = 'aac'
        ..profile = 2
        ..sampleRate = 48000
        ..channels = 2
        ..rawSampleSize = 4
        ..isFloat = true
        ..isPlanar = true
        ..bitRate = 160000;
      expect(fvpAudioCodecDescription(aac), 'aac (LC), 48000 Hz, stereo, fltp, 160 kbps');
      aac
        ..channels = 1
        ..isPlanar = false
        ..isFloat = false
        ..rawSampleSize = 2;
      expect(fvpAudioCodecDescription(aac), 'aac (LC), 48000 Hz, mono, s16, 160 kbps');
      aac.channels = 6;
      expect(fvpAudioCodecDescription(aac), 'aac (LC), 48000 Hz, 6 channels, s16, 160 kbps');
      expect(fvpAudioCodecDescription(null), isNull);
    });

    test('the engine line names the libmdk build the way mpv names its own', () {
      // MDK_version packs major*10000 + minor*100 + patch.
      expect(fvpBuildName(8960), 'libmdk 0.89.60');
      expect(fvpBuildName(10001), 'libmdk 1.0.1');
      expect(fvpBuildName(0), 'mdk-0');
    });

    test('a software decoder libmdk opened is not read as hardware', () {
      // mpv says `no` for software; libmdk names `FFmpeg`, so the same state
      // must read the same from both engines.
      const fellBack = PlaybackStats(
        hardwareDecoder: 'FFmpeg',
        softwareDecoders: fvpSoftwareDecoders,
        requestedHardwareDecoder: 'AMediaCodec,MediaCodec',
      );
      expect(fellBack.hardwareDecodeStatus, HardwareDecodeStatus.fallbackToSoftware);
      const deliberate = PlaybackStats(hardwareDecoder: 'FFmpeg', softwareDecoders: fvpSoftwareDecoders);
      expect(deliberate.hardwareDecodeStatus, HardwareDecodeStatus.software);
      const hardware = PlaybackStats(
        hardwareDecoder: 'MediaCodec',
        softwareDecoders: fvpSoftwareDecoders,
        requestedHardwareDecoder: 'AMediaCodec,MediaCodec',
      );
      expect(hardware.hardwareDecodeStatus, HardwareDecodeStatus.zeroCopy);
      // mpv's own way of saying software keeps working.
      expect(const PlaybackStats(hardwareDecoder: 'no').hardwareDecodeStatus, HardwareDecodeStatus.software);
    });

    test('the requested decoders are the order libmdk is asked for', () {
      // mpv reports its `hwdec` name in this row; the fvp engine reports the
      // ordered decoder list instead of pretending to have mpv's option.
      // The default configuration is Android with hardware decoding on.
      expect(fvpRequestedDecoders(const FvpEngineConfig()), 'AMediaCodec,MediaCodec');
      // The default configuration asks for hardware decoding.
      expect(fvpRequestedDecoders(const FvpEngineConfig(platform: FvpPlatform.ios)), 'VT');
      // “硬件解码” off is a deliberate software request, which mpv reports as
      // `hwdec=no`: no request, not a list of software decoders.
      expect(fvpRequestedDecoders(const FvpEngineConfig(platform: FvpPlatform.ios, hardwareDecoding: false)), isNull);
    });
  });
}
