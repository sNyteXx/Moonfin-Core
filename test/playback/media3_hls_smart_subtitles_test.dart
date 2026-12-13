import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyfin_preference/jellyfin_preference.dart';
import 'package:moonfin/playback/media3_player_backend.dart';
import 'package:moonfin/preference/preference_constants.dart';
import 'package:moonfin/preference/user_preferences.dart';
import 'package:moonfin/util/playback_track_selection.dart';
import 'package:playback_core/playback_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _control = MethodChannel('moonfin/media3_video_control');
const _events = MethodChannel('moonfin/media3_video_events');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Media3PlayerBackend backend;
  late UserPreferences prefs;
  late PlaybackManager manager;
  final calls = <MethodCall>[];

  setUp(() async {
    calls.clear();
    SharedPreferences.setMockInitialValues({});
    final store = PreferenceStore();
    await store.init();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_control, (call) async {
          calls.add(call);
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_events, (_) async => null);
    prefs = UserPreferences(store);
    backend = Media3PlayerBackend(prefs);
    manager = PlaybackManager()..setBackend(backend);
  });

  tearDown(() {
    manager.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_control, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_events, null);
  });

  Map<dynamic, dynamic> sourceArguments() =>
      calls.singleWhere((call) => call.method == 'setSource').arguments as Map;

  const smart = bool.fromEnvironment('MOONFIN_GERMAN_AUDIO_SMART_SUBS');
  Future<void> startRemux() async {
    await prefs.set(UserPreferences.subtitleMode, SubtitleMode.always);
    manager.setResolver(_HlsResolver());
    manager.subtitleTrackSelector = (subs, audio, explicit) =>
        explicit ??
        selectPlaybackSubtitleIndex(
          subtitleStreams: subs,
          audioStreams: audio,
          prefs: prefs,
          session: SessionTrackChoices(
            explicitAudioIndex: manager.audioStreamIndex,
            subtitleEnabled: manager.lastExplicitSubtitleEnabled,
          ),
        );
    await manager.playItems(
      [
        {'Id': 'one', 'Type': 'Episode', 'remux': true},
      ],
      audioStreamIndex: 1,
      audioSelectionExplicit: true,
    );
    expect(manager.subtitleStreamIndex, smart ? -1 : 2);
  }

  test('leaving German requests full text in the HLS remux URL', () async {
    await startRemux();
    calls.clear();
    await manager.changeAudioTrack(4);
    expect(manager.subtitleStreamIndex, 2);
    expect(manager.lastExplicitSubtitleEnabled, isNull);
    // WebVTT is in this playlist only if requested from the server.
    expect(sourceArguments()['url'], 'http://server/main.m3u8?a=4&s=2');
  });

  if (smart) {
    for (final manualOff in [false, true]) {
      test(
        'rewind sidecar never becomes the HLS selection (off: $manualOff)',
        () async {
          await startRemux();
          expect(manager.canShowSubtitleWithoutRestart(5), isTrue);
          if (manualOff) {
            await manager.changeSubtitleTrack(5);
            await manager.disableSubtitles();
            expect(manager.lastExplicitSubtitleEnabled, isFalse);
            expect(manager.subtitleStreamIndex, -1);
          }
          await manager.showSubtitleBriefly(5);
          expect(manager.briefSubtitleShowing, isTrue);
          expect(manager.subtitleStreamIndex, 5);
          calls.clear();
          await manager.changeAudioTrack(4);
          final expected = manualOff ? -1 : 2;
          expect(
            sourceArguments()['url'],
            'http://server/main.m3u8?a=4&s=$expected',
          );
          expect(manager.briefSubtitleShowing, isFalse);
          expect(manager.subtitleStreamIndex, expected);
          await manager.endBriefSubtitle();
          expect(manager.subtitleStreamIndex, expected);
          expect(manager.lastExplicitSubtitleEnabled, manualOff ? false : null);
        },
      );
    }
  }

  for (final (choice, pick, expected, mode) in const [
    ('forced', null, 3, SubtitleMode.forced),
    ('manual', 2, 2, SubtitleMode.forced),
    ('off', -1, -1, SubtitleMode.forced),
    ('manual over off', 2, 2, SubtitleMode.none),
  ]) {
    test('Media3 HLS text at start: $choice', () async {
      await prefs.set(UserPreferences.subtitleMode, mode);
      manager.setResolver(_HlsResolver());
      manager.subtitleTrackSelector = (subs, audio, explicit) =>
          explicit ??
          selectPlaybackSubtitleIndex(
            subtitleStreams: subs,
            audioStreams: audio,
            prefs: prefs,
          );
      await manager.playItems(
        [
          {'Id': 'one', 'Type': 'Episode'},
        ],
        audioStreamIndex: 1,
        audioSelectionExplicit: true,
        subtitleStreamIndex: pick,
        subtitleSelectionExplicit: pick != null,
      );
      final source = sourceArguments();
      expect(manager.subtitleStreamIndex, expected);
      // There is no separate external file to re-enable this track later.
      expect(source['externalSubtitles'], isEmpty);
      if (expected != -1) expect(source['preferredTextLanguage'], 'deu');
      expect(
        source['forceSubtitlesDisabledOnStart'],
        smart ? expected == -1 : mode == SubtitleMode.none,
      );
    });
  }
}

class _HlsResolver extends MediaStreamResolver {
  @override
  Future<StreamResolutionResult> resolve(
    dynamic mediaItem, {
    Map<String, dynamic>? deviceProfile,
    int? maxStreamingBitrate,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    int? startTimeTicks,
    String? mediaSourceId,
    bool pinMediaSource = false,
    bool enableDirectPlay = true,
    bool enableDirectStream = true,
    bool enableTranscoding = true,
  }) async {
    final remux = mediaItem['remux'] == true;
    return StreamResolutionResult(
      streamUrl:
          'http://server/main.m3u8?a=$audioStreamIndex&s=$subtitleStreamIndex',
      mediaSourceId: 'version',
      playSessionId: 'session',
      playMethod: remux
          ? StreamPlayMethod.directStream
          : StreamPlayMethod.transcode,
      mediaType: 'video',
      selectedAudioStreamIndex: audioStreamIndex,
      selectedSubtitleStreamIndex: subtitleStreamIndex,
      externalSubtitles: [
        if (remux)
          const ExternalSubtitle(
            deliveryUrl: 'http://server/5.srt',
            codec: 'srt',
            streamIndex: 5,
          ),
      ],
      mediaStreams: [
        {'Type': 'Video', 'Index': 0},
        {'Type': 'Audio', 'Index': 1, 'Language': 'deu'},
        if (remux) {'Type': 'Audio', 'Index': 4, 'Language': 'eng'},
        if (remux)
          {
            'Type': 'Subtitle',
            'Index': 5,
            'Codec': 'srt',
            'Language': 'fra',
            'IsExternal': true,
            'DeliveryMethod': 'External',
            'DeliveryUrl': 'http://server/5.srt',
          },
        for (final index in [2, if (!remux) 3])
          {
            'Type': 'Subtitle',
            'Index': index,
            'Language': 'deu',
            'Codec': 'webvtt',
            'DeliveryMethod': 'Hls',
            'IsForced': index == 3,
          },
      ],
    );
  }
}
