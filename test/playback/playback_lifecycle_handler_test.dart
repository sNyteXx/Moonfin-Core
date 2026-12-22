import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:moonfin/data/models/aggregated_item.dart';
import 'package:moonfin/playback/playback_lifecycle_handler.dart';
import 'package:moonfin/util/platform_detection.dart';
import 'package:playback_core/playback_core.dart';

class _MockPlaybackManager extends Mock implements PlaybackManager {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    registerFallbackValue(Duration.zero);
  });

  late _MockPlaybackManager manager;
  late QueueService queue;
  late PlayerState playerState;
  late PlaybackLifecycleHandler handler;
  Map<String, dynamic>? offlineMetadata;

  AggregatedItem item(String type) => AggregatedItem(
    id: type,
    serverId: 'server',
    rawData: <String, dynamic>{'Type': type},
  );

  Future<void> asAndroidTv(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    PlatformDetection.setTvMode(true);
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
      PlatformDetection.setTvMode(false);
    }
  }

  setUp(() {
    offlineMetadata = null;
    manager = _MockPlaybackManager();
    queue = QueueService();
    playerState = PlayerState();
    when(() => manager.queueService).thenReturn(queue);
    when(() => manager.state).thenReturn(playerState);
    when(() => manager.backend).thenReturn(null);
    when(
      () => manager.backendMediaPosition,
    ).thenAnswer((_) => playerState.position);
    when(
      () => manager.currentOfflineMetadata,
    ).thenAnswer((_) => offlineMetadata);
    when(() => manager.stopForBackground(any())).thenAnswer((_) async => true);
    when(
      () => manager.startQueuedPlayback(
        startPosition: any(named: 'startPosition'),
        freshResolution: any(named: 'freshResolution'),
      ),
    ).thenAnswer((_) async {});
    when(() => manager.resume()).thenAnswer((_) async {});
    when(() => manager.pause()).thenAnswer((_) async {});
    when(() => manager.seekTo(any())).thenAnswer((_) async {});
    when(() => manager.hasTransportInterceptor).thenReturn(false);
    when(() => manager.playbackDeferredToExternalPlayer).thenReturn(false);
    handler = PlaybackLifecycleHandler(manager);
  });

  tearDown(() {
    WidgetsBinding.instance.removeObserver(handler);
    queue.dispose();
    playerState.dispose();
  });

  for (final type in <String>['TvChannel', 'Movie', 'Episode']) {
    for (final state in <AppLifecycleState>[
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      testWidgets('$state delays the Android TV $type stop for three seconds', (
        tester,
      ) async {
        await asAndroidTv(() async {
          queue.setQueue(<dynamic>[item(type)]);

          handler.didChangeAppLifecycleState(state);
          await tester.pump(const Duration(milliseconds: 2999));

          verifyNever(() => manager.stopForBackground(any()));

          await tester.pump(const Duration(milliseconds: 1));

          verify(() => manager.stopForBackground(any())).called(1);
        });
      });
    }
  }

  testWidgets('a channel handed to an external player is never stopped', (
    tester,
  ) async {
    await asAndroidTv(() async {
      when(() => manager.playbackDeferredToExternalPlayer).thenReturn(true);
      queue.setQueue(<dynamic>[item('TvChannel')]);

      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 5));

      verifyNever(() => manager.stopForBackground(any()));
    });
  });

  testWidgets('duplicate background events schedule and report one stop', (
    tester,
  ) async {
    await asAndroidTv(() async {
      queue.setQueue(<dynamic>[item('LiveTvChannel')]);

      handler.didChangeAppLifecycleState(AppLifecycleState.hidden);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 3));

      verify(() => manager.stopForBackground(any())).called(1);

      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 3));

      verifyNever(() => manager.stopForBackground(any()));
    });
  });

  testWidgets('resume cancels the stop and retains resume restoration', (
    tester,
  ) async {
    await asAndroidTv(() async {
      queue.setQueue(<dynamic>[item('TvChannel')]);
      playerState.setPlaying(true);

      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 2));
      playerState.setPlaying(false);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      verifyNever(() => manager.stopForBackground(any()));
      verify(() => manager.resume()).called(1);
    });
  });

  for (final type in <String>['Movie', 'Episode']) {
    testWidgets('$type timeout resumes through a fresh session at position', (
      tester,
    ) async {
      await asAndroidTv(() async {
        final current = item(type);
        queue.setQueue(<dynamic>[current]);
        playerState.setPosition(const Duration(seconds: 90));
        playerState.setPlaying(true);

        handler.didChangeAppLifecycleState(AppLifecycleState.paused);
        await tester.pump(const Duration(seconds: 3));
        handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await tester.pump();

        verify(() => manager.stopForBackground(current)).called(1);
        verify(
          () => manager.startQueuedPlayback(
            startPosition: const Duration(seconds: 90),
            freshResolution: true,
          ),
        ).called(1);
      });
    });
  }

  testWidgets(
    'Shield wakes before unlock and reopens the stopped episode once',
    (tester) async {
      await asAndroidTv(() async {
        final episode = item('Episode');
        queue.setQueue([episode]);
        const position = Duration(minutes: 17, seconds: 12);
        playerState.setPosition(position);
        playerState.setPlaying(true);
        handler.didChangeAppLifecycleState(AppLifecycleState.hidden);
        handler.setScreenLocked(true);
        playerState.setPlaying(false);
        handler.didChangeAppLifecycleState(AppLifecycleState.paused);
        await tester.pump(const Duration(seconds: 4));
        verify(() => manager.stopForBackground(episode)).called(1);
        playerState.setPosition(Duration.zero);
        await tester.pump(const Duration(seconds: 1));
        verifyNever(() => manager.seekTo(any()));

        // Android TV may send USER_PRESENT late, or not at all.
        handler.didChangeAppLifecycleState(AppLifecycleState.hidden);
        handler.didChangeAppLifecycleState(AppLifecycleState.inactive);
        handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await tester.pump();
        verify(
          () => manager.startQueuedPlayback(
            startPosition: position,
            freshResolution: true,
          ),
        ).called(1);
        handler.setScreenLocked(false);
        await tester.pump();
        verifyNever(() => manager.resume());
        verifyNever(() => manager.seekTo(any()));
        verifyNever(
          () => manager.startQueuedPlayback(
            startPosition: any(named: 'startPosition'),
            freshResolution: true,
          ),
        );
      });
    },
  );

  testWidgets('a quick Shield wake waits for the screen-off pause', (
    tester,
  ) async {
    await asAndroidTv(() async {
      final pause = Completer<void>();
      when(() => manager.pause()).thenAnswer((_) => pause.future);
      queue.setQueue([item('Episode')]);
      playerState.setPlaying(true);
      handler.setScreenLocked(true);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      verifyNever(() => manager.resume());
      // Even the pause Future can complete before the playing stream updates.
      pause.complete();
      await tester.pump();
      verify(() => manager.resume()).called(1);
      verifyNever(() => manager.stopForBackground(any()));
    });
  });

  testWidgets('a Shield lock does not pause the SyncPlay group', (
    tester,
  ) async {
    await asAndroidTv(() async {
      when(() => manager.hasTransportInterceptor).thenReturn(true);
      queue.setQueue([item('Movie')]);
      playerState.setPlaying(true);
      handler.setScreenLocked(true);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 1));
      handler.setScreenLocked(false);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      verifyNever(() => manager.pause());
      verifyNever(() => manager.resume());
      verifyNever(() => manager.seekTo(any()));
    });
  });

  testWidgets('SyncPlay takes over during the TV wake seek', (tester) async {
    await asAndroidTv(() async {
      queue.setQueue([item('Episode')]);
      const position = Duration(minutes: 9);
      playerState.setPlaying(true);
      playerState.setPosition(position);
      handler.setScreenLocked(true);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      playerState.setPosition(Duration.zero);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      verify(() => manager.seekTo(position)).called(1);

      when(() => manager.hasTransportInterceptor).thenReturn(true);
      await tester.pump(const Duration(milliseconds: 150));
      verifyNever(() => manager.resume());
      verifyNever(() => manager.seekTo(any()));
    });
  });

  testWidgets('screen off leaves offline audio playing on TV', (tester) async {
    await asAndroidTv(() async {
      offlineMetadata = {'Type': 'Audio'};
      queue.setQueue(['download']);
      playerState.setPlaying(true);
      handler.setScreenLocked(true);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 11));
      verifyNever(() => manager.pause());
      verifyNever(() => manager.resume());
    });
  });

  testWidgets('a screen-off correction never seeks a replacement', (
    tester,
  ) async {
    await asAndroidTv(() async {
      queue.setQueue([item('Episode')]);
      playerState.setPlaying(true);
      playerState.setPosition(const Duration(minutes: 5));
      handler.setScreenLocked(true);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      queue.setQueue([item('Movie')]);
      playerState.setPosition(Duration.zero);
      await tester.pump(const Duration(milliseconds: 300));
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      verifyNever(() => manager.seekTo(any()));
      verifyNever(() => manager.resume());
    });
  });

  testWidgets('a pending TV pause cannot restart a replacement', (
    tester,
  ) async {
    await asAndroidTv(() async {
      final pause = Completer<void>();
      when(() => manager.pause()).thenAnswer((_) => pause.future);
      queue.setQueue([item('Episode')]);
      playerState.setPlaying(true);
      handler.setScreenLocked(true);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      playerState.setPlaying(false);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      queue.setQueue([item('Movie')]);
      pause.complete();
      await tester.pump();
      verifyNever(() => manager.resume());
    });
  });

  testWidgets('live TV timeout resumes fresh at the live edge', (tester) async {
    await asAndroidTv(() async {
      final current = item('LiveTvChannel');
      queue.setQueue(<dynamic>[current]);
      playerState.setPosition(const Duration(minutes: 12));
      playerState.setPlaying(true);

      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 3));
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();

      verify(() => manager.stopForBackground(current)).called(1);
      verify(
        () => manager.startQueuedPlayback(
          startPosition: Duration.zero,
          freshResolution: true,
        ),
      ).called(1);
    });
  });

  testWidgets('resume racing timeout waits for its claimed cleanup once', (
    tester,
  ) async {
    await asAndroidTv(() async {
      final cleanup = Completer<bool>();
      when(
        () => manager.stopForBackground(any()),
      ).thenAnswer((_) => cleanup.future);
      final current = item('Movie');
      queue.setQueue(<dynamic>[current]);
      playerState.setPosition(const Duration(seconds: 45));
      playerState.setPlaying(true);

      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 3));
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();

      verifyNever(
        () => manager.startQueuedPlayback(
          startPosition: any(named: 'startPosition'),
          freshResolution: any(named: 'freshResolution'),
        ),
      );

      cleanup.complete(true);
      await tester.pump();

      verify(
        () => manager.startQueuedPlayback(
          startPosition: const Duration(seconds: 45),
          freshResolution: true,
        ),
      ).called(1);
    });
  });

  testWidgets('a second standby interrupts a pending Shield restore', (
    tester,
  ) async {
    await asAndroidTv(() async {
      final cleanup = Completer<bool>();
      when(() => manager.stopForBackground(any()))
          .thenAnswer((_) => cleanup.future);
      final episode = item('Episode');
      queue.setQueue([episode]);
      const position = Duration(minutes: 8);
      playerState.setPosition(position);
      playerState.setPlaying(true);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 4));
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      playerState.setPosition(Duration.zero);
      playerState.setPlaying(false);
      handler.didChangeAppLifecycleState(AppLifecycleState.hidden);
      cleanup.complete(true);
      await tester.pump(const Duration(seconds: 4));
      verifyNever(
        () => manager.startQueuedPlayback(
          startPosition: any(named: 'startPosition'),
          freshResolution: true,
        ),
      );
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      verify(() => manager.stopForBackground(episode)).called(1);
      verify(
        () => manager.startQueuedPlayback(
          startPosition: position,
          freshResolution: true,
        ),
      ).called(1);
    });
  });

  testWidgets('an old cleanup cannot consume a new episode wake', (
    tester,
  ) async {
    await asAndroidTv(() async {
      final cleanup = Completer<bool>();
      when(() => manager.stopForBackground(any()))
          .thenAnswer((_) => cleanup.future);
      queue.setQueue([item('Episode')]);
      playerState.setPlaying(true);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 4));
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();

      final next = item('Episode');
      queue.setQueue([next]);
      handler.setScreenLocked(true);
      playerState.setPlaying(false);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      cleanup.complete(true);
      await tester.pump();
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();

      expect(queue.currentItem, same(next));
      verify(() => manager.pause()).called(1);
      verify(() => manager.resume()).called(1);
      verifyNever(
        () => manager.startQueuedPlayback(
          startPosition: any(named: 'startPosition'),
          freshResolution: true,
        ),
      );
    });
  });

  testWidgets('replacement ownership cannot restart the timed-out item', (
    tester,
  ) async {
    await asAndroidTv(() async {
      final cleanup = Completer<bool>();
      when(
        () => manager.stopForBackground(any()),
      ).thenAnswer((_) => cleanup.future);
      final oldItem = item('Movie');
      queue.setQueue(<dynamic>[oldItem]);
      playerState.setPlaying(true);

      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 3));
      queue.setQueue(<dynamic>[item('Episode')]);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      cleanup.complete(true);
      await tester.pump();

      verifyNever(
        () => manager.startQueuedPlayback(
          startPosition: any(named: 'startPosition'),
          freshResolution: any(named: 'freshResolution'),
        ),
      );
    });
  });

  testWidgets('Next Up moving on during a reopen leaves the next item playing', (
    tester,
  ) async {
    await asAndroidTv(() async {
      when(
        () => manager.startQueuedPlayback(
          startPosition: any(named: 'startPosition'),
          freshResolution: any(named: 'freshResolution'),
          autoPlay: any(named: 'autoPlay'),
        ),
      ).thenAnswer((_) async {
        queue.next();
        playerState.setPlaying(true);
      });
      queue.setQueue(<dynamic>[item('Episode'), item('Episode')]);

      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 3));
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();

      expect(queue.currentIndex, 1);
      verifyNever(() => manager.pause());
    });
  });

  testWidgets(
    'audio, offline items, and non-TV platforms do not schedule a stop',
    (tester) async {
      await asAndroidTv(() async {
        for (final type in <String>['Audio', 'AudioBook']) {
          queue.setQueue(<dynamic>[item(type)]);
          handler.didChangeAppLifecycleState(AppLifecycleState.paused);
        }

        offlineMetadata = <String, dynamic>{'Type': 'Movie'};
        queue.setQueue(<dynamic>['offline-file']);
        handler.didChangeAppLifecycleState(AppLifecycleState.paused);

        queue.setQueue(<dynamic>[item('TvChannel')]);
        PlatformDetection.setTvMode(false);
        handler.didChangeAppLifecycleState(AppLifecycleState.paused);

        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        PlatformDetection.setTvMode(true);
        handler.didChangeAppLifecycleState(AppLifecycleState.paused);

        await tester.pump(const Duration(seconds: 4));

        verifyNever(() => manager.stopForBackground(any()));
      });
    },
  );

  testWidgets('a replacement item receives its own three-second timer', (
    tester,
  ) async {
    await asAndroidTv(() async {
      queue.setQueue(<dynamic>[item('Movie')]);
      handler.didChangeAppLifecycleState(AppLifecycleState.hidden);

      await tester.pump(const Duration(seconds: 2));
      queue.setQueue(<dynamic>[item('Episode')]);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);

      await tester.pump(const Duration(milliseconds: 2999));
      verifyNever(() => manager.stopForBackground(any()));

      await tester.pump(const Duration(milliseconds: 1));
      verify(() => manager.stopForBackground(any())).called(1);
    });
  });
  group('under SyncPlay', () {
    // The shape of a group starting a new item while the web tab is hidden:
    // the position we saved on hide is far past where the new item begins.
    Future<void> hideThenLoadNewItemAtZero(WidgetTester tester) async {
      queue.setQueue(<dynamic>[item('Episode')]);
      playerState.setPlaying(true);
      playerState.setPosition(const Duration(minutes: 20));

      handler.didChangeAppLifecycleState(AppLifecycleState.hidden);
      playerState.setPosition(Duration.zero);
      await tester.pump(const Duration(milliseconds: 600));
    }

    testWidgets('a hidden tab never seeks the group back to its old position', (
      tester,
    ) async {
      when(() => manager.hasTransportInterceptor).thenReturn(true);

      await hideThenLoadNewItemAtZero(tester);

      verifyNever(() => manager.seekTo(any()));
    });

    testWidgets('resuming never pauses or seeks the group', (tester) async {
      when(() => manager.hasTransportInterceptor).thenReturn(true);

      await hideThenLoadNewItemAtZero(tester);
      // The group paused for its handshake while we were hidden.
      playerState.setPlaying(false);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      verifyNever(() => manager.seekTo(any()));
      verifyNever(() => manager.pause());
    });

    testWidgets('the corrections still run for a player of its own', (
      tester,
    ) async {
      await hideThenLoadNewItemAtZero(tester);

      verify(
        () => manager.seekTo(const Duration(minutes: 20)),
      ).called(greaterThanOrEqualTo(1));

      // Resuming ends the background correction ticks.
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
