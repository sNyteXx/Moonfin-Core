/// Tells a show's progress apart from a title someone is part way through.
library;

import 'dart:ui';

/// The violet from Moonfin's logo.
const seriesProgressColor = Color(0xFFAA5CC3);

/// The bar on a show counts watched episodes, the one on a film or an episode
/// says how far into it the viewer is. Both came in the accent color, so a
/// half watched show looked like something to resume.
///
/// Folder browsing hands its shows and seasons over as a 'Folder', whose bar
/// counts what's inside just the same. [otherwise] is upstream's color, which
/// everything else keeps.
Color progressColorFor(String? itemType, Color otherwise) => switch (itemType) {
  'Series' || 'Season' || 'Folder' => seriesProgressColor,
  _ => otherwise,
};
