import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moonfin/custom/series_progress/series_progress.dart';
import 'package:moonfin/l10n/app_localizations.dart';
import 'package:moonfin/ui/screens/detail/nouveau/shared/nouveau_poster_card.dart';
import 'package:moonfin/ui/widgets/media_card.dart';
import 'package:moonfin_design/moonfin_design.dart';

void main() {
  const blue = Color(0xFF00A4DC);

  test('only what counts episodes takes the violet', () {
    for (final type in ['Series', 'Season', 'Folder']) {
      expect(progressColorFor(type, blue), seriesProgressColor, reason: type);
    }
    for (final type in ['Movie', 'Episode', 'Video', null]) {
      expect(progressColorFor(type, blue), blue, reason: '$type');
    }
  });

  Future<LinearProgressIndicator> bar(WidgetTester tester, Widget card) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: card),
      ),
    );
    return tester.widget(find.byType(LinearProgressIndicator));
  }

  MediaCard mediaCard(String type) => MediaCard(
    title: 'Title',
    width: 150,
    aspectRatio: 2 / 3,
    itemType: type,
    playedPercentage: 40,
    onTap: () {},
  );

  testWidgets('a card draws a show in violet, a film in the accent', (
    tester,
  ) async {
    final show = await bar(tester, mediaCard('Series'));
    expect(show.valueColor!.value, seriesProgressColor);

    final film = await bar(tester, mediaCard('Movie'));
    expect(film.valueColor!.value, AppColorScheme.accent);
    expect(AppColorScheme.accent, isNot(seriesProgressColor));
  });

  NouveauPosterCard nouveauCard(String type) => NouveauPosterCard(
    imageUrl: null,
    title: 'Title',
    width: 150,
    height: 225,
    isFocused: false,
    progress: 0.4,
    itemType: type,
    onTap: () {},
  );

  testWidgets('so does a Nouveau poster', (tester) async {
    final show = await bar(tester, nouveauCard('Series'));
    expect(show.color, seriesProgressColor);

    final film = await bar(tester, nouveauCard('Movie'));
    expect(film.color, isNot(seriesProgressColor));
  });
}
