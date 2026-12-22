import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moonfin/custom/tv/tv_tuning.dart';
import 'package:moonfin/ui/widgets/marquee_text.dart';
import 'package:moonfin/util/platform_detection.dart';

void main() {
  tearDown(() => PlatformDetection.setTvMode(false));

  test('a card preview waits longer on a TV only', () {
    const upstream = Duration(milliseconds: 1200);
    expect(cardPreviewDelay(upstream), upstream);
    PlatformDetection.setTvMode(true);
    expect(cardPreviewDelay(upstream), const Duration(milliseconds: 2500));
  });

  test('the air date card is short, unless it has no limit at all', () {
    expect(airDateCardTimeoutMs(7000), 4000);
    expect(airDateCardTimeoutMs(3000), 3000);
    expect(airDateCardTimeoutMs(0), 0);
  });

  group('a line that does not fit', () {
    const line = MarqueeText(
      text: 'A title far too long for its card',
      style: TextStyle(fontSize: 16),
    );

    /// How often the line set off within two minutes, and whether anything
    /// still asks for frames after that.
    Future<({int passes, bool busy})> watch(
      WidgetTester tester,
      Widget child,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(child: SizedBox(width: 80, child: child)),
        ),
      );
      // A group lays its lines out once it knows how long they are.
      await tester.pump();
      await tester.pump();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      var passes = 0;
      var moving = false;
      for (var i = 0; i < 1200; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (position.pixels > 0 && !moving) passes++;
        moving = position.pixels > 0;
      }
      return (passes: passes, busy: moving || tester.binding.hasScheduledFrame);
    }

    for (final (name, child) in [
      ('alone', line),
      ('in a group', const MarqueeGroup(child: line)),
    ]) {
      testWidgets('$name rests after two passes on a TV', (tester) async {
        PlatformDetection.setTvMode(true);
        expect(await watch(tester, child), (passes: 2, busy: false));
      });

      testWidgets('$name keeps going elsewhere', (tester) async {
        final seen = await watch(tester, child);
        expect(seen.passes, greaterThan(2));
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('starts over for a new text', (tester) async {
      PlatformDetection.setTvMode(true);
      await watch(tester, line);
      final again = await watch(
        tester,
        const MarqueeText(
          text: 'Another title far too long for its card',
          style: TextStyle(fontSize: 16),
        ),
      );
      expect(again.passes, 2);
    });
  });
}
