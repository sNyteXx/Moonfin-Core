import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:playback_core/playback_core.dart';

import '../data/models/aggregated_item.dart';
import '../util/platform_detection.dart';
import 'media3_player_backend.dart';

class _StaleVideoClaim {
  _StaleVideoClaim({
    required this.item,
    required this.position,
    required this.wasPlaying,
    required this.cleanup,
  });

  final AggregatedItem item;
  final Duration position;
  final bool wasPlaying;
  final Future<bool> cleanup;
}

class PlaybackLifecycleHandler with WidgetsBindingObserver {
  // Detaching the render surface can regress the backend position, but only
  // right after the app goes to the background. _restoreState runs the same
  // correction on resume, so ten seconds of ticks is enough.
  static const int _maxBgCorrectionTicks = 40;
  static const Duration _videoBackgroundGracePeriod = Duration(seconds: 3);

  final PlaybackManager _manager;
  Duration? _savedPosition;
  bool? _wasPlaying;
  Timer? _bgCorrectionTimer;
  int _bgCorrectionTicks = 0;
  bool _bgSeekInFlight = false;
  bool _screenLocked = false;
  Future<void>? _tvLockPause;
  bool _inBackground = false;
  Timer? _videoStopTimer;
  AggregatedItem? _videoStopItem;
  dynamic _savedStateItem;
  _StaleVideoClaim? _staleVideoClaim;
  _StaleVideoClaim? _staleRestoreClaim;

  bool get isScreenLocked => _screenLocked;

  bool _isAudio(dynamic item) {
    if (item is AggregatedItem) return item.isAudioLike;
    if (item is! String) return false;
    final meta = _manager.currentOfflineMetadata;
    final type = meta?['Type']?.toString();
    return type == 'Audio' ||
        type == 'AudioBook' ||
        meta?['MediaType']?.toString() == 'Audio';
  }

  void setScreenLocked(bool locked) {
    if (_screenLocked == locked) return;
    _screenLocked = locked;
    if (locked && PlatformDetection.isAndroid && PlatformDetection.isTV) {
      // SCREEN_OFF can arrive before hidden. Remember the viewer's intent
      // before pausing, and leave the actual restore to the foreground event.
      final item = _manager.queueService.currentItem;
      if (item == null ||
          _isAudio(item) ||
          identical(_staleVideoClaim?.item, item) ||
          _manager.hasTransportInterceptor ||
          _manager.playbackDeferredToExternalPlayer) {
        return;
      }
      _saveState();
      if (_manager.state.isPlaying) {
        _tvLockPause ??= _manager.pause().catchError((Object _) {});
      }
    }
  }

  PlaybackLifecycleHandler(this._manager) {
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _inBackground = false;
      _cancelVideoStop();
      // Android TV may resume before USER_PRESENT, or never send it at all.
      // A released session must be reopened here, not by a later Play/seek.
      if (PlatformDetection.isAndroid && PlatformDetection.isTV) {
        _screenLocked = false;
      }
    }

    final currentItem = _manager.queueService.currentItem;
    if (_isAudio(currentItem)) return;
    switch (state) {
      case AppLifecycleState.inactive:
        if (PlatformDetection.isMobile) _saveState();
        break;
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _inBackground = true;
        _saveState();
        final backend = _manager.backend;
        if (backend is Media3PlayerBackend) {
          unawaited(backend.appPaused());
        }
        _scheduleVideoStop(currentItem);
        break;
      case AppLifecycleState.resumed:
        final backend = _manager.backend;
        if (backend is Media3PlayerBackend &&
            !identical(_staleVideoClaim?.item, currentItem) &&
            !identical(_staleRestoreClaim?.item, currentItem)) {
          unawaited(backend.appResumed());
        }
        unawaited(_restoreState());
        break;
      default:
        break;
    }
  }

  void _scheduleVideoStop(dynamic currentItem) {
    // An external player in front is what took Moonfin away, and stopping
    // here would close a live channel it is still playing.
    if (!PlatformDetection.isAndroid ||
        !PlatformDetection.isTV ||
        currentItem is! AggregatedItem ||
        _manager.playbackDeferredToExternalPlayer) {
      return;
    }

    if (identical(_videoStopItem, currentItem) ||
        identical(_staleVideoClaim?.item, currentItem)) {
      return;
    }

    _videoStopTimer?.cancel();
    _videoStopItem = currentItem;
    _videoStopTimer = Timer(_videoBackgroundGracePeriod, () {
      _videoStopTimer = null;
      if (!identical(_videoStopItem, currentItem) ||
          !identical(_manager.queueService.currentItem, currentItem)) {
        return;
      }
      // The released backend can report zero. Seeking it now would race the
      // fresh session, which already carries its own start position.
      _stopBgCorrection();
      _tvLockPause = null;
      final claim = _StaleVideoClaim(
        item: currentItem,
        position: _isLiveTv(currentItem)
            ? Duration.zero
            : (_savedPosition ?? Duration.zero),
        wasPlaying: _wasPlaying ?? false,
        cleanup: _cleanupVideoSession(currentItem),
      );
      _staleVideoClaim = claim;
      unawaited(claim.cleanup);
    });
  }

  Future<bool> _cleanupVideoSession(AggregatedItem item) async {
    try {
      return await _manager.stopForBackground(item);
    } catch (_) {
      return false;
    }
  }

  bool _isLiveTv(AggregatedItem item) =>
      item.type == 'TvChannel' || item.type == 'LiveTvChannel';

  void _cancelVideoStop() {
    _videoStopTimer?.cancel();
    _videoStopTimer = null;
    _videoStopItem = null;
  }

  void _saveState() {
    final currentItem = _manager.queueService.currentItem;
    if (currentItem == null) return;
    // Flutter passes through hidden again on its way back to resumed.
    if (identical(_staleVideoClaim?.item, currentItem)) return;
    // A previous episode's cleanup must not claim this item's wake.
    _staleVideoClaim = null;
    if (!identical(_staleRestoreClaim?.item, currentItem)) {
      _staleRestoreClaim = null;
    }
    if (!identical(_savedStateItem, currentItem)) {
      _tvLockPause = null;
      _savedPosition = null;
      _wasPlaying = null;
      _savedStateItem = currentItem;
    }

    final newPos = _manager.state.position;
    if (_savedPosition != null && newPos < _savedPosition!) {
      return;
    }

    _savedPosition = newPos;
    _wasPlaying = _manager.state.isPlaying || (_wasPlaying == true);

    if (_wasPlaying != true) {
      _bgCorrectionTimer?.cancel();
      _bgCorrectionTimer = null;
      return;
    }

    _bgCorrectionTimer?.cancel();
    _bgCorrectionTicks = 0;
    _bgCorrectionTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (++_bgCorrectionTicks > _maxBgCorrectionTicks) {
        _stopBgCorrection();
        return;
      }
      _bgCorrect();
    });
    unawaited(_bgCorrect());
  }

  void _stopBgCorrection() {
    _bgCorrectionTimer?.cancel();
    _bgCorrectionTimer = null;
  }

  Future<void> _bgCorrect() async {
    final saved = _savedPosition;
    if (saved == null) return;
    if (!identical(_manager.queueService.currentItem, _savedStateItem)) {
      _stopBgCorrection();
      return;
    }
    // Under SyncPlay the group moves the player, and on web the tab being
    // hidden is exactly when a group starts a new item at a lower position.
    // A corrective seek here would go to the whole group as a request.
    if (_manager.hasTransportInterceptor) {
      _stopBgCorrection();
      return;
    }
    if (_bgSeekInFlight) return;

    final currentPos = _manager.backendMediaPosition;
    if (currentPos >= saved - const Duration(seconds: 1)) return;

    final regressedBy = saved - currentPos;
    if (saved > const Duration(seconds: 1) &&
        regressedBy > const Duration(seconds: 2)) {
      _bgSeekInFlight = true;
      try {
        await _manager.seekTo(saved);
      } finally {
        _bgSeekInFlight = false;
      }
    }
  }

  Future<void> _restoreState() async {
    _bgCorrectionTimer?.cancel();
    _bgCorrectionTimer = null;
    _bgSeekInFlight = false;

    if (_screenLocked) return;

    if (_staleRestoreClaim != null) return;

    final staleClaim = _staleVideoClaim;
    if (staleClaim != null) {
      _staleRestoreClaim = staleClaim;
      _savedPosition = null;
      _wasPlaying = null;
      _savedStateItem = null;

      try {
        final cleanupSucceeded = await staleClaim.cleanup;
        // Keep the original position if the Shield sleeps again before the
        // server has released the session. A later resume can reuse cleanup.
        if (!identical(_staleVideoClaim, staleClaim)) return;
        if (_inBackground || _screenLocked) return;
        _staleVideoClaim = null;
        if (!cleanupSucceeded ||
            !identical(_manager.queueService.currentItem, staleClaim.item)) {
          return;
        }
        await _manager.startQueuedPlayback(
          startPosition: staleClaim.position,
          freshResolution: true,
          autoPlay: staleClaim.wasPlaying,
        );
      } catch (_) {
      } finally {
        if (identical(_staleRestoreClaim, staleClaim)) {
          _staleRestoreClaim = null;
        }
      }
      return;
    }

    // A quick wake can beat both the pause command and its state event.
    // Finish our own pause first, then explicitly undo it on the same item.
    final lockPause = _tvLockPause;
    if (lockPause != null) {
      await lockPause;
      if (!identical(_tvLockPause, lockPause) ||
          _inBackground ||
          _screenLocked) {
        return;
      }
      _tvLockPause = null;
    }
    final savedItem = _savedStateItem;
    final savedPos = _savedPosition;
    final wasPlaying = _wasPlaying;
    _savedPosition = null;
    _wasPlaying = null;
    _savedStateItem = null;

    if (savedPos == null || wasPlaying == null) return;
    // SyncPlay or another item can take over at any await during restore.
    bool canRestore() =>
        !_inBackground &&
        !_screenLocked &&
        identical(_manager.queueService.currentItem, savedItem) &&
        !_manager.hasTransportInterceptor;

    if (!canRestore()) return;

    try {
      if (!wasPlaying && _manager.state.isPlaying) {
        await _manager.pause();
        if (!canRestore()) return;
      }

      final currentPos = _manager.backendMediaPosition;
      final regressedBy = savedPos - currentPos;
      if (savedPos > const Duration(seconds: 1) &&
          regressedBy > const Duration(seconds: 2)) {
        await _manager.seekTo(savedPos);
        if (!canRestore()) return;

        await Future.delayed(const Duration(milliseconds: 120));
        if (!canRestore()) return;
        final verifyPos = _manager.backendMediaPosition;
        if (verifyPos < savedPos - const Duration(seconds: 3)) {
          await _manager.seekTo(savedPos);
          if (!canRestore()) return;
        }
      }

      if (wasPlaying && (lockPause != null || !_manager.state.isPlaying)) {
        await _manager.resume();
      }
    } catch (_) {}
  }
}
