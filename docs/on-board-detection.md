# How the app finds the vehicle the user is in

"Je suis à bord" (`/on-board`, the home page's pill): without a journey, from the phone's positions and the vehicles of the
lines around, which one the user is in. Keep this document in sync with the code (`lib/features/on_board/`).

All of it runs on the phone: the positions are never sent to the server, which is only asked the stops and the vehicles of
the lines around, as these lines' own pages do.

## Shared with GO

GO answers a close question, "on which of these departures is the user?", knowing the line, the stop and the way there.
Finding the vehicle is the same model over other hypotheses, so what both need is written once, in `lib/core/tracking/`
(`docs/go-tracking.md` §3 explains it, and its principles hold here):

| File | What it says |
|---|---|
| `position_fix.dart` | what a fix of the device is worth: a position given again is no new one (`positionSince`), a speed counts for what it is sure of (`sureSpeed`), fixes close together say partly the same thing (`fixWeight`); `FixReader` reads them when the line isn't known |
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
   - each vehicle the real time gives on these lines (`LineVehicles`, `/lines/{id}/vehicles`), on its branch
     (`LineWay.runOf`): from the stop it left, when it was measured leaving it, to its next ones on their times; before that
     stop at the usual pace, since the user was in it before it was asked;
   - on each way, **a vehicle the real time doesn't give**, anywhere along it, one every 10 min, loosely at the usual pace
     of its mode. Alone, these tell the line and its direction before any vehicle is known; once a line's are, they weigh
     ten times less;
   - **none of them**: on foot (or staying put), or on the road (a car, a bus not looked for).

   The user sits somewhere in the vehicle and stays there: a train is cut into five stretches of about 120 m, a metro in
   two, a tram or a bus in one, each weighed on its own.

Vehicles received after the search started are weighed by every fix since (120 are kept), as if known all along: asking
them late costs nothing in certainty.

**Why the vehicles and not a station's departures**: a departure is no longer listed once it left, so the train the user is
in is missing from every station behind them, and a direct one from every station ahead.

**Rough positions** (over 30 m): one is new once out of reach of the last one taken as new (`FixReader`), not of the one
just before it, or a train seen every 3 s at 100 m would never move; and those within 15 s of each other say partly the same
thing (the same cell tower), where the GPS's do within 5 s.

## What comes out

| | |
|---|---|
| `guesses` | the vehicles the user may be in, the likeliest first, each once; `waiting`: not left its terminus yet |
| `lines` | the same by line and direction, whichever the vehicle |
| `sure` | the vehicle the user is surely in (90 %), null in doubt: the app then has the user choose among `guesses` |
| `aboard` | how likely the user is in a vehicle that left (not seated at the platform) |
| `elsewhere` | how likely they are in none; `onFoot`, on foot or staying put |

`prior` is how likely the user is on board before they are seen moving: high when they say so (the button), low when
nobody asked (the suggestion, which then needs more to be convinced).

Two trains together on the same tracks, or a real time that is wrong, are told apart by nothing: both stay in
`guesses`, and `sure` says nothing.

## The search (`OnBoardSearchController`)

Runs while its page is on top and the app on screen, a fix every 3 s (`PositionFeed.shownNeed`: GO's need goes first), and
stops with it: the GPS and the real time are no longer asked.

| Stage | When | What the page shows |
|---|---|---|
| `locating` | no position under 400 m of accuracy yet | it is looking for the position, or that it is too rough |
| `still` | not seen moving, or on foot | the next departures of the station within 450 m, to pick the train still at the platform |
| `searching` | moving, nothing to show | that it looks |
| `found` | a vehicle from 3 % | up to four to choose from, or the one the user surely is in with "C'est le mien" |
| `unsupported` | the metro likelier than the rest | that it isn't recognized yet |
| `notFound` | nothing after 2 min moving | the lines around, and searching again |

- **What is looked for**: `onBoardModes`, trains, RER and trams. The metro's lines are weighed too, without their vehicles,
  so that a user in the metro isn't said to be in the RER beside it.
- **Quota**: the vehicles come from the estimated-timetable, 1 500 requests a day for everyone (website-back's "PRIM
  quotas"). They are asked of the three likeliest lines only, and only once the user moved (150 m beyond the accuracies, or
  fast): one search costs two or three requests, shared with whoever watches these lines, and the backend paces them.
- **The order** of the list only changes for a vehicle 1.5 times likelier than the first: rows swapping under the finger
  would have the wrong one chosen.
- A line whose vehicles aren't followed in real time is shown by its direction alone, and opens its page.
- **Traces** (`OnBoardTrace`, development and beta builds): the last 10 searches, positions, vehicles received and the one
  the user chose, exported from the settings ("Développement"). For the RER and the trams, which no GO trace has.

## Measured on the traces (20 December 2026)

95 cold starts on the rides of the GO traces: at boarding, then 1, 2, 3 and 5 min later, the 49 rail lines as candidates.
The traces hold no vehicles: they are made from the departures GO had, on their measured leaving when known, and from the
line J's timetable as rivals on the L's tracks (trains that may not have run that day). 84 of the starts are in trains of the
L and the J, 11 in the metro; RER and tram: none.

| | |
|---|---|
| The right line first, after a minute | 78 of 95 |
| The vehicle taken among the first three, after a minute | 81 |
| Said for sure (`sure`), right | 71, after 31 s (median) |
| Said for sure at a moment, wrong | 5, four of them for a train of the timetable |
| Boarding nothing (at home, on foot), said on board | never, in 62 windows of 3 min |

Tried and left out, no gain on the whole: keeping a vehicle the real time no longer gives.

## Another mode

The engine names no mode. To look for one more, add it to `onBoardModes` (a bus's paths come from `/api/v2/line-paths/bus`);
its length, time at a stop and speed are in `vehicle_profile.dart`. What is left to check is the data, on real traces:

- **metro**: few positions underground (frozen at a station, or rough), so it takes longer;
- **bus**: a precise GPS, but several lines in one street, and vehicles followed from stop to stop by the backend, without
  a lasting id.

## Tests

- `test/features/on_board/on_board_belief_test.dart`: a small made-up network, every mode.
- `test/flows/on_board_flow_test.dart`: the page, from the pill to the vehicle's page, on a simulated ride (`OnBoardRide`).
- `test/features/on_board/on_board_traces_test.dart`: the rides of the GO traces looked for from a cold start at several
  moments. Needs `traces/` and `traces/network/` (both out of git): nothing runs without them, as in the CI.
