# How GO follows a journey

GO follows a journey option step by step (walks, waits, rides) from three sources: the device's **position fixes**,
the **clock** (the journey's times), and the **real-time departures** of the rides. This document explains how they
are combined, case by case, with every threshold the code uses. Keep it in sync with the code: each section names the
functions it describes.

On foot, the tracker follows the path with a few rules (§2). For a ride (waiting for it, on board, just off it), GO
holds a **belief** (`RideBelief`, §3): a probability over every departure the user may leave on, and where its vehicle
is, brought up to date by the clock, the real time and each fix; what GO shows and does follows from its sums. No rule
looks at a single fix: a new trace that does something unforeseen is weighed like any other, never caught by a rule
written for another one (the rules this replaced were each fitted to a trace and kept breaking on the next).

Guiding principles:

1. **A precise GPS fix outranks everything.** Above ground, the GPS knows where the user is; the clock only guesses. A
   precise fix weighs much, a rough one little (principle 8).
2. **Being somewhere is not moving.** Someone standing still on a platform (or seated in a train waiting there) is
   where someone waiting is, whatever their distance to the stop's point: a vehicle left only once the fixes move
   along the line with it.
3. **The clock fills the gaps, and only them.** Between fixes (underground, indoors, the location off), each departure
   leaves as what is known of its time says, and each vehicle runs on its times, give or take how much it drifts from
   them: the belief carries on from the last thing measured, and the next fix sets it right.
4. **What was guessed can be undone.** On board by the clock, the fixes still at the stop take the user back off (said);
   got off by the clock, the fixes still on the line put them back on board. A step the GPS saw done is never moved back
   by the clock.
5. **Never ask, never show a doubt.** The vehicle the user is on is worked out silently; the journey just follows it.
6. **Every sign is explained by a departure, or by none.** The hypotheses are the departures seen at the stop (their
   real time, departed ones kept), the journey's own departure when it isn't listed, a vehicle of the line no departure
   received, and none of them yet. A sign of boarding is weighed against each one that could have left then: one that
   none explains well moves little.
7. **Never promise a train the user would just miss.** From where the user is, at the walking speed set in the app,
   GO works out when they get onto the platform (the walk to the station's entrance, then Navitia's access to the
   platform). A departure can be caught when it leaves at least 45 s after that; of those, GO aims at the one
   arriving first (the next connection as early as can be), until the user is on board. Better the next train than
   one missed by a few seconds; once on the platform, the one there is tried.
8. **A fix weighs what its accuracy tells, and never more than a bounded amount.** How far from it the user may be is
   its accuracy; and any fix may be wrong by far more (the network's positions underground, a jump of the GPS): a rough
   fix far from every place says little of which hypothesis is right, a precise one 400 m off the line says the user is
   not on the train. A position given again (stuck at a station the metro left) is no new fix.

Code map:

| File | Role |
|---|---|
| `lib/features/go/go_tracker.dart` | `GoTracker`: pure state machine, `update(progress, input)` → new progress and alerts; moves, and the decisions on a ride from its belief |
| `lib/features/go/go_ride_belief.dart` | `RideBelief`: the Bayes filter of a ride (which departure, where its vehicle is) |
| `lib/core/tracking/fix_likelihood.dart` | `FixLikelihood`: how likely a fix is where a hypothesis puts the user (principle 8), shared with finding the vehicle the user is in |
| `lib/core/tracking/departure_hypothesis.dart` | `DepartureHypothesis`, `LeavingTime`: when a departure leaves, where its vehicle has got to, what the real time says of it |
| `lib/core/tracking/vehicle_profile.dart` | `VehicleProfile`: where a vehicle is along its line by its stops' times |
| `lib/core/tracking/position_fix.dart` | `PositionFix`, `sureSpeed`, `positionSince`: what a fix of the device says |
| `lib/core/tracking/departure_identity.dart` | `sameDeparture`, `sameVehicleDeparture`: a departure known by what it is |
| `lib/features/go/go_controller.dart` | `GoController`: feeds fixes, clock and departures, follows the likeliest vehicle, location on/off |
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
| `stopIndex` | on board: last stop the vehicle has left (0 = boarding stop), never back |
| `shift` | on board: how late the vehicle is where it is, on the ride's times (`now − GoStep.scheduledAt(along)`, the belief's `along`); GO's own: it moves the clock, the dot and the alerts, never a time shown (the ride card, the header's arrival, the notification and the connections show the API's times of the vehicle followed; its time past and the user not there yet, "À l'approche") |
| `preciseAlong`, `preciseAt` | on board: the last precise fix on the ride's line (the card's dot, for 12 s) |
| `departedAt` | when the vehicle taken left the boarding stop, as the belief said at boarding |
| `byClock` | the current step/phase was reached without a precise fix in the minute before (the clock, rough fixes, an assumption) |
| `belief` | the ride's `RideBelief` (not kept across a restart: started again from the departures and the next fixes) |
| `issue` | `offRoute`, `missed`, `cancelled` |
| `joined` | on a move: the user was seen on its path (within 80 m) |

### Fixes

Every fix from the device goes through `GoController._onFix`, then `GoTracker.update`.

| Kind | Rule | What it may say |
|---|---|---|
| **Precise (P)** | accuracy ≤ 30 m and fresh (position first given ≤ 30 s ago) | anything: a move's progress, and weighs much on a ride |
| **Rough (R)** | accuracy > 30 m, fresh | on a move, its progress (≤ 100 m); on a ride, weighed as its accuracy says (up to 400 m), little |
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
sure). **Moving** in a vehicle = sure speed ≥ 4 m/s.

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
- **Already riding the next vehicle**: the next ride's belief is brought up to date while walking to it (§3); when it
  says the user surely left on one of its departures by the fixes (`_surelyLeft`: 60 % or more, the last fix alone
  making leaving 20 times likelier than not), the move is done (into the station another way, underground).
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

### The belief (`RideBelief`)

Kept for the ride waited for or ridden, for the next ride while walking to it, and for the ride just got off while the
walk after it isn't joined (5 min at most: the user may still be on board). It weighs **hypotheses**:

- one per departure seen at the stop (`GoInput.departures`: `GoController._seen`, departed ones kept with their last
  times, 30 min before to 40 min after now, 16 at most, the least likely forgotten but the one aimed at);
- the journey's own departure while the departures are unknown, or when they never listed it (gone before they came:
  the user said they were at the stop after it left);
- a vehicle of the line **no departure received** (`unlisted`: the departures unknown, one left before those listed,
  one the real time never gave), leaving at any time, one every 10 min, from 5 min before the belief started (GO
  started on the platform); never followed, never said gone;
- none of them yet.

Each departure's hypothesis says where the user is: **not left yet** (where someone waiting for it is: nothing tells
them apart), **left** (in its vehicle, by schedule time since it left, in cells of 5 s: where it is along the line by
its times, `VehicleProfile`, 40 s at each stop for a train, 20 for the metro, 15 for a bus), or **at the alighting stop**.

**Before anything is seen** (the prior): the departure aimed at is 4 times likelier than another one leaving with it;
one leaving 5 min after it e times less likely than that, one leaving before it at least half as likely (the user may
be quicker than GO reckoned: the VOLA of 23:56 on 10 December, left two minutes late with the user on board, the plan
aiming at the 00:11); none of them 0.3, a vehicle not listed 0.1.

**The clock** (`forward`): each departure leaves as what is known of its time says (`LeavingTime`):

| Known | When it leaves |
|---|---|
| real time | about its time (within 25 s, 85 %), else late (15 %, 2 min late on average: a late train whose time isn't updated, the Saint-Lazare 18:20 of 30 November left at 18:26) |
| scheduled only | about its time (within 40 s, 70 %), else late (30 %, 2.5 min on average) |
| measured leaving (`/lines/{id}/departed`) | 15 s after the time measured, within 25 s (the 23:56 of 10 December measured at 23:57:32, the GPS moving at 23:58:10) |

and each vehicle runs on its times, drifting from them (a variance of 3.5 s² per second: ±40 s after 8 min alone).

**The real time** says when a departure had not left yet, and that weighs what the fixes said of it again
(`notLeftBefore`: what left earlier wasn't it):

- status `arrived`, or `atStop` (less 2 min: the API says it a minute and more after the train left), or still listed
  leaving now or later (less 60 s: a late train's time put back minute after minute, the 18:20 of 30 November said
  18:21, 18:22, 18:23); never one listed as it was, its time passed (the real time keeps some at the stop minutes after
  they left: the POVA of 13:30 on 29 November, the PEBU of 9:11 on 8 December);
- status `departed`: gone by then;
- gone from the list (not an empty one), its time come: likely left, weighed once, never a certainty (one in ten is
  still to leave: the 18:20 of 30 November dropped at 18:24, listed again at 18:25);
- measured leaving: its vehicle about that long on its way, and the hypothesis likelier the better the fixes had it so.

**Each fix** (`FixLikelihood`) weighs every hypothesis by how likely it puts the user where the fix is, as far as its accuracy
tells, at its speed:

| Where the user is | How likely there |
|---|---|
| not left yet | 70 % about the stop (from 150 m before its point to a vehicle's length after it; on the platform as close to the tracks as in the vehicle, else in the station, 60 m), or on the walk to it (30 %, 70 % while walking to it), the rest anywhere within 400 m on foot (gone out, walking away after missing it) |
| in a vehicle | anywhere along its length and 150 m about its point (where a stop's point is along its platform isn't known), 25 m off the line's shape |
| at the alighting stop | about it (a vehicle's length each way) or on the walk after it |

- its accuracy added to these (20 m along, 25 m on the track, 60 m in a station, 35 m on a walk);
- **its speed** (fast ≥ 4 m/s): fast is likely in a running vehicle (80 % precise, 55 % rough), less pulling in or
  out of a stop (40 %, 35 %), little standing (4 %, 15 %), very little on foot (1 %, 12 %: a rough fix's speed is
  partly its jumps);
- **a wrong one** (principle 8): 3 % of the precise ones and 25 % of the rough ones are anywhere a few hundred meters
  off (400 m, the accuracy added), their speed saying nothing; and however far, a fix is at least 1e-8 likely (per m²)
  anywhere, a rough one 1e-7: a rough fix far from every place (a network position stuck stations behind the metro)
  says little of which is right;
- fixes closer than 5 s say partly the same thing (each weighs its share); rougher than 400 m, nothing.

### Boarding (`GoTracker._wait`)

- **On board** once the user likely left on one of the departures (`RideBelief.left` ≥ 60 %), by the fixes or, while
  they say nothing (underground), by the clock; started away from the journey, only by the fixes (`_surelyLeft`). Left
  when the belief says (`leftAt`), `byClock` without a precise fix in the minute.
- **Missed or let go**: the departure aimed at surely left by its time as known (90 %), the user surely not on it
  (10 % at most) and still not left (70 %), a fix seen since it left (`goneWithout`):
  - **missed** when the user got onto the platform after it left (`GoTracker.onPlatformAt`: the walk ended at
    `GoProgress.stepSince`, plus Navitia's access; a session started at the stop, when a precise fix first saw them in
    the platform zone; unknown counts as late): `missed-<step>`, the next departure kept (`_replaceMissed`,
    `replacementRide`), shown as retained in the departures card, which offers another one or a recalculation;
  - **let go** when they were on the platform before it left: no alert, the next one simply aimed at
    (`GoController._retarget`). Unsure, nothing changes: they may be on it, late at the platform or gone.

  Both compare with the same time, when it left as the belief has it, never the one announced: La Défense, 1 January
  2027, the user out of the RER A between the two (the L announced leaving at 14:58:06, measured at 14:58:13) was neither
  late for it nor let go of it, and GO waited a quarter of an hour for a train gone.

  A departure gone without the user (`notTaken`) is never aimed at again.

Also while waiting: `delay-<step>` when the vehicle is ≥ 3 min late, `soon-<step>` within 2 min, `cancel-<step>`,
platform announcements and changes for trains (`platform-<step>-<platform>`).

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
departure aimed at there. Meanwhile nothing is missed, nobody is put on a vehicle by the clock, a fix nowhere on the
journey is no "off the way", and the departure aimed at counts the walk there (`readyAtRide`: the straight way a third
longer, at the walking speed set in the app). No longer away once a fix is within 150 m of where the step in progress
starts (its accuracy added, 30 m at most), or on the first move's path.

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
- **The one aimed at left**: kept until the belief says it left without the user (above), or the user is on board.
- **The user's own choice** in a card (`choose(byUser: true)`) is kept until it leaves, whatever arrives first and
  however tight ("Pressez le pas" says when it is).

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

Seated early in a late train at a terminus, 420 m down the platform: a rule ("400 m along → on board whatever the
speed") boarded at once, dated the departure "now", guessed the train leaving on time then, and got the user off at
that train's arrival. Now: in the zone, where someone waiting is → not left; the train moves with the user → on board,
left when it did.

---

## 4. Which vehicle

The belief's likeliest departure among those listed (`RideBelief.likeliest`; never the vehicle not listed, nor the
journey's own departure unknown to the real time) is followed once on board (`GoController._followBelief`), without
ever asking the user: when it holds 60 % or more of what left, and at least 3 times what the one followed holds; and
again on its measured time once that moved it (a late train's stale time, the NOPE of 18:22 on 7 December followed
from 18:22:46). A departure is known by what it is (`sameVehicleDeparture`): its train number, else its mission, else
its scheduled time; never by its stops (the line L's 21:41 and 21:50 serve the same stations).

Following it retimes the journey on it (`_followRide`, `retimeJourney`: its stops, its arrival, the connections after
it) and keeps the progress (`onAnotherVehicle`: the stops left counted on its own); one measured leaving is followed on
that time, its stops and its arrival shifted as much (`asLeft`). After boarding, the ride's departures are followed
5 more minutes (`_watchBoarded`, same provider key: no extra request), so a late train's real time keeps coming, and
the departures measured leaving are asked while the belief weighs them (`GoController._askMeasured`, every 30 s at
most; traced as `departed` events, replayed).

What tells departures apart is all in the belief: when the user left against when each one could (the time model, the
real time, the measure), and where each one's vehicle is by its times against the fixes since (a direct train running
through a station the stopping one stands at, a train held up behind its times as the fixes say). Two departures
leaving together with the same stops are told apart by nothing but the plan (the one aimed at) or the measure.

---

## 5. On board (`GoTracker._ride`)

- **Where**: the belief's median `along` (every departure left, weighted); the stops left from it (30 m beyond a
  stop), never back; `shift` = how late the vehicle is there on the ride's times. A **precise fix within 100 m of the
  line** also places the user's dot (`preciseAlong`, for 12 s) and moves `along` (what the map fades).
- **Get ready** (`prepare-<step>`): once the stop before the alighting one is left and the arrival is within 4 min by
  the belief (`untilArrival`; without the stops: 2 min).
- **Get off** (`alight-<step>`, urgent, rings off screen, also when the journey ends with the ride: its notification
  then outlives GO's): once the user likely is at the alighting stop or pulling in
  (within 40 m of it, `RideBelief.alighted` ≥ 50 %); `byClock` without a precise fix in the minute. A journey
  ending with its ride may be over sooner, by a fix right at the destination: said all the same.
- **Taken back off** (principle 4): the belief says the user likely never left (`left` ≤ 30 %: still about the stop by
  the fixes since): back to waiting, never silently (alert `notboarded-<step>-<time>`, GO's header "Toujours à Gare
  Saint-Lazare" held 20 s, `GoWarning.notBoarded`).
- **Back on board** (`_move`): got off, the walk after it not joined yet and within 5 min, the belief says the user
  surely still rides (90 %): back on board, its "get off" to come again (a train slower than its times: the clock had
  them off; the GPS sees them on the line well before the stop).
- **Off the way**: a P fix more than 300 m + accuracy from the line for 1 min → `offRoute` (wrong train or direction,
  off too early): the ride card shows "Recalculer" / "Ignorer", recalculated only on the user's tap.

Without the GPS (underground, the location off), the clock runs every departure left on its times from where the
belief last had it: a metro seen 90 s late above ground goes on 90 s late in the tunnel; a rough position now and then
sets it right as far as its accuracy tells (positions near the stations, the metro standing there), one stuck stations
behind changes little (principle 8). Held up for minutes, the fixes along the way keep it there (the 7 December train
held at Asnières); a long hold with no fix at all is not followed: the clock has the user off at the arrival its times
give, and the next fixes on the line put them back on board.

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
| Ride | waiting for it: its belief says on board or not from the fixes and the departures |
| Move | on it, at its position |
| Nowhere: further than 300 m + accuracy from every step | `offRoute` (recalculated only on the user's tap) |

Relocation also runs after a **restart** (the session restored, its last fix not kept) and after **3 min without a precise fix**
(a long tunnel).

---

## 7. Cases at a glance

| Case | What GO does |
|---|---|
| Seated in a late train at a terminus, 400 m down the platform | not left (where someone waiting is); on board when it moves, left when it did; that train followed |
| Another train of the line leaves on time meanwhile | not theirs: its vehicle gone while the fixes stay at the platform |
| On the platform as a train leaves | unsure for the half minute a fix there can't tell the user from someone in it; on board once the fixes move with it, still waiting once they stay |
| Train held at a signal just after leaving | on board: the fixes on the line beyond the platform, its vehicle there by its times give or take its drift |
| Direct and stopping trains leaving 30 s apart | the time can't tell; the first station where they differ does (stopped / ran through), as the fixes say |
| Two trains with the same stops, minutes apart | when the user left; then where each one's vehicle should be against the fixes |
| The departures unknown, or the train taken never listed | on board all the same (a vehicle not listed), left when the fixes say; the journey kept on the one planned |
| A late train whose time was never updated, the next one due as the user leaves | the next one likeliest until the late one is measured leaving with the user (the SEBU of 18:20, Nov 30) |
| Planned vehicle late, real time says "à quai" | not left: never missed |
| Rough positions jumping on a metro platform ("7 m/s") | a rough fix's speed and position weigh little: still waiting unless a departure leaving then explains them |
| Walking to the stop, an earlier train arrives first but leaves as the user gets in | not aimed at: it can't be caught 45 s early (Bécon, 13:30 for 13:37); taken all the same, followed |
| Walking a street parallel to the path, or standing at a light | off the path, the user's own way there counts, not the path from where they left it; the one aimed at kept while 15 s early: no back and forth (Bécon, Dec 6–8) |
| Into a big station by another entrance than the path's (Saint-Lazare's hall) | the walk ends there, nearer the stop than the path's end, the access left by how close (Nov 30) |
| A ghost train "delayed" to the coming minute again and again (the NOPE of 18:09, Dec 7) | possible until the one taken is measured leaving with the user; then that one followed, on its measured time |
| A train dropped from the list a minute before it leaves | likely gone, never surely: the user leaving with it is on it |
| Standing at the door before walking, or at the office | no change: the speed set in the app, not one measured standing still (Bécon, 8:45 → 8:59 → 8:49 → 8:45 on Nov 30) |
| The train aimed at leaves, the user got there too late | missed, the next one kept, said |
| The train aimed at leaves, the user on the platform before it | let go: the next one aimed at without a word |
| Boarded by the clock, rough fixes still under the station's roof | taken back off it, said ("Toujours à …"); let go once it surely left without them |
| The clock got the user off, the train crawling out of the terminus | back on board: the fixes on its line before the alighting stop |
| Vehicle only scheduled, not seen | given up once surely gone by its time (about 3 min; 1 min with real time) |
| Missed, missed again at the same stop | said once, the next one aimed at; 30 min without boarding: GO ends and says so |
| After a departure left, walking away from the stop (precise fixes, 300 m, 1 min) | the journey made again from there, said |
| GO started 12 km from the start (La Celle-Saint-Cloud, Nov 28) | "Vous n'êtes pas au départ"; nothing missed; ends 30 min after the first departure |
| Metro, GPS stuck at the entrance | stale → the clock from the departure |
| Metro, rough positions near some stations | the clock set on them as far as their accuracy tells; one stuck behind changes little |
| RER: outdoors, tunnel, outdoors | late as seen outdoors, on from there in the tunnel, the GPS leads again at the exit |
| Wrong train / wrong direction | off the line for 1 min → off the way, "Recalculer" offered |
| Location off for several steps | clock; when back, placed where the fix is, possibly steps ahead |
| App killed and restarted mid-journey | session restored, its belief started again, next fix relocated |

---

## 8. Debugging a real journey

Development and **beta** builds (beta = production backend, installable next to the store app: the one to take on a
real trip) keep a trace of the last 5 GO sessions (`GoTrace`): the journey, every fix as the device gave it, the
departures received per ride, location on/off, progress changes, vehicles followed, departures chosen (`choose`,
`byUser` for a tap in a card), the user's corrections (`walk` for "Recalculer" on foot, `here` for "Je suis ici" on a
card, its kind, step and meters along), and what the user says: `flag` ("GO se trompe", the flag button beside the GPS figures,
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
CI), the user's taps and corrections included, and checks it: played to its end, the departure aimed at never swapping back and forth
before boarding on its own, never waiting for a departure gone minutes ago without a word, the end reached when the
trace reached it, on board within 4 min of the departure taken leaving and off no earlier than 2 min before it was due
at the alighting stop (10 December: off at 9:07:39 on a rough fix for a train arriving at 9:09:56), and on board each
ride the departure the user took (`taken` events, else `traces/expected.json`, written by hand: per session a `note`, `taken` per ride step by
train number or time in Paris, and `taps` for traces older than the `choose` events). Run it before committing a change
to GO:

```bash
flutter test test/features/go/go_traces_test.dart
```

It prints per session when the user was on board each ride, which departure GO followed, and when it had them get off.
A trace whose departure taken can't be told from what it holds (the real time saying a train left minutes before it
did, from before the departures measured leaving) says so in `traces/expected.json` (`awaits`: checked again once the
data says it). A single session in a test of its own:

```dart
final session = (jsonDecode(File('traces/my_trip.json').readAsStringSync()) as List).last as Map<String, Object?>;
final replayed = await replayGoTrace(session, taps: {/* untraced taps, by time */});
// replayed: (at, state) after each fix / departures / service event, on a simulated clock (goClockProvider)
```

The trace's own `progress` and `follow` events show what the app decided at the time, to compare with the replay
after a fix.
