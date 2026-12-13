import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyfin_preference/jellyfin_preference.dart';
import 'package:moonfin/playback/media3_player_backend.dart';
import 'package:moonfin/preference/user_preferences.dart';
import 'package:moonfin/util/playback_track_selection.dart';
import 'package:playback_core/playback_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _control = MethodChannel('moonfin/media3_video_control');
const _events = MethodChannel('moonfin/media3_video_events');

// A sidecar added after the source opened re-prepares the player, and an
// episode with several subtitle files showed that as a run of restarts. Sent
// with the source, they are all in the first prepare.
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

  Future<void> tracksReady() async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          _events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            'event': 'tracksChanged',
            'videoTrackCount': 1,
            'audioTrackCount': 1,
            'textTrackCount': 2,
          }),
          (_) {},
        );
    await pumpEventQueue();
  }

  const smart = bool.fromEnvironment('MOONFIN_GERMAN_AUDIO_SMART_SUBS');
  late _EpisodeResolver resolver;

  setUp(() {
    resolver = _EpisodeResolver();
    manager.setResolver(resolver);
    manager.audioTrackSelector = (audio, explicit) =>
        explicit ?? selectPlaybackAudioIndex(audioStreams: audio, prefs: prefs);
    manager.subtitleTrackSelector = (subs, audio, explicit) =>
        explicit ??
        selectPlaybackSubtitleIndex(
          subtitleStreams: subs,
          audioStreams: audio,
          prefs: prefs,
          session: SessionTrackChoices(
            explicitAudioIndex: manager.audioSelectionExplicit
                ? manager.audioStreamIndex
                : null,
            subtitleEnabled: manager.lastExplicitSubtitleEnabled,
            subtitleLanguage: manager.lastExplicitSubtitleLanguage,
          ),
        );
  });

  Future<void> startDubbedEpisode({bool forced = false}) async {
    await manager.playItems([
      {
        'Id': 'one',
        'Type': 'Episode',
        'language': 'eng',
        'dub': true,
        'forced': forced,
      },
    ]);
    await tracksReady();
    expect(manager.subtitleStreamIndex, 2);
  }

  for (final forced in [false, true]) {
    test('leaving German restores full subtitles (forced: $forced)', () async {
      await startDubbedEpisode(forced: forced);
      await manager.changeAudioTrack(4);
      expect(manager.subtitleStreamIndex, smart ? (forced ? 3 : -1) : 2);
      final beforeReturn = calls.length;
      await manager.changeAudioTrack(1);
      expect(manager.subtitleStreamIndex, 2);
      expect(manager.lastExplicitSubtitleEnabled, isNull);
      final picks = calls
          .skip(beforeReturn)
          .where((c) => c.method == 'setSubtitleTrack');
      expect(picks.map((c) => c.arguments['index']), smart ? [1] : isEmpty);
      expect(calls.where((c) => c.method == 'setSource'), hasLength(1));
    });
  }

  test('switching to a dub only removes automatic subtitles', () async {
    await startDubbedEpisode();
    await manager.changeAudioTrack(4);
    expect(manager.subtitleStreamIndex, smart ? -1 : 2);
    expect(manager.lastExplicitSubtitleEnabled, isNull);
    await manager.changeSubtitleTrack(2);
    await manager.changeAudioTrack(1);
    await manager.changeAudioTrack(4);
    expect(manager.subtitleStreamIndex, 2);
    expect(manager.lastExplicitSubtitleEnabled, isTrue);
    await manager.disableSubtitles();
    await manager.changeAudioTrack(1);
    expect(manager.subtitleStreamIndex, -1);
    expect(manager.lastExplicitSubtitleEnabled, isFalse);
    expect(calls.where((c) => c.method == 'setSource'), hasLength(1));
  });

  test('leaving German keeps a brief subtitle up', () async {
    await startDubbedEpisode();
    await manager.changeAudioTrack(4);
    await manager.showSubtitleBriefly(2);
    final selector = manager.subtitleTrackSelector;
    manager.subtitleTrackSelector = (_, _, _) => fail('Brief subtitle active');
    await manager.changeAudioTrack(1);
    expect(manager.briefSubtitleShowing, isTrue);
    expect(manager.subtitleStreamIndex, 2);
    manager.subtitleTrackSelector = selector;
    calls.clear();
    await manager.endBriefSubtitle();
    expect(manager.briefSubtitleShowing, isFalse);
    expect(manager.subtitleStreamIndex, 2);
    expect(manager.lastExplicitSubtitleEnabled, isNull);
    if (smart) {
      expect(calls.where((c) => c.method == 'disableSubtitleTrack'), isEmpty);
    }
  });

  test('an explicit off survives leaving German during a rewind', () async {
    await startDubbedEpisode();
    await manager.changeAudioTrack(4);
    await manager.disableSubtitles();
    await manager.showSubtitleBriefly(2);
    await manager.changeAudioTrack(1);
    expect(manager.briefSubtitleShowing, isTrue);
    await manager.endBriefSubtitle();
    expect(manager.subtitleStreamIndex, -1);
    expect(manager.lastExplicitSubtitleEnabled, isFalse);
    expect(calls.last.method, 'disableSubtitleTrack');
  });

  test('a forced track leaves secondary before becoming primary', () async {
    await startDubbedEpisode(forced: true);
    await manager.changeSecondarySubtitleTrack(3);
    expect(manager.secondarySubtitleStreamIndex, 3);
    calls.clear();
    final saved = Completer<void>();
    final secondaryPicks = <int>[];
    manager.onSecondarySubtitleTrackSelected = (_, index, _) async {
      secondaryPicks.add(index);
      await saved.future;
    };
    manager.onSubtitleTrackSelected = (_, _) => fail('Unexpected manual pick');
    final switching = manager.changeAudioTrack(4);
    await pumpEventQueue();
    expect(calls.where((c) => c.method == 'setSubtitleTrack'), isEmpty);
    saved.complete();
    await switching;
    expect(secondaryPicks, smart ? [-1] : isEmpty);
    expect(manager.secondarySubtitleStreamIndex, smart ? isNull : 3);
    expect(manager.subtitleStreamIndex, smart ? 3 : 2);
    expect(manager.subtitleSelectionExplicit, isFalse);
    expect(manager.lastExplicitSubtitleEnabled, isNull);
    if (smart) {
      expect(
        calls.map((c) => c.method),
        containsAllInOrder(['setSecondarySubtitle', 'setSubtitleTrack']),
      );
      final clear = calls.singleWhere(
        (c) => c.method == 'setSecondarySubtitle',
      );
      expect(clear.arguments['embeddedTrackId'], isNull);
    }
  });

  test('a delayed secondary clear cannot reach a new session', () async {
    await startDubbedEpisode(forced: true);
    await manager.changeSecondarySubtitleTrack(3);
    final saved = Completer<void>();
    manager.onSecondarySubtitleTrackSelected = (_, _, _) => saved.future;
    final switching = manager.changeAudioTrack(4);
    await manager.playItems([
      {'Id': 'two', 'Type': 'Episode', 'language': 'eng'},
    ]);
    await tracksReady();
    calls.clear();
    saved.complete();
    await switching;
    expect(calls, isEmpty);
  });

  test('a pending retry cannot suppress the next transcode retry', () async {
    final release = Completer<void>();
    final requests = <String>[];
    resolver.beforeResolve = (id) async {
      requests.add(id);
      if (id == 'one' && requests.length == 2) await release.future;
    };
    final first = manager.playItems([
      {
        'Id': 'one',
        'Type': 'Episode',
        'language': 'de',
        'remux': smart,
        'transcode': !smart,
      },
    ]);
    await pumpEventQueue();
    expect(requests, ['one', 'one']);
    await manager.playItems([
      {'Id': 'two', 'Type': 'Episode', 'language': 'eng', 'transcode': true},
    ]);
    release.complete();
    await first;
    await tracksReady();
    expect(requests, ['one', 'one', 'two', 'two']);
    expect(resolver.requestedTracks, (1, 2));
    expect(manager.currentResolution?.playSessionId, 'session-two');
    expect(sourceArguments()['url'], 'http://server/two.mkv');
  });

  test(
    'a remux requests the chosen audio and no server-default text',
    () async {
      await manager.playItems([
        {'Id': 'one', 'Type': 'Episode', 'language': 'de', 'remux': true},
      ]);
      await tracksReady();
      if (smart) {
        expect(resolver.requestedTracks, (1, -1));
        expect(resolver.requestedSource, 'source-one');
      } else {
        expect(resolver.requestedTracks, (null, null));
      }
    },
  );

  test('Media3 opens a resumed episode before applying exact tracks', () async {
    const resume = Duration(minutes: 12);
    await manager.playItems(
      [
        {'Id': 'one', 'Type': 'Episode', 'language': 'de-DE'},
        {'Id': 'two', 'Type': 'Episode', 'language': 'ger', 'forced': true},
        {'Id': 'three', 'Type': 'Episode', 'language': 'eng'},
      ],
      startPosition: resume,
      mediaSourceId: 'source-one',
      pinMediaSource: true,
      subtitleStreamIndex: 2,
    );
    expect(sourceArguments()['startPositionMs'], resume.inMilliseconds);
    expect(sourceArguments()['forceSubtitlesDisabledOnStart'], smart);
    await tracksReady();
    expect(manager.subtitleStreamIndex, smart ? -1 : 2);
    expect(calls.any((c) => c.method == 'setSubtitleTrack'), !smart);

    // Standby ends the server session, not the viewer's choice of version.
    calls.clear();
    final episode = manager.queueService.currentItem;
    expect(await manager.stopForBackground(episode), isTrue);
    await manager.startQueuedPlayback(
      startPosition: resume,
      freshResolution: true,
    );
    expect(resolver.requestedSource, smart ? 'source-one' : null);
    expect(sourceArguments()['forceSubtitlesDisabledOnStart'], smart);
    await tracksReady();
    expect(manager.subtitleStreamIndex, smart ? -1 : 2);

    calls.clear();
    await manager.nextInQueue();
    expect(resolver.requestedSource, isNull);
    expect(sourceArguments()['forceSubtitlesDisabledOnStart'], smart);
    await tracksReady();
    expect(manager.subtitleStreamIndex, smart ? 3 : 2);
    final pick = calls.singleWhere((c) => c.method == 'setSubtitleTrack');
    expect(pick.arguments['index'], smart ? 2 : 1);

    calls.clear();
    await manager.nextInQueue();
    expect(sourceArguments()['forceSubtitlesDisabledOnStart'], isFalse);
    await tracksReady();
    expect(manager.subtitleStreamIndex, 2);
  });

  test('the sidecars a source came with go out with the source', () async {
    const sidecars = [
      {
        'url': 'http://server/1.srt',
        'codec': 'srt',
        'language': 'hin',
        'title': 'Hindi',
      },
      {
        'url': 'http://server/2.srt',
        'codec': 'srt',
        'language': 'eng',
        'title': 'English',
      },
    ];

    await backend.play(<String, dynamic>{
      'url': 'http://server/video.mkv',
      'mediaType': 'video',
      'externalSubtitles': sidecars,
    });

    expect(sourceArguments()['externalSubtitles'], sidecars);
  });

  test('a source with no sidecars declares none', () async {
    await backend.play(<String, dynamic>{
      'url': 'http://server/video.mkv',
      'mediaType': 'video',
    });

    expect(sourceArguments()['externalSubtitles'], isEmpty);
  });
}

class _EpisodeResolver extends MediaStreamResolver {
  Future<void> Function(String id)? beforeResolve;
  String? requestedSource;
  late (int?, int?) requestedTracks;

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
    requestedSource = mediaSourceId;
    requestedTracks = (audioStreamIndex, subtitleStreamIndex);
    await beforeResolve?.call(mediaItem['Id'] as String);
    return StreamResolutionResult(
      streamUrl: 'http://server/${mediaItem['Id']}.mkv',
      mediaSourceId: 'source-${mediaItem['Id']}',
      playSessionId: 'session-${mediaItem['Id']}',
      playMethod: mediaItem['remux'] == true
          ? StreamPlayMethod.directStream
          : mediaItem['transcode'] == true
          ? StreamPlayMethod.transcode
          : StreamPlayMethod.directPlay,
      mediaType: 'video',
      selectedAudioStreamIndex: 1,
      selectedSubtitleStreamIndex: 2,
      mediaStreams: [
        {'Type': 'Video', 'Index': 0},
        {'Type': 'Audio', 'Index': 1, 'Language': mediaItem['language']},
        if (mediaItem['dub'] == true)
          {'Type': 'Audio', 'Index': 4, 'Language': 'deu'},
        {
          'Type': 'Subtitle',
          'Index': 2,
          'Language': 'deu',
          'IsDefault': true,
          'Codec': 'subrip',
        },
        if (mediaItem['forced'] == true)
          {
            'Type': 'Subtitle',
            'Index': 3,
            'Language': 'deu',
            'IsForced': true,
            'Codec': 'subrip',
          },
      ],
    );
  }
}
