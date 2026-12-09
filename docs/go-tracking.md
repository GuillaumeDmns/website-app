# How GO follows a journey

GO follows a journey option step by step (walks, waits, rides) from three sources: the device's **position fixes**,
the **clock** (the journey's times, shifted by the delays measured), and the **real-time departures** of the rides.
This document explains how they are combined, case by case, with every threshold the code uses. Keep it in sync with
the code: each section names the functions it describes.

Guiding principles:

1. **A precise GPS fix outranks everything.** Above ground, the GPS knows where the user is; the clock only guesses.
2. **Being somewhere is not moving.** Someone standing still on a platform (or seated in a train waiting there) is
   waiting, whatever their distance to the stop's point. Only movement along the line says a vehicle left.
3. **The clock fills the gaps, and only them.** Underground, indoors or with the location off, the clock leads, but it
   starts from the last thing the GPS measured, never goes further than a vehicle can, and can be corrected afterwards.
4. **What was guessed can be undone; what was seen cannot.** A step reached by the clock can be moved back by a precise
   fix; a step seen by the GPS or said by the user is never moved back by the clock.
5. **Never ask, never show a doubt.** The vehicle the user is on is worked out silently; the journey just follows it.
6. **Nothing the departures can't explain.** The user is on board a ride only once one of its departures left since
   they were last seen off it (on the platform, or on the way to it); waits only for a departure that hasn't left; and
   a departure gone while they are seen at the stop is missed. Every sign of boarding (moving along the line, seen far
   down it, the clock) is checked against the departures, and dated by the one that fits. Real-time facts last as long
   as the API still gives them: a departure gone from the list has left.
7. **Never promise a train the user would just miss.** From where the user is, at the walking speed set in the app,
   GO works out when they get onto the platform (the walk to the station's entrance, then Navitia's access to the
   platform). A departure can be caught when it leaves at least 45 s after that; of those, GO aims at the one
   arriving first (the next connection as early as can be), until the user is on board. Better the next train than
   one missed by a few seconds; once on the platform, the one there is tried.
8. **A fix says what its accuracy can't explain.** Not precise or rough, but how far from it the user can be: a position
   within 80 m running 200 m before a station then 170 m beyond it at 18 m/s saw a train not stopping there; one 94 m
   from the platform give or take 64, minutes after the train aimed at left, saw the user still there. A rough fix
   explaining both ways says nothing, and nothing changes: GO goes on with what was planned (the train aimed at, the
   clock) until a fix settles it. A position given again (stuck at a station the metro left) is no new fix.

Code map:

| File | Role |
|---|---|
| `lib/features/go/go_tracker.dart` | `GoTracker`: pure state machine, `update(progress, input)` → new progress and alerts |
| `lib/features/go/go_vehicle_match.dart` | `VehicleMatch`: which departure the user is on, by scores |
| `lib/features/go/go_controller.dart` | `GoController`: feeds fixes, clock and departures, follows the vehicle matched, location on/off |
| `lib/features/go/go_trace.dart` | `GoTrace`: session traces (dev and beta builds) |
| `lib/core/location/position_feed.dart` | `PositionFeed`: the device's fixes and location service status |
| `test/support/go_replay.dart` | `replayGoTrace`: plays an exported trace again in a test |

---

## 1. The model

### Steps and phases

`GoTracker.steps` are the journey's sections except waits: **moves** (walk, bike, transfer…) and **rides** (transit).
`GoProgress` says where the user is:

| Field | Meaning |
|---|---|
| `step`, `phase` | current step; `moving` (a move), `waiting` (at a ride's stop), `onBoard`, `arrived` |
| `along` | meters done along the step's path (what the map fades) |
| `stopIndex` | on board: last stop the vehicle has left (0 = boarding stop) |
| `stopFloor` | on board: last stop the **GPS** saw left; the clock never goes below it |
| `shift` | how late the user is on the schedule from the current ride on (delay measured); GO's own: it moves the clock, the dot and the alerts, never a time shown (the ride card, the header's arrival, the notification and the connections show the API's times of the vehicle followed; its time past and the user not there yet, "À l'approche") |
| `preciseAlong`, `preciseAt` | last precise fix on the ride (waiting: where the user stands/sits on the platform) |
| `departedAt` | when the vehicle taken left the boarding stop |
| `byClock` | the current step/phase was reached by the clock or an assumption, not seen |
| `hintStop`, `pendingHintStop` | underground: last station taken from a rough position, and one waiting for confirmation |
| `issue` | `offRoute`, `missed`, `cancelled` |
| `joined` | on a move: the user was seen on its path (within 80 m) |

### Fixes: four kinds (and principle 8)

Every fix from the device goes through `GoController._onFix`, then `GoTracker.update`.

| Kind | Rule | What it may say |
|---|---|---|
| **Precise (P)** | accuracy ≤ 30 m and fresh (position first given ≤ 30 s ago) | anything: where the user is, still or moving |
| **Rough (R)** | 30 m < accuracy ≤ 100 m, fresh | a move's progress; on board, only to hold back the clock's "get off" |
| **Hint** | not precise, accuracy ≤ 300 m, fresh, within accuracy + 150 m of a station of the ride | underground: "about at that station now" |
| **Stale** | position given again (see below), or older than 30 s | nothing |

"First given" is `positionSince`: the system often hands the **same position again with a new timestamp** (the last
one before going underground). Such a fix keeps the time it was first given, so it turns stale after 30 s. Waiting and
on board, a rough fix within the accuracies of the previous rough one counts as the same position too (a cell tower, a
GPS stuck at a station while the metro goes five stations further).

No usable fix for 60 s (`_noFixDelay`) → **the schedule leads** (`followsSchedule`, "Pas de GPS" in the card).

How often fixes are asked (`goLocationNeed`): every 1 s on foot/by bike on screen, 2 s off screen, 5 s waiting, 3 s on
board, none once arrived.

### Speed

`sureSpeed(fix)` = reported speed minus its accuracy (a phone lying indoors reports 2.5 ± 2.1 m/s: that is 0.4 m/s
sure). **Moving** in a vehicle = sure speed ≥ 4 m/s (`_movingSpeed`).

---

## 2. Moves (walking, cycling)

`GoTracker._move`, each fix:

- **Progress**: the fix projected on the path from `along − 30 m` on; `along` never goes back. Only a fix on the path
  moves it: within 80 m of it plus its accuracy (`onWalkMeters`), at a walking pace (under 4 m/s on foot): the user
  taking another street is no progress along it (6 December, a fix 234 m off the path, its closest point the path's
  end, ended the walk 260 m from Bécon), nor are the fixes of the train they are still on passing by it (8 December, at
  13 m/s into Bécon, 73 m from the walk home).
- **Joined**: a fix within 80 m of the path.
- **Off the way**: `distance − accuracy > 150 m` for 1 min → `offRoute` (alert `offroute-<step>`), said with
  "Recalculer" / "Ignorer": the journey is only ever recalculated on the user's tap (`GoController.recalculate`), never on
  its own (a train's wrong position once had GO swap the plan for a metro the user never meant to take; the one
  exception, walking away from a stop by precise fixes, is in §3, "Missed again and again"). On foot, the
  tap makes the walk again only, from where the user is to the same end (`/api/v2/journeys/walk`, Navitia's walking path
  alone), the rest of the journey kept: the rides after it keep their departure while it can be caught, else take the
  first one after the new walk (`retimeJourney` from the next section; traced as `walk`); without a walking path, or on
  board, a new journey to the destination. Not before the path was joined while
  within 400 m of where it starts (out of a train, the platform is hundreds of meters from where the walk is drawn from).
  Back within 80 m clears it.
- **Out of a ride**, the path not joined yet (`goInStation`: on the platform, in the station's corridors, its rough
  positions jumping): the meters left are along the path only, no straight line from a position 300 m off; no turn is
  said yet (the way out is the exit card's), and the walk card counts from the way out (G7).
- **Done**: within 40 m of the path's end (or of the step's end point); before a ride, also **in its station come into
  another way** (`_inStation`): nearer the stop's point than the path's end is (the entrance Navitia's path leads to), on
  the ride's platform zone (§3). Saint-Lazare, 30 November: the path ends at the rue Intérieure, 177 m from the stop,
  while the user walks in through the hall. Ended elsewhere than at the path's end, only the share of Navitia's access
  left from there counts (`GoProgress.accessLeft`, `accessShare`: by how close to the stop, as close as the entrance
  being all of it). The journey's **last** move ends only right by
  the destination (`_atDestination`): a fix ≤ 25 m accurate within 25 m of it or of the walk's end; or within 60 m once
  the arrival time is 2 min past (big places, indoors).
- **Already riding the next vehicle**: if the next step is a ride and the fix is seen riding it (`_riding`, see §3; "far"
  only when off the walk, > 60 m from it), the move is done.
- **Hurry**: the next ride leaves before the user can walk the rest at 1.2 m/s plus a minute → alert `hurry-<step>`.
  GO's header says it ("Pressez le pas", "Vous allez le rater") at least 20 s and 20 s past the last moment it applied,
  the weightier of the two (`GoState.tone`, `nextToneMemo`, `goToneHold`): no flicker with the next turn, which is said
  under it when within 50 m.
- **No fix for 60 s**: done at the step's arrival time + `shift`; the next step is then `byClock`.

---

## 3. Waiting and boarding

### The platform zone

`GoStep.platformZone` is a stretch of the ride's line around the boarding stop:

```
        stop's point
            |
  ----[-150 m]=====+==========================[+L]------------>  direction of the ride
        from                                    to
```

| Mode | L (vehicle length) |
|---|---|
| RER, Transilien, TER | 450 m (a double train; a terminus' point is at the head of its platform) |
| Metro | 150 m |
| Tram | 80 m |
| Bus and others | 40 m |

A fix is **in the zone** when its projection on the line is between `from` and `to` and within 100 m + accuracy of it.

### Boarding (`GoTracker._wait`)

GO works out two things apart, on its own (never asked to the user): **did the user leave?** (the signs below) and
**on which departure?** (principle 6).

**The window.** `GoProgress.offAt` = when a precise fix last saw the user off a vehicle: on the way to the stop (the
walk, the transfer) or waiting at it (kept from one step to the next). A departure seen at the stop
(`GoInput.departures`: `GoController._seen`, departed ones kept with their last times, also when the journey moves to
another departure of the same ride, `_seenRide`: 6 December at La Défense, the metro 1 of 16:22 dropped from the list
half a minute before its time, the next one aimed at, was forgotten, and the user on board it never seen so) can be the
one taken only if it
left after `offAt − 60 s` (the real time is a little off; 3 min for a departure only scheduled, often late) and by now
(a minute's leeway: the user moving along the line as its time comes). `atStop` says nothing here (the API says it for
a minute and more after the train left). IDFM's new real time (December 2026) says it more plainly: a departure's
`status` `arrived` (at the stop) and `departed` (gone, still sent a minute by the backend); a departure left no earlier
than it was last said `arrived` and no later than it was first said `departed` (`_Candidate.leftAround`), and one said
`departed` while the user was still on the platform is not theirs. The backend also gives when each one really left
(`/lines/{id}/departed`, `ActualDepartureTime` of the calls already made, from its network snapshot, a minute or two
after it left): asked with the departures and on GO's beat, every 30 s at most, while they are weighed
(`GoController._askMeasured`), found by train number, else scheduled time (`VehicleMatch.measured`). The last ones measured are kept and given at once to a match started again for the ride (the user taken back off a vehicle), not 30 s later. Got off a ride by the clock only, its match is kept while the GPS may put the user back on board (`_backOnBoard`), never started again from nothing. A measured time is
when it left, full stop: once the user left, the departures are weighed again by it, one now known to have left with the
user becomes a candidate, where each should be on the way is shifted by it (`_expectedAlong`), and one measured leaving
over a minute before a fix still sees the user on the platform is not theirs. Traced as `departed` events, replayed. One measured
leaving after a fix already saw the user away from the stop is not theirs either (no leeway: a measure). A departure
followed because of its measured time is followed on it, its stops shifted as much (`_Candidate.asLeft`): on a late
train's stale time the user would seem behind it and be taken back off it. Seen on board by a rough fix only, the user
left when that fix says (`_leftAt`, never before last seen off it), not at the time of the departure then taken to be
the one (its time may be a late train's stale one): `departedAt` stays independent of that pick, `shift` follows it. Without the departures known, nothing rules a
boarding out.

| Sign the user left | When it counts |
|---|---|
| Moving ≥ 4 m/s along the line (within 60 m, > 80 m along), by a fix whose position is sure (precise) | a departure in the window |
| Seen down the line, beyond `max(400 m, zone end + 200 m)` and > 150 m from the stop's point, within 100 m of the line (back from a tunnel, held at a signal) | a departure in the window |
| No fix, or only rough ones, since a precise one (underground) | the departure aimed at left 60 s ago |
| A precise fix elsewhere, neither at the stop nor on the way, after the departure aimed at | none: not on it (a later one may still be taken) |

With a sign and a departure in the window: **on board** (`GoTracker._departureTaken`), on the one aimed at when it is
in the window, else the one leaving closest to when the user was seen to leave (`_leftAt`: `now − (along − seat) /
speed` near the stop, else the ride's times); `VehicleMatch` then works out which one it was (§4). Left at that
departure's time, unless the user was seen leaving within 500 m of the stop more than a minute off it (a train late
beyond what its real time said: the measure is the better one), and never before `offAt` (seen on board only far down
the line, the schedule's time made the late direct of 9:16 at Bécon the stopping train of 9:14, gone while the user
still stood there). A sign without any departure in the window is noise: the user still waits (the network's positions
jump at 7 m/s on a metro platform: a rough fix's speed is never a sign). The same holds for a walk ending on board the
next ride (`_move`).

**Missed or let go.** The departure aimed at left (gone from the departures, said `departed`, or 90 s past with no
`atStop`; 3 min if only scheduled) while a precise fix sees the user still (< 2 m/s) in the zone or within 150 m of the stop:
- **missed** when the user got onto the platform after it left (`GoTracker.onPlatformAt`: the walk ended at
  `GoProgress.stepSince`, plus Navitia's access; unknown, as after a restart, counts as late): `missed-<step>`, the next
  departure kept (`_replaceMissed`, `replacementRide`), shown as retained in the departures card, which offers another
  one or a recalculation;
- **let go** when they were on the platform before it left (another train arriving first may have been aimed at, the
  user staying in the one they sat in): no alert; 90 s after it left (`GoController._letGo`, the time to see them on
  board), once seen still there since (a precise fix on the platform after it, or rough ones it can't explain:
  `GoProgress.stillSince`; unsure, nothing changes: the real time may drop a train from its list for a minute), the
  next one is simply aimed at.

**Missed again and again (G4 of the UX audit; Q5: GO decides, never asks).** The first vehicle missed at a stop is said
(`missed-<step>`, "L manqué · Prochain départ : L de 19:05 · arrivée 12 min plus tard"); missed again there, the next
one is aimed at without a new word (`GoController._missedSteps`, the alert given once per stop: `GoTracker.chosen`
keeps it). Then:
- **Walking away from the stop**: after a departure the user let go or missed, precise fixes only (30 m, new ones, not
  the same position given again) more than 300 m from the stop, their accuracy taken off, out of the platform zone,
  for a minute, farther and farther, on foot (2.5 m/s at most, by the fix's sure speed and between fixes: a vehicle GO
  didn't see them board is no walking away): the journey is made again from where they are, without a tap
  (`GoController._walkedAway`, `recalculate(fromStop: true)`; said 20 s, "Itinéraire recalculé depuis votre position").
  One precise fix back near the stop and nothing happens; rough positions (the network's), however far, never do it.
  The only recalculation GO makes on its own.
- **No boarding for too long**: 30 min past the departure first aimed at for the ride waited for (at its stop, or
  away from the start, below), GO ends (`GoController._givesUp`), and says so: a notification ("GO arrêté · Aucun
  départ du L pris depuis 30 min") and GO's page (`goEndedProvider`). The 28 November trace (a replacement bus waited
  for 12 km away, an hour of "manqué") ends at 19:05.

**Started away from the journey (G8).** The first usable fix of a session just started (not taken up again, not
recalculated from where the user is), more than 300 m from where the journey starts, its accuracy taken off
(`GoTracker.started`, `GoProgress.away`): GO's header says "Vous n'êtes pas au départ", how far, where, and the
departure aimed at there. Meanwhile nothing is missed, nobody is put on a vehicle by the clock, the platform zone
doesn't count (350 m from Bécon's stop, at home by the tracks, was "on the platform": GO went from the 19:11 to the
18:56 leaving in a minute), a fix nowhere on the journey is no "off the way", and the departure aimed at counts the walk
there (`readyAtRide`: the straight way a third longer, at the walking speed set in the app). No longer away once a fix
is within 150 m of where the step in progress starts (its accuracy added, 30 m at most), or on the first move's path.

**Not there yet by the clock**: a fresh fix, however rough, on the ride's line give or take its accuracy (off it by less than its accuracy + 200 m) and more than its accuracy + 500 m before where the user gets off keeps the clock from having them get off (`_roughlyBehind`; 30 November: 273 m off the line at 200 m accuracy, 2.2 km before Bécon).

**Rough fixes at the stop** (principle 8; `GoTracker._stillThere`): a fresh fix, however rough, the vehicle aimed at
can't be at give or take its accuracy (by its real time a minute early and a slow start, 0.3 m/s², `_leastRun`, never
further than its schedule nor than out of the stop, `max(400 m, platform zone + 200 m)`: beyond it a train held at
signals may be anywhere, and someone there isn't waiting at the stop; or the fix off the line) says the user is still
there (`GoProgress.stillSince`). Boarded by the clock, two such fixes 30 s
apart take them back off it (`_ride`: principle 4, a guess undone), and the clock never puts them on that vehicle again
(`GoProgress.refused`, `refusedVehicle`, whatever its real time says since): only a sign of leaving does (Saint-Lazare,
Nov 30: the 18:20 said gone at 18:20, then 18:23, leaving at 18:26 with the user). Never silently: the step back is
said (alert `notboarded-<step>-<time>`, GO's header "Toujours à Gare Saint-Lazare" over "Le Transilien L de 18:20 n'est
pas encore parti", or the next departure aimed at, held 20 s: `GoWarning.notBoarded`). The vehicle followed on board
(`VehicleMatch.followedDeparture`, the tracker being given the next ride's departures then) is `refusedVehicle`: the
user may well be seated in it at the platform, so it stays the one aimed at while it hasn't been said `departed`, up to
5 min past its last time (`GoController._refusedHold`), whatever the list's silence (the 18:20 dropped at 18:24, listed
again at 18:25): no other train on another platform ("Allez voie 4") meanwhile. Waiting, two such fixes count as a
precise one still at the stop: missed or let go.

`shift` = departure taken − planned (clamped to −30 min … +60 min).

Also while waiting: `delay-<step>` when the vehicle is ≥ 3 min late, `soon-<step>` within 2 min, `cancel-<step>`,
platform announcements and changes for trains (`platform-<step>-<platform>`).

**The departure aimed at** (`GoController._retarget`, `targetRide`, `readyAtRide`) is reworked until the user is on
board, after every progress and every departures refresh, for every ride ahead (principle 7):

- **When the user gets onto the platform** (`readyAtRide`): walking, the meters left to the end of the walk's path (a
  station's entrance) at the walking speed set in the app (`WalkingSpeed.metersPerSecond`: 0.9, 1.12 or 1.5 m/s, the one
  Navitia planned the walk at; never a speed measured, which a user standing at their door brings down to nothing),
  plus Navitia's access from there to the platform (`accessSeconds`: the walk's steps after "Vous êtes arrivé",
  `Accédez à Gare Saint-Lazare via rue Intérieure`, 213 m, 226 s; 43 s at Bécon; none for a bus stop); the moves after
  it at their planned durations, a ride before it at its API arrival; waiting at the stop, the access left since the
  walk ended (`GoTracker.onPlatformAt`), then now. **Off the walk's path** (more than 80 m from what is left of it: the
  user's own way, another street, another entrance), the path from where it was left says nothing; the shorter of:
  - rejoining it (`GoTracker.walkLeft`): straight to a point of it still ahead, a third longer, then along it, plus the
    access;
  - going toward the stop (`ownWaySeconds`): straight, a third longer, until as close to the stop's point as the path's
    end is, then the share of the access left from there (all of it at the entrance, as once the walk ends there).

  Bécon, 7 and 8 December: the user on a street parallel to the path, its progress stuck where they left it, was seen
  8 minutes from a station they reached in 4, the estimate growing a second a second and the train aimed at swapping
  as it crossed the margin.
- **Caught**: leaving at least `catchMargin` (45 s, to be checked against more trips) after that; on the platform, not
  left yet (the one there is tried), and one the real time says is at the platform whatever its time (a late train's
  stale time: the one at the platform that serves the stop is proposed, Saint-Lazare, Nov 24). The departures card fades
  those that can't be caught (`catchableFrom`) and says of one listed before the one aimed at, caught but arriving
  after it, "arrive plus tard" (G5). Of those, the one arriving first (the earlier of two arriving together): a direct
  train is never swapped for a stopping one leaving first. An earlier one is aimed at again as soon as it can be.
- **Kept while possibly caught** (`keepMargin`): the one aimed at stays while it leaves at least 15 s after the user
  gets onto the platform; another one is aimed at only with the 45 s. The estimate wobbles by ±20 s with the GPS along
  the walk: Saint-Lazare, 8 December, the 18:59 aimed at, the 19:05 a second later (on the platform at 18:58:15, 45 s
  and a second), then the 18:59 again. The departures card doesn't fade it meanwhile (`catchableFrom`).
- **No back and forth**: a departure just left is not aimed at again for 30 s (`_backAfter`: at the limit, the GPS
  wandering would swap them every few seconds).
- **On the platform, the one aimed at that just left** may carry the user: it stays aimed at for 90 s (`_letGo`), until
  they are seen on board or it is missed or let go (above).
- **The user's own choice** in a card (`choose(byUser: true)`) is kept until it leaves, whatever arrives first and
  however tight ("Pressez le pas" says when it is); chosen while waiting, it is the one `VehicleMatch` aims at
  (`follow`).

It is chosen like a tap in the departures card (`choose`), and said when it is another train while the one aimed at
before is still to come (Q5 of the UX audit: what GO does, never a question nor a choice): GO's header (and the
notification) "Prenez plutôt le PEBU" (else "le Métro 3 de 18:57"), the figure its minutes (or "à quai"), its platform,
and its direction when it is another one ("Vers Cergy le Haut"; `sameDestination`: `La Défense (Grande Arche)` is `La
Défense`), held 20 s (`GoState.switched`, `GoWarning.switched`). Only for a train told apart by its mission or its
platform, or another direction: the next metro or bus is just the next one, not said. A departure let go (gone) is
followed by the next one without a word. "Changement de voie" is the same train's platform moved only: the platform
alerts are per train (`platform-<step>-<train>-<platform>`, `goVehicleKey`: its number, else its scheduled minute).
While a ride waits, the vehicle followed's API times are taken up as they move (`_followTimes`, ≥ 30 s): only API
times are shown for transport, GO's `shift` never rewrites them.

### Why this matters (the incident of November 2026)

Seated early in a late train at a terminus, 420 m down the platform: the old rule ("400 m along → on board whatever
the speed") boarded at once, dated the departure "now", guessed the train leaving on time then, and got the user off at
that train's arrival. Now: still in the zone → waiting; the train moves → on board at its real departure.

---

## 4. Which vehicle (`VehicleMatch`)

Created as soon as the user waits for a ride, fed with every departure seen at the stop (`GoController._seen`, the
departed ones kept with their last real time). After boarding, the ride's departures are followed **5 more minutes**
(`_watchBoarded`, same provider key: no extra request), so a late train's real time and `atStop` keep coming.

Never asks the user: the most likely departure is shown as if sure. No departure is privileged beyond the one the
journey aims at, which starts with **+1** (two trains 30 s apart with the same stops are told apart by nothing else).
A departure is known by what it is (`sameVehicleDeparture`): its train number, else its mission, else its scheduled
time, else a real time within 60 s; never by its stops.

Each departure is a candidate with a score starting at 0. Each thing seen lowers scores **once per event**, not per fix
(fixes a second apart say the same thing). **Strong** signs don't depend on how the vehicle runs; **weak** ones do (a
slowdown, a stop at a signal, a rough GPS):

| Evidence | Kind | When | Penalty |
|---|---|---|---|
| **Gone without the user** | strong | P, still, in the zone for ≥ 30 s at t: a departure that left before t − 60 s (and the real time didn't say it was still at the stop afterwards) | −8 |
| **Not yet left** | strong | a candidate leaving > 60 s after a fix saw the user away from the stop | −8 |
| **Time left, measured** | strong | the user seen leaving (not `byClock`): a candidate leaving > 90 s from that time | −8 |
| **Time left** | weak | at boarding (`departed`), the others, by their gap to the time left | −min(4, (gap / 30 s)² / 2) |
| **Not measured** | strong | a departure measured leaving (`VehicleMatch.measured`) 30 s or more after another one's time, that other one not measured: it had not left (the measures come from one snapshot of the network). Taken back once it is measured after all (a late train whose time was not updated) | −8 |
| **Where it should be** | weak | on board, a P fix, at most once a minute: expected position by its real departure and stop times vs the GPS | −min(4, (Δ / (500 m + 10 % of the way))² / 2); a sign only when the user is **ahead** of it (a slowing train is behind its times, never ahead); behind it, at most 4 points in all (`_maxBehindPenalty`: a train held up falls behind minute after minute). Expected from its stops' times, which already have its delay: shifted by how much later than their first one it left (`leftAround`), not than its scheduled time (a late train was expected twice its delay behind) |
| **Station stopped at** | weak | a station where the candidates' stops differ: still (< 1 m/s and < 1.5 m/s along) 15 s within 200 m of it | −3 for those not stopping there (a signal, maybe) |
| **Station run through** | strong | crossed never under 5 m/s, fixes ≤ 15 s apart | −8 for those stopping there |
| **Still at the stop** | strong | the real time says a candidate is at the stop while the user is already beyond the zone, 2 min or more after they left, or leaving over 30 s after them by its real time (`_leftBehind`: the API says the vehicle the user is on still at the stop a minute and more after it left; T6 at Mail de la Plaine, 4 December 2026, the tram of 18:26 ruled out as it left with the user) | −8 |

A weak sign counts from 1 point. Candidates at boarding: departures whose stops are known (≥ 2), else their arrival (a
metro's real time gives no stops: 6 December at Les Sablons, the 19:20 taken was never one, the journey kept on the
19:23 aimed at; without stops, no station tells it apart), not cancelled,
leaving between the last time the user was seen on the platform and the first time seen away, ±3 min (only around
the time assumed without the GPS). The departure aimed at (found by what it is, else the one leaving closest to the
ride's time, within 60 s) is followed at first; following none, one scoring ≥ −2. **Another one is followed** when it
scores **2 points** better and has fewer strong signs, or at least two weak signs fewer, than the one followed: a rough
GPS gives few signs and leaves the one aimed at, a slowing train never makes it another one. **Locked**: once one leads
every other by 8 points, each of them with a strong sign against it, it is the one until the alighting stop.
Switching retimes the journey on it (`_followRide`, `retimeJourney`: its stops, its arrival, the connections after
it) and keeps the progress (`onAnotherVehicle`); one measured leaving is followed on that time, its stops and its
arrival shifted as much (`_Candidate.asLeft`).

Every fix counts, weighed by its accuracy (principle 8): a station is surely approached by a fix whose position plus
its accuracy is before its zone, surely passed by one whose position less its accuracy is beyond it, about it
otherwise; the device's speed says whether the vehicle runs (rough fixes' too: the fused position's). Only fixes within
100 m place the user along the way (the next ones searched from there). Where a candidate should be is weighed against a
fix's position give or take its accuracy too.

---

## 5. On board (`GoTracker._ride`)

### With the GPS (above ground)

A **P fix within 100 m of the line**:

- `along` = its projection (searched from `preciseAlong − 100 m`), `preciseAlong`/`preciseAt` updated.
- **Stops**: the last stop left = the last one ≥ 30 m behind it; `stopFloor` raised to it. While a P fix came within
  the last **60 s**, only the GPS moves `stopIndex` (it may even move it back from where the clock had put it).
- **Get off**: within 40 m before the alighting stop, or within 60 m of the section's end.
- **Delay measured** (`_recalibrated`), from the second P fix on board on: moving → `shift` toward
  `time − scheduled time at that point`; standing → at least that (minus 20 s of dwell at a station), since it hasn't
  left. At most 30 s change per fix: a few fixes converge, one odd fix can't jump.

A **P fix more than 300 m + accuracy from the line for 1 min** → `offRoute` (wrong train or direction, off too early):
the ride card shows "Recalculer" / "Ignorer", recalculated only on the user's tap.

### Without it (underground, rough fixes, location off)

When no P fix came for 60 s:

- **Clock**: stop k is left at its time + `shift` + 20 s dwell; the arrival at its time + `shift`.
- **Reach**: never further than `preciseAlong + top speed × time since preciseAt` (40 m/s trains, 22 m/s metro,
  15 m/s others), so a train seen in a station at 8:02 can't be "5 stations further" at 8:03.
- **Floor**: never before `stopFloor` (a stop the GPS saw left).
- **Rough fix behind**: a fresh R fix on the line more than accuracy + 500 m before the alighting stop holds back the
  clock's "get off".
- **Hints** (`_hint`): a hint at station k at time t:
  - ignored if k is the boarding stop or not after the last hint taken (`hintStop`): each station once, never backward
    (a position the system keeps giving while the metro goes on);
  - ignored if k is more than 1 station ahead of where the clock is;
  - more than 2 stations **behind** the clock: kept pending; taken only if a second hint at a station further on
    confirms it (the vehicle really is that late), otherwise it was the GPS stuck behind;
  - taken: if t is within [clock's arrival at k − 60 s, + 20 s dwell + 60 s] nothing changes; otherwise `shift` is set
    so that the vehicle stands at k at t, halfway through its stop.

Example, metro 2 min late: a hint near S2 at 8:06:10 (planned 8:04) → `shift` ≈ +2 min → "get off" at 8:14, not 8:12.

### Alerts

- `prepare-<step>`: once the stop before the alighting one is left and the arrival is within 4 min (without the stops:
  2 min before it).
- `alight-<step>`: arrived (urgent, rings off screen).

### Back on board (`_backOnBoard`)

If the user was got off **by the clock** (`byClock`) and the next move's path isn't joined yet, a P fix within 50 m of
the ride's line puts them back on board when it is more than 500 m before the alighting stop, or moving ≥ 4 m/s more
than 40 m before it. `stopIndex` from the GPS, the `alight` alert re-armed. Back on board, each fresh fix, however
rough, still on the line well before the alighting stop (`_roughlyBehind`) holds the clock's "get off" back 60 s
(`GoProgress.behindAt`, `behindHold`): a train slower than its API times (the Saint-Lazare 18:20 of Nov 30, arriving at
Bécon 4 min after its time) is no longer got off and on again with every rough fix.

---

## 6. Location off, back on, and relocation

### Off

`PositionFeed.serviceEnabled` (Geolocator's service status) or a `LocationServiceDisabledException` on the fixes →
`GoState.locationOff`: the last fix is forgotten, the schedule leads (with the delay measured so far), and the card going
on shows "Localisation désactivée · suivi d'après l'horaire" with **Activer** (`fixLocationIssue`). The foreground
service and alerts go on.

### Back on (`_reacquired`)

The device's stream is opened again (`PositionFeed.reopen`: Android's stream ends with the location). Then:

- fixes older than the moment it came back, and the last position from before it went off, are ignored;
- a P fix is taken at once; rough ones need **two agreeing** (distinct, within their accuracies of each other);
- the fix taken is **placed anywhere on the journey** (`GoInput.relocate` → `_relocate`).

### Relocation (`_relocate`)

| Situation | Result |
|---|---|
| The fix is on the current step's path (≤ 100 m + accuracy) | nothing moves |
| On a later step's path (several steps ahead allowed) | that step; the one closest to where the clock is (`_clockStep`) when several qualify |
| On the step before, the current one reached `byClock` | back to it (the only way back) |
| Ride: still and within the zone + 200 m | waiting for it |
| Ride: moving or further | on board, stops from its position |
| Move | on it, at its position |
| Nowhere: further than 300 m + accuracy from every step | `offRoute` (recalculated only on the user's tap) |

Relocation also runs after a **restart** (the session restored, its last fix not kept) and after **3 min without a precise fix**
(a long tunnel).

---

## 7. Cases at a glance

| Case | What GO does |
|---|---|
| Seated in a late train at a terminus, 400 m down the platform | waiting; on board when it moves; that train followed (others gone without the user are ruled out) |
| Another train of the line leaves on time meanwhile | ruled out (gone while the user was still at the platform) |
| Train held at a signal just after leaving | on board once beyond the zone + 200 m, or moving |
| Direct and stopping trains leaving 30 s apart | the time can't tell; the first station where they differ does (stopped / ran through) |
| Two trains with the same stops, minutes apart | time left, then position vs real time once a minute; the train followed is the one of its number (SNCF), else of its stops within 2 min of its time: another one is never that one early (the line L's 21:41 taken while the 21:50 was followed) |
| Rough positions as the train leaves, on board seen only far down the line | the departure taken is not before the last precise fix on the platform: the late direct followed, not the stopping train gone before it (Bécon, 9:16 for 9:11) |
| Planned vehicle late, real time says "à quai" | never missed |
| Rough positions jumping on a metro platform ("7 m/s"), the next metro minutes away | still waiting: a rough fix's speed is no sign, and no departure left since the GPS saw the user in the corridor (Saint-Lazare, metro 12, 13:52 for 13:56) |
| Walking to the stop, an earlier train arrives first but leaves as the user gets in | not aimed at: it can't be caught 45 s early (Bécon, 13:30 for 13:37) |
| Walking a street parallel to the path, or standing at a light | off the path, the user's own way there counts, not the path from where they left it; the one aimed at kept while 15 s early: no back and forth (Bécon, Dec 6–8) |
| Into a big station by another entrance than the path's (Saint-Lazare's hall) | the walk ends there, nearer the stop than the path's end, the access left by how close (Nov 30) |
| A ghost train "delayed" to the coming minute again and again (the NOPE of 18:09, Dec 7) | not the one: the next one was measured leaving, it never was |
| A metro dropped from the list before its time, the next one aimed at (La Défense, Dec 6) | still one the user may be seen leaving on; followed by its time and arrival, without stops |
| Standing at the door before walking, or at the office | no change: the speed set in the app, not one measured standing still (Bécon, 8:45 → 8:59 → 8:49 → 8:45 on Nov 30) |
| On the platform, a direct arriving first leaves before the train aimed at | the direct aimed at (Bécon, 8:41 left at 8:45:45 instead of the stopping 8:45, Nov 30) |
| The train aimed at leaves, the user got there too late | missed once gone from the departures (no longer "à quai"), the next one kept, said |
| The train aimed at leaves, the user on the platform before it | let go: the next one aimed at without a word after 90 s |
| Only rough fixes on board, the direct running through three stations at 18 m/s | the direct followed: the crossings are sure as far as the fixes' accuracy tells (Bécon → Saint-Lazare, Nov 30) |
| The clock got the user off, the train crawling 600 m out of the terminus | never off the way: the fixes are on its line give or take their accuracy (Saint-Lazare, Nov 30) |
| Boarded by the clock, rough fixes still under the station's roof minutes later | taken back off it, said ("Toujours à …"), never on it again by the clock but still aimed at while not said gone; on board once seen leaving (Saint-Lazare, the 18:20 leaving at 18:26, Nov 30) |
| Vehicle only scheduled, not seen | given up 3 min after its time (90 s with real time) |
| Missed, missed again at the same stop | said once, the next one aimed at; 30 min without boarding: GO ends and says so |
| After a departure left, walking away from the stop (precise fixes, 300 m, 1 min) | the journey made again from there, said |
| GO started 12 km from the start (La Celle-Saint-Cloud, Nov 28) | "Vous n'êtes pas au départ"; nothing missed; ends 30 min after the first departure |
| Metro, GPS stuck at the entrance | stale → clock from the departure, `shift` from the last measure |
| Metro, positions near some stations | hints set the clock; one behind ignored unless confirmed |
| RER: outdoors, tunnel, outdoors | delay measured outdoors, clock in the tunnel from it, GPS leads again at the exit |
| Clock says "get off" but the train is late and the GPS sees it on the line | back on board |
| Wrong train / wrong direction | off the line for 1 min → off the way, "Recalculer" offered |
| Location off for several steps | clock; when back, placed where the fix is, possibly steps ahead |
| App killed and restarted mid-journey | session restored, next fix relocated |

---

## 8. Debugging a real journey

Development and **beta** builds (beta = production backend, installable next to the store app: the one to take on a
real trip) keep a trace of the last 5 GO sessions (`GoTrace`): the journey, every fix as the device gave it, the
departures received per ride, location on/off, progress changes, vehicles followed, departures chosen (`choose`,
`byUser` for a tap in a card), and what the user says: `flag` ("GO se trompe", the flag button beside the GPS figures,
the moment marked with an optional note) and `taken` (once arrived, the arrival card asks for each ride boarded which
departure was really taken, among those seen at its stop within 8 min of the user leaving,
`GoController.takenOptions`; one tap, written into the session even after it ended). Never asked in the published app,
never during the journey. Stored on the device only (`LocalStore` key `go_traces`), written when the app leaves the
screen, at the end of the session, every 600 events and at once for what the user says.

Export: GO's page, the share button beside the GPS figures, or the settings page ("Développement", without starting a
session to get at a past one): both open the list of the sessions kept, the latest first, each told by its stations
and lines, its day and times, and what the user said in it (mistakes marked, the train given; `GoTraceSummary`,
`showGoTraceExport` in `go_trace_export.dart`). A tap exports that session alone (`go-trace-2026-12-08_0904.json`, a
list of one session); "Tout exporter" all of them (`go-traces.json`).

**The traces folder.** Exports go into `traces/` at the root of the app, kept out of git by `.git/info/exclude` (the
developer's own trips: never published, not even the folder's name), one file per real journey named after when it
started (`2026-12-08_0904.json`); sessions started only to try something or to export an earlier one are left out. `test/features/go/go_traces_test.dart` plays
every session found there again (each once, its longest copy across exports; skipped without the folder, as in the
CI), the user's taps included, and checks it: played to its end, the departure aimed at never swapping back and forth
before boarding on its own, the end reached when the trace reached it, and on board each ride the departure the user
took (`taken` events, else `traces/expected.json`, written by hand: per session a `note`, `taken` per ride step by
train number or local time, and `taps` for traces older than the `choose` events). Run it before committing a change
to GO:

```bash
flutter test test/features/go/go_traces_test.dart
```

It prints per session when the user was on board each ride and which departure GO followed. A single session in a
test of its own:

```dart
final session = (jsonDecode(File('traces/my_trip.json').readAsStringSync()) as List).last as Map<String, Object?>;
final replayed = await replayGoTrace(session, taps: {/* untraced taps, by time */});
// replayed: (at, state) after each fix / departures / service event, on a simulated clock (goClockProvider)
```

The trace's own `progress` and `follow` events show what the app decided at the time, to compare with the replay
after a fix.
