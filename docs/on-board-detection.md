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
| `position_fix.dart` | what a fix of the device is worth: a position given again is no new one (`positionSince`), a speed counts for what it is sure of (`sureSpeed`), fixes close together say partly the same thing (`fixWeight`); `FixReader` reads them when the line isn't known (a speed of 0 sure to 0 m/s is none: the network's positions come so in a train at full speed) |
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
   - each vehicle the real time gives on these lines (`GivenVehicles`, `/lines/{id}/vehicles`), on its branch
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
just before it, or a train seen every 3 s at 100 m would never move; or when it comes with a vehicle's speed. Those within
15 s of each other say partly the same thing (the same cell tower), where the GPS's do within 5 s.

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

## The search (`OnBoardSeeker`)

Pure, played as it is by the trace test; `OnBoardSearchController` is the app's side: the positions (every 2 s,
`PositionFeed.shownNeed`: GO's need goes first), what the server is asked, the screen kept on (10 min at most: the system
turns it off after half a minute, and the search with it). It runs while its page is on top and the app on screen.

**It starts as the user starts moving**, not when they open the page:

- **still**, only the last 15 to 30 s count: two searches go on side by side, the second started once the first has seen
  15 s, and taking over from it once it has seen 30 s (nothing is worked out again from the fixes kept). The vehicles
  standing where the user is are shown at once (a page opened with the train at a station), over the station's next
  departures;
- **moving** (a fix sure of 4 m/s; without speeds, 150 m beyond the accuracies within a minute), the search is made anew from
  the first fast fix and goes on from there. Again if the user was thought on foot and goes fast;
- still again once likely on foot (90 %) and not seen fast for a minute.

What was seen of them waiting says nothing of which vehicle they get on, and minutes of it had them on foot whatever came
next: on 20 December 2026 a trip played again on a phone, the page opened at the platform, still said "waiting" seven
minutes after the train left. The measures of then all started on board.

| Stage | When | What the page shows |
|---|---|---|
| `locating` | no position under 400 m of accuracy yet | it is looking for the position, or that it is too rough |
| `still` | not moving, or on foot, no vehicle standing here | the next departures of the station within 450 m, to pick the train still at the platform |
| `found` | a vehicle from 3 % (still: from 20 %, standing here) | up to four to choose from, or the one the user surely is in with "C'est le mien" |
| `searching` | moving, nothing to show | that it looks |
| `unsupported` | the metro likelier than all the rest | that it isn't recognized yet |
| `notFound` | nothing 30 s after moving with a fair GPS (5 fixes under 100 m), 2 min without | the lines around, and searching again |

- **What is looked for**: `onBoardModes`, trains, RER and trams. The metro's lines are weighed too, without their vehicles,
  so that a user in the metro isn't said to be in the RER beside it.
- **Quota**: the vehicles are those of the lines' pages, `/lines/{id}/vehicles`, from the estimated-timetable (1 500
  requests a day for everyone, website-back's "PRIM quotas"). In production the backend reads them all from its one
  request for the whole network every minute, shared by every user: a search costs no request of its own, at most it keeps
  that one going while it lasts. A line watched alone is asked alone (31 s at best), and always on the development
  machine. They are asked of the three likeliest lines only (each one's vehicles cost the phone too): all along while
  moving, once every 2 min while still.
- **The order** of the list only changes for a vehicle 1.5 times likelier than the first: rows swapping under the finger
  would have the wrong one chosen.
- A line whose vehicles aren't followed in real time is shown by its direction alone, and opens its page.
- **Traces** (`OnBoardTrace`, development and beta builds): the last 10 searches, positions, vehicles received and the one
  the user chose, exported from the settings ("Développement"). For the RER and the trams, which no GO trace has.

## What it costs the phone

Each fix weighs about a hundred hypotheses (vehicles times seats, the vehicles not given, on six lines' ways), each a few
hundred cells of 5 s. What keeps it within a few milliseconds:

- the belief is brought up to date by what comes, a fix or the server's lists, never by the clock alone: running the
  vehicles on changes no probability;
- a vehicle's run (its profile, where it is in each cell) is made once, shared by its seats, and kept from one belief to the
  next as long as it is wanted (`_Run`), a search made anew included;
- a vehicle given again keeps what was believed of it, on the run it was weighed on, while its times moved by less than
  15 s at every stop it still has (as much as it drifts from them in a minute) and that run goes on for 3 min more; else
  every fix since the search started weighs it again;
- the cells a vehicle is surely not in (under 10⁻¹²) are forgotten: the clock and the fixes then only go through the few
  dozen it may be in;
- still, the two searches side by side instead of the last half minute worked out again at each fix;
- what a fix says of a line (its distance to it, its accuracy) is worked out once per line, not once per cell
  (`FixLikelihood.inVehicles`, shared with GO, whose states stay the same to the last digit).

None of this changed what is found on the traces (the measures below, the same rides found in the same time). The whole
search played on the GO traces (4 h 30 of searching), on the user's Pixel 10 (a release build, 21 December 2026):

| A step (a fix, or what the server said) | Before | After |
|---|---|---|
| a fix, median | 5.4 ms | 3.0 ms |
| a fix, 95 % | 34 ms | 9.8 ms |
| the slowest | 198 ms | 142 ms |
| longer than a frame (16 ms) | 780 | 109 |
| longer than 50 ms | 180 | 8 |
| all of it | 77 s | 20 s |

What is left at worst, a few times in those hours: a line's vehicles newly asked, or whose times moved, each weighed by
every fix since the search started (up to 4 min of them).

## Measured on the traces (20 December 2026)

The aim, set by the owner: the vehicle shown **within 30 s with a fair GPS**, counted from when the train rolls (as the GPS
first sees it: the real time's measured departure comes up to a minute sooner), or from when the page opens on board.

The whole search played on the 20 train rides of the GO traces whose train is known (all of the lines L and J), opened 90 s
before the train rolls, then 1 min and 2 min 30 after. The traces hold no vehicles: they are made from the departures GO
had, on their measured leaving when known. With the line J's timetable as rivals on the L's tracks, trains that may not have
run that day, and without it:

| Within 30 s | with | without |
|---|---|---|
| From the platform: the train taken shown | 19 of 20 | 19 |
| ... first in the list | 16 | 18 |
| ... said for sure | 11 | 11 |
| Opened on board: shown | 33 of 39 | 35 |
| ... first in the list | 23 | 24 |
| ... said for sure | 9 | 11 |
| Said for sure at a moment, wrong (of 59) | 7 | 4 |

Boarding nothing (at home, on foot), more than two hours: never said for sure. RER, tram and metro: not measured.

Tried and left out, no gain on the whole: keeping a vehicle the real time no longer gives.

## Getting off (`get_off.dart`)

Once the user has opened their vehicle from the page (its address says `aboard=1`), its page offers "Me prévenir de
descendre" first, the one green action (decided on 21 December 2026: a button then the list, GO's screen, from "Je suis à
bord" only). A train picked at the platform (`still`) offers it too, once it stands there or has left (`mayBeAboard`):
before, GO would have the user board it at an earlier stop. A sheet lists its next stops with when it gets there (`chooseGetOff`); the one chosen starts GO:

- **The journey** (`getOffJourney`): a single ride on the vehicle, from the stop it last left (or stands at, or its first
  one while it hasn't left it) to the one chosen, at the real time's times, on its branch's path. When the ride lacks the
  stop it left (its journey not found, or the RATP's, which give no stops served), the vehicle's `fromStopId` is put in
  front (`getOffRide`).
- **GO on board at once** (`GoController.startAboard`): as after "Je suis ici" on the ride's card, nothing waited for,
  and without "Vous n'êtes pas au départ" (the user is past the stop the ride starts at). GO's belief of the ride starts
  on board as after a restart: the vehicle is the journey's own departure, the line's others unknown. From there it is any
  journey: "get ready" once the stop before is left and the arrival within 4 min, "get off" as the user pulls in, the
  notification, the screen off. GO following another trip is replaced once the user says so.

## Another mode

The engine names no mode. To look for one more, add it to `onBoardModes` (a bus's paths come from `/api/v2/line-paths/bus`);
its length, time at a stop and speed are in `vehicle_profile.dart`. What is left to check is the data, on real traces:

- **metro**: few positions underground (frozen at a station, or rough), so it takes longer;
- **bus**: a precise GPS, but several lines in one street, and vehicles followed from stop to stop by the backend, without
  a lasting id.

## Tests

- `test/features/on_board/on_board_belief_test.dart`: a small made-up network, every mode.
- `test/features/on_board/on_board_traces_test.dart`: the whole search on the rides of the GO traces (`seekOnBoard`).
- `test/flows/on_board_flow_test.dart`: the page, from the pill to the vehicle's page and GO on board to the stop chosen,
  on a simulated ride (`OnBoardRide`).
- `test/features/on_board/get_off_test.dart`: the journey GO follows to get the user off, GO started on board.

The traces need `traces/` and `traces/network/` (both out of git): nothing runs without them, as in the CI.
