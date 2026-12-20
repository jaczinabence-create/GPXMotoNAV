part of 'main.dart';

extension _RideAnalyticsActions on _MotoNavScreenState {
  void _resetTripAnalytics() {
    tripMaxLeanDeg = 0;
    tripMaxGpsAccuracyM = 0;
    tripMaxJoltG = 0;
    tripCornerCount = 0;
    tripStopCount = 0;
    tripGpsGapCount = 0;
    tripStoppedSeconds = 0;
    tripGpsGapSeconds = 0;
    tripJoltCount = 0;
    tripInCorner = false;
    tripGapPending = false;
    tripStopStartedAt = null;
    tripLastGpsFixAt = null;
    _previousImuSampleAt = null;
    _lastJoltAt = null;
  }

  Map<String, dynamic> _tripAnalyticsMap() => {
    'maxLeanDeg': tripMaxLeanDeg,
    'corners': tripCornerCount,
    'stops': tripStopCount,
    'stoppedSeconds': tripStoppedSeconds,
    'gpsGaps': tripGpsGapCount,
    'gpsGapSeconds': tripGpsGapSeconds,
    'maxGpsAccuracyM': tripMaxGpsAccuracyM,
    'jolts': tripJoltCount,
    'maxJoltDeltaG': tripMaxJoltG,
  };
}
