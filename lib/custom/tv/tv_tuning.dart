/// Where the fork gives up a little show so a TV box has less to do.
library;

import 'dart:math' as math;

import '../../util/platform_detection.dart';

/// How long a Home card holds the focus before its video preview starts.
///
/// Each start costs the server a transcode and the box a player, so on a TV
/// cards the viewer only passes on the way to another don't get one.
/// [elsewhere] is upstream's delay, which stays on other devices.
Duration cardPreviewDelay(Duration elsewhere) =>
    PlatformDetection.isTV ? const Duration(milliseconds: 2500) : elsewhere;

/// How long the card that says when the next episode airs holds the last
/// frame. Nothing plays after it, so it needn't wait as long as the Next Up
/// card does. A shorter [nextUpTimeoutMs] stands, as does 0 for no limit.
int airDateCardTimeoutMs(int nextUpTimeoutMs) =>
    math.min(nextUpTimeoutMs, 4000);

/// How often a line of text that doesn't fit scrolls through before it rests.
///
/// Every step redraws the whole screen, which kept a box at more than half a
/// core for as long as a card with a long title had the focus. [requested] is
/// what the caller asked for, null for no limit.
int? scrollingLinePasses(int? requested) =>
    requested ?? (PlatformDetection.isTV ? 2 : null);
