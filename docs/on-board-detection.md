# How the app finds the vehicle the user is in

"Je suis à bord": without a journey, from the phone's positions and the lines' departures, which vehicle the user is in.
This document describes the engine (`lib/features/on_board/`); no screen uses it yet. Keep it in sync with the code.

All of it runs on the phone: the positions are never sent to the server, which is only asked the stops and the departures
of the lines around.

## Shared with GO

GO answers a close question, "on which of these departures is the user?", knowing the line, the stop and the way there.
Finding the vehicle is the same model over other hypotheses, so what both need is written once, in `lib/core/tracking/`
(`docs/go-tracking.md` §3 explains it, and its principles hold here):

| File | What it says |
|---|---|
| `position_fix.dart` | what a fix of the device is worth: a position given again is no new one (`positionSince`), a speed counts for what it is sure of (`sureSpeed`), fixes close together say partly the same thing (`fixWeight`) |
| `fix_likelihood.dart` | how likely a fix is where a hypothesis puts the user: its accuracy, its speed, the share of fixes taken as wrong ones |
| `departure_hypothesis.dart` | when a departure leaves (its time, late, measured leaving), then where its vehicle has got to |
| `vehicle_profile.dart` | where a vehicle is along its line by its stops' times; **all that depends on the mode**: its length, its time at a stop, its usual speed |
| `departure_identity.dart` | when two departures are the same vehicle |

What stays GO's (`RideBelief`): waiting at a stop, the walks before and after the ride, the departure aimed at, getting
off. What is the detection's: the line and the direction unknown, no boarding stop, the user maybe in none of them.

## Three steps

1. **The lines around** (`LineFinder`): from the paths of the network (`/api/v2/line-paths`, the home map's; buses:
   `/api/v2/line-paths/bus`), the lines running where the last 24 fixes are. Cheap, and no real time asked: it only says
   which lines are worth asking the stops and the departures of.
2. **Their ways** (`LineWay`): each branch of each direction of these lines (`/api/v2/lines/{id}`).
3. **The vehicle** (`OnBoardBelief`): a Bayes filter over
   - each departure received (`LineRides`, as `/lines/{id}/rides` gives them, `/lines/{id}/departed` for those measured
     leaving), on the way its stops follow. Without its stops (the metro's and the buses' real time), it makes every stop
     between the two it was asked for, its time shared as a vehicle of the line usually takes it;
   - on each way, **a vehicle no departure received is**, anywhere along it, one every 10 min, loosely at the usual pace
     of its mode. Alone, these tell the line and its direction before any departure is known; once a line's departures
     are, they weigh ten times less;
   - **none of them**: on foot, or on the road (a car, a bus not looked for).

   The user sits somewhere in the vehicle and stays there: a train is cut into five stretches of about 120 m, a metro in
   two, a tram or a bus in one, each weighed on its own.

Departures received after the search started are weighed by every fix since (120 are kept), as if known all along: asking
them late costs nothing in certainty.

## What comes out

| | |
|---|---|
| `guesses` | the vehicles the user may be in, the likeliest first, each once; `waiting`: not left its first stop yet |
| `lines` | the same by line and direction, whichever the vehicle |
| `sure` | the departure the user is surely on (90 %), null in doubt: the app then has the user choose among `guesses` |
| `aboard` | how likely the user is in a vehicle that left (not seated at the platform) |
| `elsewhere` | how likely they are in none |

`prior` is how likely the user is on board before they are seen moving: high when they say so (the button), low when
nobody asked (the suggestion, which then needs more to be convinced).

Two departures together on the same tracks, or a real time that is wrong, are told apart by nothing: both stay in
`guesses`, and `sure` says nothing.

The departures measured leaving (`/lines/{id}/departed`) come from the vehicles' data, whose quota is small (1 500
requests a day for everyone, website-back's "PRIM quotas"): ask them for the few lines left, not for every line around.

## Measured on the traces (20 December 2026)

Cold starts on the rides of the GO traces, at boarding then 1, 2, 3 and 5 min later, the 49 rail lines as candidates, the
line J's trains of the timetable as rivals on the L's tracks. Trains: 82 starts, nearly all on the L and the J; RER and
tram: none.

| | 30 s | 1 min | 2 min |
|---|---|---|---|
| Right line first | 78 % | 81 % | 86 % |
| The train taken among the first three | 85 % | 87 % | 90 % |

`sure` comes in 70 % of them (after 33 s, median) and is wrong at a moment in 3 of the 82. At 60 %, as GO follows a
departure, it would come after 10 s and be wrong in 6.

Metro, for information: 11 starts of 3 rides, the right line first in 10 after a minute, never surely wrong; but the other
metro lines had no departures there, which makes it easier than it is.

Without any ride (215 windows of 3 min at home, walking, waiting), with the suggestion's low `prior`: `aboard` reaches
90 % in 8, all of them real rides GO had missed (the VOLA 133669 of 10 December, two metros), none wrongly.

## Another mode

The engine names no mode. To look for one more, give its lines to `LineFinder` and their departures to `OnBoardBelief`;
its length, time at a stop and speed are in `vehicle_profile.dart`. What is left to check is the data, on real traces:

- **metro**: few positions underground (frozen at a station, or rough), so it takes longer;
- **bus**: a precise GPS, but several lines in one street, and no planned time nor train number to know a departure by
  (`sameVehicleDeparture` then goes by its time within a minute).

## Tests

- `test/features/on_board/on_board_belief_test.dart`: a small made-up network, every mode.
- `test/features/on_board/on_board_traces_test.dart`: the rides of the GO traces looked for from a cold start at several
  moments. Needs `traces/` and `traces/network/` (both out of git): nothing runs without them, as in the CI.
