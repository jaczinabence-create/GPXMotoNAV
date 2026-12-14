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

    // Prefer real course-over-ground while moving. At low speed or when the
    // location provider reports an invalid heading, derive orientation from
    // the active route segment so the display never remains stuck at north.
    // Simulation already calculates the instantaneous bearing between its
    // interpolated points. Never replace it with a bearing from the original
    // route vertices: that made the map appear frozen on bends.
    double displayHeading = currentHeading;
    if (!isSimulating &&
        (!hasValidGpsHeading || currentSpeedKmh < 5.0 ||
         !displayHeading.isFinite || displayHeading < 0 || displayHeading >= 360)) {
      final int headingNext = min(closestIdx + 1, routePoints.length - 1);
      if (routePoints.length > 1) {
        displayHeading = distCalc.bearing(routePoints[closestIdx], routePoints[headingNext]);
      }
    }
    if (!displayHeading.isFinite) displayHeading = 0;
    displayHeading = (displayHeading % 360 + 360) % 360;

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
      headingDeg: displayHeading,
      route: upcoming,
      viewRadiusMeters: 210.0,
    );

    List<List<int>> bgSegs = _projectBackgroundRoads(
      userPos: currentPos,
      headingDeg: displayHeading,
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
      "h": displayHeading.round(),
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

    // Heading-up projection: forward motion always points to screen-up.
    final double headingRad = headingDeg * pi / 180.0;
    final double cosH = cos(headingRad);
    final double sinH = sin(headingRad);
    final double scale = 175.0 / viewRadiusMeters;

    for (var pt in route.skip(1)) {
      double dx = (pt.longitude - userPos.longitude) * metersPerLon;
      double dy = (pt.latitude - userPos.latitude) * metersPerLat;

      final double right = dx * cosH - dy * sinH;
      final double forward = dx * sinH + dy * cosH;
      int px = (right * scale).round().clamp(-205, 205);
      int py = (-forward * scale).round().clamp(-210, 160);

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
    // Project OSM geometry into heading-up display coordinates. Select nearest
    // visible segments rather than the first few returned by Overpass.
    const double metersPerLat = 111320.0;
    final double metersPerLon = 111320.0 * cos(userPos.latitude * pi / 180.0);
    // Use the same heading-up transform for OSM roads and the route.
    final double headingRad = headingDeg * pi / 180.0;
    final double cosH = cos(headingRad), sinH = sin(headingRad);
    final double scale = 175.0 / viewRadiusMeters;
    final candidates = <({double distance, int wayIndex, List<int> segment})>[];

    List<double> project(LatLng point) {
      final dx = (point.longitude - userPos.longitude) * metersPerLon;
      final dy = (point.latitude - userPos.latitude) * metersPerLat;
      final right = dx * cosH - dy * sinH;
      final forward = dx * sinH + dy * cosH;
      return [right * scale, -forward * scale];
    }

    // Liang-Barsky clipping preserves roads crossing the viewport even when
    // both source vertices are outside it.
    List<double>? clip(double x1, double y1, double x2, double y2) {
      const xmin = -205.0, xmax = 205.0, ymin = -210.0, ymax = 160.0;
      final dx = x2 - x1, dy = y2 - y1;
      var t0 = 0.0, t1 = 1.0;
      final p = [-dx, dx, -dy, dy];
      final q = [x1 - xmin, xmax - x1, y1 - ymin, ymax - y1];
      for (var i = 0; i < 4; i++) {
        if (p[i].abs() < 1e-9) {
          if (q[i] < 0) return null;
        } else {
          final ratio = q[i] / p[i];
          if (p[i] < 0) {
            if (ratio > t1) return null;
            if (ratio > t0) t0 = ratio;
          } else {
            if (ratio < t0) return null;
            if (ratio < t1) t1 = ratio;
          }
        }
      }
      return [x1 + t0 * dx, y1 + t0 * dy,
        x1 + t1 * dx, y1 + t1 * dy];
    }

    for (var wayIndex = 0; wayIndex < ways.length; wayIndex++) {
      final way = ways[wayIndex];
      for (var i = 0; i < way.length - 1; i++) {
        final a = project(way[i]), b = project(way[i + 1]);
        final line = clip(a[0], a[1], b[0], b[1]);
        if (line == null) continue;
        final length = (line[2] - line[0]).abs() + (line[3] - line[1]).abs();
        if (length < 3.0) continue;
        final mx = (line[0] + line[2]) / 2, my = (line[1] + line[3]) / 2;
        candidates.add((distance: mx * mx + my * my, wayIndex: wayIndex, segment: [
          line[0].round(), line[1].round(), line[2].round(), line[3].round()
        ]));
      }
    }
    candidates.sort((a, b) => a.distance.compareTo(b.distance));
    // A dense OSM way can contain dozens of tiny segments. Limit each way's
    // contribution so one nearby road cannot crowd every cross street out.
    final perWay = <int, int>{};
    final selected = <List<int>>[];
    for (final item in candidates) {
      final count = perWay[item.wayIndex] ?? 0;
      if (count >= 6) continue;
      perWay[item.wayIndex] = count + 1;
      selected.add(item.segment);
      if (selected.length >= 16) break;
    }
    return selected;
  }
}
