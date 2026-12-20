import 'dart:math' as math;

/// Probabilities are never below this, to keep their logarithms
const tinyProbability = 1e-12;

/// The standard normal distribution function (Abramowitz and Stegun 26.2.17, within 7.5e-8)
double normalCdf(double z) {
  if (z < -8) {
    return 0;
  }
  if (z > 8) {
    return 1;
  }
  final t = 1 / (1 + 0.2316419 * z.abs());
  final density = 0.3989422804014327 * math.exp(-z * z / 2);
  final tail = density * t * (0.319381530 + t * (-0.356563782 + t * (1.781477937 + t * (-1.821255978 + t * 1.330274429))));
  return z > 0 ? 1 - tail : tail;
}

/// The density at [x] of a normal distribution around 0 within [sigma]
double normalDensity(double x, double sigma) => math.exp(-x * x / (2 * sigma * sigma)) / (sigma * 2.5066282746310002);

/// The density of a point evenly anywhere between [from] and [to], seen at [x] within [sigma]
double boxDensity(double x, double from, double to, double sigma) {
  if (to <= from) {
    return normalDensity(x - from, sigma);
  }
  return (normalCdf((to - x) / sigma) - normalCdf((from - x) / sigma)) / (to - from);
}
