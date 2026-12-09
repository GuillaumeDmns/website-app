import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/go/go_glance.dart';
import 'package:website_app/features/go/go_live.dart';
import 'package:website_app/features/go/go_state.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/samples.dart';

void main() {
  setUp(() => useLocale(const Locale('fr')));

  final start = DateTime.utc(2026, 10, 10, 8, 0);
  DateTime at(int minutes) => start.add(Duration(minutes: minutes));

  // Walk to Châtelet, RER A at 8:06 to Gare de Lyon (boarding at the front), then bus 38
  final plan = journey([
    walk(at(0), 240),
    transit(at(6), 300, line: rerA, to: gareDeLyon, via: [nation]).copyWith(boardingPositions: ['front']),
    transit(at(13), 300, line: bus38, from: gareDeLyon, to: chatelet),
  ]);
  final tracker = GoTracker(plan);

  GoState state(GoProgress progress, {String? platform}) => GoState(
        tracker: tracker,
        request: const JourneyRequest(),
        progress: progress,
        startedAt: at(0),
        plannedArrival: plan.arrival,
        vehicle: departure(at(6)).copyWith(platform: platform),
        vehicleStep: 1,
      );

  test('walking: where to, the minutes left, the next ride after it', () {
    // 100 m left
    final walking = tracker.initial().copyWith(along: tracker.steps[0].line.length - 100);
    final glance = goGlance(state(walking), at(0));
    expect(glance.kicker, currentL10n.goKickerOnFoot);
    expect(glance.heroUnit, currentL10n.minutesUnit);
    expect(int.parse(glance.hero!), greaterThan(0));
    expect(glance.place, contains('RER A'));
    expect(glance.line, isNull);
    // 6 min to walk 100 m: all well
    expect(glance.tone, GoTone.ok);
  });

  test('walking too slowly to the train: needs attention', () {
    expect(goGlance(state(tracker.initial()), at(5)).tone, GoTone.warn);
  });

  test('waiting: the line, the minutes to the departure, the platform and where to board', () {
    final waiting = tracker.jumpTo(tracker.initial(), 1);
    final glance = goGlance(state(waiting, platform: '2'), at(2));
    expect(glance.line, rerA);
    expect(glance.action, currentL10n.goTake('RER A'));
    expect(glance.hero, '4');
    expect(glance.heroUnit, currentL10n.minutesUnit);
    expect(glance.kicker, 'Châtelet · Voie 2');
    expect(glance.place, contains(currentL10n.goBoard(currentL10n.boardFront)));
    expect(glance.tone, GoTone.ok);
    // Leaving now: act; "à quai" as the departure lists say it (F1)
    final now = goGlance(state(waiting), at(6));
    expect(now.hero, currentL10n.vehicleAtPlatform);
    expect(now.heroUnit, isNull);
    expect(now.tone, GoTone.urgent);
  });

  test('waiting, its time past and not gone yet: a figure, never a red header without one', () {
    final waiting = tracker.jumpTo(tracker.initial(), 1);
    final late = goGlance(state(waiting), at(8));
    expect(late.tone, GoTone.urgent);
    expect((late.hero, late.heroUnit), (currentL10n.vehicleAtPlatform, null));
    expect(goLiveUpdate(state(waiting), at(8)).chip, currentL10n.vehicleAtPlatform);
    // The real time says it is there
    final there = state(waiting).copyWith(vehicle: () => departure(at(6)).copyWith(atStop: true));
    expect(goGlance(there, at(8)).hero, currentL10n.vehicleAtPlatform);
  });

  test('taken back off a vehicle the clock had the user on: said for a while, with what GO aims at', () {
    final refused = departure(at(6));
    final waiting = tracker.jumpTo(tracker.initial(), 1).copyWith(refused: at(6), refusedVehicle: refused);
    final said = state(waiting).copyWith(
        tone: () => GoToneMemo(warning: GoWarning.notBoarded, step: 1, phase: GoPhase.waiting, since: at(7), seen: at(7)));
    final glance = goGlance(said, at(7));
    expect(glance.action, currentL10n.goStillAt('Châtelet'));
    expect(glance.place, currentL10n.goNotLeftYet('RER A', formatClock(at(6))));
    expect(glance.tone, GoTone.warn);
    // Another one aimed at meanwhile: that one said
    final other = said.copyWith(vehicle: () => departure(at(12)));
    expect(goGlance(other, at(7)).place, currentL10n.goNextOneAt('RER A', formatClock(at(12))));
    // Then the usual moment
    expect(goGlance(said, at(7).add(goToneHold)).action, currentL10n.goTake('RER A'));
  });

  test('a warning holds: a new one replaces it after a while, at once when weightier, it stays past the last time it applied', () {
    GoToneMemo? memo;
    GoToneMemo? next(GoWarning? raw, DateTime now) =>
        memo = nextToneMemo(memo, raw, step: 0, phase: GoPhase.moving, now: now);
    final t0 = at(1);
    expect(next(GoWarning.hurry, t0)?.warning, GoWarning.hurry);
    // Gone a moment: still said
    expect(next(null, t0.add(const Duration(seconds: 5)))?.warning, GoWarning.hurry);
    // Weightier: at once
    expect(next(GoWarning.late, t0.add(const Duration(seconds: 6)))?.warning, GoWarning.late);
    // Lighter: only once the late one was said its while
    expect(next(GoWarning.hurry, t0.add(const Duration(seconds: 10)))?.warning, GoWarning.late);
    expect(next(GoWarning.hurry, t0.add(const Duration(seconds: 27)))?.warning, GoWarning.hurry);
    // Nothing applies any more: kept 20 s past the last time it did
    expect(next(null, t0.add(const Duration(seconds: 40))), isNotNull);
    expect(next(null, t0.add(const Duration(seconds: 48))), isNull);
    // Another step: forgotten
    memo = GoToneMemo(warning: GoWarning.late, step: 0, phase: GoPhase.moving, since: t0, seen: t0);
    expect(nextToneMemo(memo, null, step: 1, phase: GoPhase.waiting, now: t0), isNull);
  });

  test('on board: the minutes before getting off with their verb, the stops left under, then get off in red', () {
    final onBoard = tracker.jumpTo(tracker.initial(), 1).copyWith(phase: GoPhase.onBoard);
    final glance = goGlance(state(onBoard), at(7));
    expect(glance.action, currentL10n.goGetOffAtStop('Gare de Lyon'));
    // A time before the action, as every figure (G6): not a count of stops
    expect((glance.hero, glance.heroUnit, glance.heroLabel), ('4', currentL10n.minutesUnit, currentL10n.goFigureArrives));
    expect(glance.place, startsWith('${currentL10n.stopsCount(2)} · ${currentL10n.goNextStopShort('Nation')}'));
    expect(glance.tone, GoTone.ok);

    // The last stretch counts the minutes, red once the stop is close
    final last = goGlance(state(onBoard.copyWith(stopIndex: 1)), at(7));
    expect(last.action, currentL10n.goGetOffNext);
    expect((last.hero, last.heroUnit), ('4', currentL10n.minutesUnit));
    expect(last.tone, GoTone.ok);
    final close = goGlance(state(onBoard.copyWith(stopIndex: 1)), at(9));
    expect((close.hero, close.heroUnit), ('2', currentL10n.minutesUnit));
    expect(close.tone, GoTone.urgent);
    expect(goGlance(state(onBoard.copyWith(stopIndex: 1)), at(11)).hero, currentL10n.now);
  });

  test('a missed vehicle needs attention', () {
    final missed = tracker.jumpTo(tracker.initial(), 1).copyWith(issue: () => GoIssue.missed);
    expect(goGlance(state(missed), at(8)).tone, GoTone.warn);
  });

  test('the notification says the same moment as the banner', () {
    final waiting = tracker.jumpTo(tracker.initial(), 1);
    final glance = goGlance(state(waiting, platform: '2'), at(2));
    final update = goLiveUpdate(state(waiting, platform: '2'), at(2));
    expect(update.title, glance.action);
    expect(update.chip, glance.heroText);
    // The figure with what it counts, then where (design 3A, G6)
    expect(update.status, '${currentL10n.goFigureLeaves} ${glance.heroText} · ${glance.place}');
    // Waiting for the RER: its badge
    expect(update.line?.name, 'A');
  });

  test('only what must be done at once rings in a notification of its own', () {
    GoAlert alert(String id, {bool urgent = false}) => GoAlert(id: id, title: id, urgent: urgent);
    expect(goAlertRings(alert('alight-2', urgent: true)), isTrue);
    expect(goAlertRings(alert('missed-1')), isTrue);
    expect(goAlertRings(alert('cancel-1', urgent: true)), isTrue);
    // A platform changed, not a platform announced
    expect(goAlertRings(alert('platform-1-5', urgent: true)), isTrue);
    expect(goAlertRings(alert('platform-1-5')), isFalse);
    // The rest stays in the app
    for (final quiet in ['prepare-2', 'soon-1', 'delay-1', 'hurry-0', 'offroute-0', 'arrived']) {
      expect(goAlertRings(alert(quiet)), isFalse, reason: quiet);
    }
  });

  test('walking too slowly: hurry is the instruction, the figure when the train leaves, how far under it', () {
    final glance = goGlance(state(tracker.initial()), at(4));
    expect(glance.action, anyOf(currentL10n.goMarginHurry, currentL10n.goMarginLate));
    expect(glance.icon, Icons.directions_run);
    // A time before the action (G6): the 8:06 in 2 min
    expect((glance.hero, glance.heroUnit, glance.heroLabel), ('2', currentL10n.minutesUnit, currentL10n.goFigureLeaves));
    expect(glance.place, startsWith('RER A · '));
    expect(glance.place, matches(RegExp(r'\d m\b')));
    expect(glance.tone, GoTone.warn);
  });

  test('the notification titles a walk as its card does, the next turn under it; nothing "0 min" once arrived', () {
    final walking = state(tracker.initial().copyWith(along: tracker.steps[0].line.length - 100));
    final update = goLiveUpdate(walking, at(0));
    expect(update.title, goGlance(walking, at(0), turns: false).action);
    final arrived = state(tracker.initial().copyWith(phase: GoPhase.arrived, step: 3));
    expect(goLiveUpdate(arrived, at(20)).chip, isEmpty);
    expect(goLiveUpdate(arrived, at(20)).status, isNot(contains('0 min')));
  });

  test('a warning holds 20 s: no flicker back to the walk, the weightier one kept', () {
    // 100 m left at 8:00, plenty of time by itself, but "Vous allez le rater" was said a moment ago
    final walking = state(tracker.initial().copyWith(along: tracker.steps[0].line.length - 100));
    expect(goGlance(walking, at(0)).tone, GoTone.ok);
    GoState held(GoWarning warning, DateTime seen) =>
        walking.copyWith(tone: () => GoToneMemo(warning: warning, step: 0, phase: GoPhase.moving, since: seen, seen: seen));
    final late = goGlance(held(GoWarning.late, at(0).subtract(const Duration(seconds: 10))), at(0));
    expect(late.action, currentL10n.goMarginLate);
    expect(late.tone, GoTone.warn);
    expect(goGlance(held(GoWarning.late, at(0).subtract(goToneHold)), at(0)).tone, GoTone.ok);
    // Too slow by itself at 8:05 ("Pressez le pas" or worse), "Vous allez le rater" a moment ago: the latter
    expect(goGlance(held(GoWarning.late, at(5)), at(5)).action, currentL10n.goMarginLate);
  });

  test('off the way: said first, no recalculation coming on its own', () {
    final off = tracker.initial().copyWith(issue: () => GoIssue.offRoute);
    final glance = goGlance(state(off), at(1));
    expect(glance.action, currentL10n.goOffRoute);
    expect(glance.place, isNull);
    expect(glance.tone, GoTone.warn);
    expect(goGlance(state(off).copyWith(recalculating: true), at(1)).place, currentL10n.recalculate);
  });

  test('a missed train replaced by the next one: said, what GO aims at and how much later, no question', () {
    final waiting = tracker.jumpTo(tracker.initial(), 1);
    final glance = goGlance(
        state(waiting).copyWith(retained: () => (step: 1, later: const Duration(minutes: 8), cancelled: false)), at(2));
    expect(glance.action, currentL10n.goMissedShort('RER A'));
    // The figure is the next one's minutes, its arrival said in words (no lone "+8")
    expect((glance.hero, glance.heroUnit), ('4', currentL10n.minutesUnit));
    expect(glance.place, '${currentL10n.goNextOneAt('RER A', formatClock(at(6)))} · ${currentL10n.goArrivalLater(8)}');
    expect(glance.tone, GoTone.warn);
  });

  test('started away from the journey: said, how far, what GO aims at there', () {
    final away = state(tracker.initial().copyWith(away: true)).copyWith(position: const LatLng(48.8800, 2.3470));
    final glance = goGlance(away, at(0));
    expect(glance.action, currentL10n.goNotAtStart);
    expect(glance.heroUnit, 'km');
    expect(glance.place, contains(currentL10n.goLineAt('RER A', formatClock(at(6)))));
    expect(glance.tone, GoTone.warn);
  });

  test('a platform change: the new platform is the instruction, the old one recalled', () {
    final key = goVehicleKey(departure(at(6)));
    final waiting = tracker.jumpTo(tracker.initial(), 1).copyWith(fired: {'platform-1-$key-3'});
    final glance = goGlance(state(waiting, platform: '5'), at(2));
    expect(glance.kicker, currentL10n.goPlatformChangedKicker);
    expect(glance.action, currentL10n.goGoToPlatform('voie 5'));
    expect(glance.place, contains(currentL10n.goPlatformInsteadOf('voie 5', 'voie 3')));
    // Announced once, without a change: the usual moment
    final announced = tracker.jumpTo(tracker.initial(), 1).copyWith(fired: {'platform-1-$key-5'});
    expect(goGlance(state(announced, platform: '5'), at(2)).action, currentL10n.goTake('RER A'));
    // Another train's platform: no change of this one's
    final another = tracker.jumpTo(tracker.initial(), 1).copyWith(fired: {'platform-1-135000-3'});
    expect(goGlance(state(another, platform: '5'), at(2)).action, currentL10n.goTake('RER A'));
  });

  test('another train aimed at on its own: named, "instead", its platform, its direction when it is another one', () {
    final waiting = tracker.jumpTo(tracker.initial(), 1);
    GoState switched({String? headsign, Departure? vehicle}) => state(waiting).copyWith(
          vehicle: () => vehicle ?? departure(at(6)).copyWith(mission: 'PEBU', platform: 'C'),
          switched: () => (step: 1, headsign: headsign ?? plan.sections[1].headsign),
          tone: () => GoToneMemo(warning: GoWarning.switched, step: 1, phase: GoPhase.waiting, since: at(2), seen: at(2)));
    final glance = goGlance(switched(), at(2));
    expect(glance.action, currentL10n.goTakeInstead('PEBU'));
    expect((glance.hero, glance.heroUnit), ('4', currentL10n.minutesUnit));
    expect(glance.place, 'Voie C');
    expect(glance.tone, GoTone.warn);
    // At the platform: the figure says it, not the place again
    final there = goGlance(switched(vehicle: departure(at(6)).copyWith(mission: 'PEBU', platform: 'C', atStop: true)), at(2));
    expect(there.hero, currentL10n.vehicleAtPlatform);
    expect(there.place, isEmpty);
    // Another direction than before: said
    expect(goGlance(switched(headsign: 'Cergy le Haut'), at(2)).place, contains(currentL10n.towards(plan.sections[1].headsign ?? '')));
    // Without a mission: the line and its time
    expect(goGlance(switched(vehicle: departure(at(6))), at(2)).action, currentL10n.goTakeInstead(currentL10n.goLineAt('RER A', formatClock(at(6)))));
    // Said its while, then the usual moment
    expect(goGlance(switched(), at(2).add(goToneHold)).action, currentL10n.goTake('RER A'));
  });

  test('two names of the same terminus are the same destination', () {
    expect(sameDestination('La Défense (Grande Arche)', 'La Défense'), isTrue);
    expect(sameDestination('Cergy le Haut', 'Saint-Nom-la-Bretèche - Forêt de Marly'), isFalse);
  });
}
