import '../../core/api/models.dart';

/// The same departure in two lists received at different times, like [sameRide], but two trains leaving 30 s apart
/// (a direct one and a stopping one) stay two: same train number, else same scheduled time
bool sameDeparture(Ride a, Ride b) => sameVehicleDeparture(a.departure, b.departure);

/// The same departure of a vehicle, whatever the real time made of its time since: its train number when both have one
/// (SNCF), else its scheduled time (and its mission when both have one: two trains of the same minute), else its time
/// within a minute
bool sameVehicleDeparture(Departure x, Departure y) {
  if (x.trainNumber != null && y.trainNumber != null) {
    return x.trainNumber == y.trainNumber;
  }
  if (x.mission != null && y.mission != null && x.mission != y.mission) {
    return false;
  }
  if (x.aimedTime != null && y.aimedTime != null) {
    return x.aimedTime == y.aimedTime;
  }
  return (x.aimedTime ?? x.time).difference(y.aimedTime ?? y.time).abs() < const Duration(seconds: 60);
}
