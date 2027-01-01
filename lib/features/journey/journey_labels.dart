import 'package:material_ui/material_ui.dart';

import '../../core/api/models.dart';
import '../../l10n/l10n.dart';

/// [JourneyOption.type] of a ride followed from a vehicle the user is already in ("Je suis à bord"): it starts at the
/// stop the vehicle last left, not one they got on at
const aboardJourneyType = 'aboard';

/// A place of a journey as Navitia names it, `14 Rue Auber (Paris)`: its name and its town apart; no town when the
/// label has none or only repeats the name (`Asnières-sur-Seine (Asnières-sur-Seine)`)
({String name, String? town}) placeParts(String label) {
  final match = RegExp(r'^(.*\S)\s*\(([^()]+)\)$').firstMatch(label.trim());
  if (match == null) {
    return (name: label, town: null);
  }
  final name = match.group(1)!;
  final town = match.group(2)!.trim();
  return (name: name, town: town.toLowerCase() == name.toLowerCase() ? null : town);
}

/// A stop of a journey without its town: the timeline and the map say where it is
String stopName(String label) => placeParts(label).name;

/// A Vélib ride: a bike taken at a station and left at another (Navitia names its ends `Station Vélib …`)
bool isBikeShare(JourneySection section) =>
    section.kind == SectionKind.bike && (section.from?.name.startsWith('Station Vélib') ?? false);

/// Icon of a move: a bike for a bike ride, a walker otherwise
IconData moveIcon(SectionKind kind) => kind == SectionKind.bike ? Icons.pedal_bike : Icons.directions_walk;

/// What to do on a move, in GO's instructions: `Marchez`, `Pédalez`, `Correspondance : marchez`
String moveVerb(SectionKind kind) => switch (kind) {
      SectionKind.bike => currentL10n.goVerbBike,
      SectionKind.car => currentL10n.goVerbCar,
      SectionKind.transfer => currentL10n.goVerbTransferWalk,
      _ => currentL10n.goVerbWalk,
    };

/// `à l'avant ou au milieu`: where to board along the train, from a section's `boardingPositions`
String boardingPositionNames(List<String> positions) => positions
    .map((position) => switch (position) {
          'front' => currentL10n.boardFront,
          'middle' => currentL10n.boardMiddle,
          'back' => currentL10n.boardBack,
          _ => position,
        })
    .join(' ${currentL10n.or} ');

/// `Montez à l'avant`, or `Montez n'importe où` when the whole train fits
String boardingLabel(List<String> positions) =>
    positions.length >= 3 ? currentL10n.boardAnywhere : currentL10n.boardAt(boardingPositionNames(positions));

/// `voie 2` for a train, `arrêt B` for a bus, mostly in the street, `quai B` otherwise (in English `stand`, `platform`); null when the real time doesn't say ("unknown" is no platform either)
String? platformLabel(LineSummary? line, String? platform) => platformLabelOf(line?.mode, platform);

/// [platformLabel] by the line's mode
String? platformLabelOf(TransportMode? mode, String? platform) {
  final value = platform?.trim();
  if (value == null || value.isEmpty || value.toLowerCase() == 'unknown') {
    return null;
  }
  return switch (mode) {
    TransportMode(isRail: true) => currentL10n.goPlatform(value),
    TransportMode(hasPlatforms: false) => currentL10n.goBusStand(value),
    _ => currentL10n.goQuay(value),
  };
}

/// [platformLabelOf] standing alone, at the end of a row: `Voie 2`, `Quai B`, `Arrêt B`
String? platformTitle(TransportMode? mode, String? platform) {
  final label = platformLabelOf(mode, platform);
  return label == null ? null : '${label[0].toUpperCase()}${label.substring(1)}';
}

/// `Direction Paris Saint-Lazare`, `Bus de remplacement · Direction Paris Saint-Lazare` for the buses replacing a line
String rideDirection(LineSummary? line, String? headsign) {
  final direction = currentL10n.direction(headsign ?? '');
  return line?.replacement ?? false ? '${currentL10n.replacementBus} · $direction' : direction;
}
