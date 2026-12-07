import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../api/models.dart';

/// The one split of the transport modes the app shows, on the map as in the journeys (`Éviter`, the options): metro,
/// trains (RER, Transilien, TER), trams, buses (and Noctiliens), and Vélib on the map
enum ModeKind {
  metro,
  train,
  tram,
  bus,
  bikes;

  /// The kinds of public transport, without Vélib: those a journey may avoid
  static const transit = [metro, train, tram, bus];

  String get label => switch (this) {
    metro => currentL10n.modeMetro,
    train => currentL10n.filterTrain,
    tram => currentL10n.filterTram,
    bus => currentL10n.filterBus,
    bikes => 'Vélib',
  };

  /// Its name within a sentence: `Tram et bus masqués` (the names of the trains and of Vélib as they are)
  String get inSentence => switch (this) {
    metro => currentL10n.mapKindMetroInSentence,
    tram => currentL10n.mapKindTramInSentence,
    bus => currentL10n.mapKindBusInSentence,
    train || bikes => label,
  };

  /// Its pictogram: a stop by its heaviest kind ([ModeKind.heaviest]) in the search, as on the map
  IconData get icon => switch (this) {
    metro => Icons.subway,
    train => Icons.train,
    tram => Icons.tram,
    bus => Icons.directions_bus,
    bikes => Icons.pedal_bike,
  };

  /// The heaviest kind of [lines] (trains, then the metro, the tram, the bus): what a stop is first; null without lines
  static ModeKind? heaviest(Iterable<LineSummary> lines) {
    final kinds = {for (final line in lines) of(line.mode)};
    return const [train, metro, tram, bus].where(kinds.contains).firstOrNull;
  }

  /// The modes of its lines (none for Vélib)
  Set<TransportMode> get modes => switch (this) {
    metro => const {TransportMode.metro},
    train => const {TransportMode.rer, TransportMode.transilien, TransportMode.ter},
    tram => const {TransportMode.tram},
    bus => const {TransportMode.bus, TransportMode.noctilien},
    bikes => const {},
  };

  static ModeKind of(TransportMode mode) => switch (mode) {
    TransportMode.metro => metro,
    TransportMode.rer || TransportMode.transilien || TransportMode.ter => train,
    TransportMode.tram => tram,
    TransportMode.bus || TransportMode.noctilien => bus,
  };
}
