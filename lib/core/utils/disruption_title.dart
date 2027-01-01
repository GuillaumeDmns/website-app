import '../api/models.dart';

/// IDFM's titles start by naming their line: `Ligne L : travaux entre…`, `RER A : trafic interrompu`, `Bus 340 : …`
final _named = RegExp(
  r'^\s*(?:métro|metro|rer|ligne|train|transilien|ter|tramway|tram|bus|noctilien|câble|cable|funiculaire)\s+([^\s:]+)\s*:\s*(?=\S)',
  caseSensitive: false,
);

/// [title] shown beside the badge of [line], without the name it starts with: said twice, and on the one line of a row
/// what happens was cut (`Ligne L : travaux entre Paris Saint-Laza…`). As is when it names another line, or several.
String titleBeside(LineSummary line, String title) {
  final match = _named.firstMatch(title);
  if (match == null || match[1]!.toLowerCase() != line.name?.toLowerCase()) {
    return title;
  }
  final rest = title.substring(match.end);
  return rest[0].toUpperCase() + rest.substring(1);
}

/// [titleBeside] under the line's [state] ("Travaux", "Trafic perturbé"); null when it says nothing more
/// (`RER A : travaux` under "Travaux")
String? titleUnder(LineSummary line, String title, String state) {
  final beside = titleBeside(line, title);
  return beside.trim().toLowerCase() == state.toLowerCase() ? null : beside;
}
