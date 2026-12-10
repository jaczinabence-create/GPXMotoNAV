part of 'main.dart';

extension _NavigationActions on _MotoNavScreenState {
  Future<void> _updateNavigationAndSend() async {
    if (routePoints.isEmpty) return;
    if (isSendingNavigation) {
      navUpdateQueued = true;
      return;
    }
    if (navSendTimer?.isActive ?? false) {
      navUpdateQueued = true;
      return;
    }

    // Coalesce high-rate GPS callbacks. The S3 interpolates each fresh frame,
    // so sending more than 10 navigation packets per second only adds BLE load.
    navSendTimer = Timer(const Duration(milliseconds: 100), () async {
      navSendTimer = null;
      isSendingNavigation = true;
      try {
        await _performNavigationAndSend();
      } finally {
        isSendingNavigation = false;
        if (navUpdateQueued) {
          navUpdateQueued = false;
          _updateNavigationAndSend();
        }
      }
    });
  }

  Future<void> _performNavigationAndSend() async {
    if (routePoints.isEmpty) return;

    int closestIdx = 0;
    double minDist = double.infinity;
    const Distance distCalc = Distance();

    for (int i = 0; i < routePoints.length; i++) {
      double d = distCalc.as(LengthUnit.Meter, currentPos, routePoints[i]);
      if (d < minDist) {
        minDist = d;
        closestIdx = i;
      }
    }

    int turnType = 0;
    int stepDistM = 0;

    if (routeSteps.isNotEmpty) {
      Map<String, dynamic>? nextStep;
      double distToNextManeuver = 0;

      for (int i = 0; i < routeSteps.length; i++) {
        var step = routeSteps[i];
        var loc = step['maneuver']['location'];
        LatLng maneuverPos = LatLng(loc[1], loc[0]);

        int maneuverRouteIdx = 0;
        double bestStepMatch = double.infinity;
        for (int j = 0; j < routePoints.length; j++) {
          double dj = distCalc.as(LengthUnit.Meter, maneuverPos, routePoints[j]);
          if (dj < bestStepMatch) {
            bestStepMatch = dj;
            maneuverRouteIdx = j;
          }
        }

        if (maneuverRouteIdx > closestIdx + 1) {
          nextStep = step;
          for (int k = closestIdx;
              k < maneuverRouteIdx && k < routePoints.length - 1;
              k++) {
            distToNextManeuver += distCalc.as(
                LengthUnit.Meter, routePoints[k], routePoints[k + 1]);
          }
          break;
        }
      }

      nextStep ??= routeSteps.last;
      String modifier = nextStep!['maneuver']['modifier'] ?? "";
      String type = nextStep['maneuver']['type'] ?? "";
      stepDistM = distToNextManeuver > 0
          ? distToNextManeuver.round()
          : (nextStep['distance'] as num).round();

      if (type == "arrive") {
        turnType = 3;
      } else if (modifier.contains("left")) {
        turnType = 1;
      } else if (modifier.contains("right")) {
        turnType = 2;
      } else {
        turnType = 0;
      }
    }

    int startIdx = min(closestIdx + 1, routePoints.length - 1);
    List<LatLng> upcoming = [currentPos, ...routePoints.sublist(startIdx)];

    List<List<int>> pts = _projectRouteToDisplay(
      userPos: currentPos,
      headingDeg: currentHeading,
      route: upcoming,
      viewRadiusMeters: 210.0,
    );

    List<List<int>> bgSegs = _projectBackgroundRoads(
      userPos: currentPos,
      headingDeg: currentHeading,
      ways: cachedNearbyWays,
      viewRadiusMeters: 210.0,
    );

    double remMeters = 0;
    for (int i = closestIdx; i < routePoints.length - 1; i++) {
      remMeters +=
          distCalc.as(LengthUnit.Meter, routePoints[i], routePoints[i + 1]);
    }

    if (mounted) {
      setState(() {
        totalRemainingKm = remMeters / 1000.0;
        totalEtaMin = max(1, (remMeters / 800.0).round());
      });
    }

    final payload = jsonEncode({
      "d": stepDistM,
      "t": turnType,
      "r": double.parse((remMeters / 1000.0).toStringAsFixed(1)),
      "s": isSimulating ? 54 : currentSpeedKmh.round(),
      "u": unitSystem == 'imperial' ? 1 : 0,
      "l": currentSpeedLimitKmh ?? -1,
      "h": currentHeading.round(),
      "p": pts,
      "b": bgSegs,
    });

    if (navCharacteristic != null) {
      try {
        await navCharacteristic!
            .write(utf8.encode(payload), withoutResponse: true);
      } catch (_) {}
    }
  }

  List<List<int>> _projectRouteToDisplay({
    required LatLng userPos,
    required double headingDeg,
    required List<LatLng> route,
    double viewRadiusMeters = 210.0,
  }) {
    List<List<int>> screenPoints = [
      [0, 0]
    ];
    const double metersPerLat = 111320.0;
    final double metersPerLon = 111320.0 * cos(userPos.latitude * pi / 180.0);

    final double rad = -headingDeg * pi / 180.0;
    final double cosA = cos(rad);
    final double sinA = sin(rad);
    final double scale = 140.0 / viewRadiusMeters;

    for (var pt in route.skip(1)) {
      double dx = (pt.longitude - userPos.longitude) * metersPerLon;
      double dy = (pt.latitude - userPos.latitude) * metersPerLat;

      double rotX = dx * cosA - dy * sinA;
      double rotY = dx * sinA + dy * cosA;

      int px = (rotX * scale).round().clamp(-165, 165);
      int py = (-rotY * scale).round().clamp(-140, 50);

      if ((screenPoints.last[0] - px).abs() > 4 ||
          (screenPoints.last[1] - py).abs() > 4) {
        screenPoints.add([px, py]);
      }
      if (screenPoints.length >= 8) break;
    }
    return screenPoints;
  }

  List<List<int>> _projectBackgroundRoads({
    required LatLng userPos,
    required double headingDeg,
    required List<List<LatLng>> ways,
    double viewRadiusMeters = 210.0,
  }) {
    List<List<int>> segments = [];
    const double metersPerLat = 111320.0;
    final double metersPerLon = 111320.0 * cos(userPos.latitude * pi / 180.0);

    final double rad = -headingDeg * pi / 180.0;
    final double cosA = cos(rad);
    final double sinA = sin(rad);
    final double scale = 140.0 / viewRadiusMeters;

    for (var way in ways) {
      for (int i = 0; i < way.length - 1; i++) {
        double dx1 = (way[i].longitude - userPos.longitude) * metersPerLon;
        double dy1 = (way[i].latitude - userPos.latitude) * metersPerLat;
        int x1 = ((dx1 * cosA - dy1 * sinA) * scale).round();
        int y1 = (-(dx1 * sinA + dy1 * cosA) * scale).round();

        double dx2 = (way[i + 1].longitude - userPos.longitude) * metersPerLon;
        double dy2 = (way[i + 1].latitude - userPos.latitude) * metersPerLat;
        int x2 = ((dx2 * cosA - dy2 * sinA) * scale).round();
        int y2 = (-(dx2 * sinA + dy2 * cosA) * scale).round();

        if ((x1.abs() < 175 || x2.abs() < 175) &&
            ((y1 > -142 && y1 < 52) || (y2 > -142 && y2 < 52))) {
          if ((x2 - x1).abs() + (y2 - y1).abs() > 8) {
            segments.add([
              x1.clamp(-170, 170),
              y1.clamp(-140, 50),
              x2.clamp(-170, 170),
              y2.clamp(-140, 50),
            ]);
          }
        }
        if (segments.length >= 7) return segments;
      }
    }
    return segments;
  }
}
