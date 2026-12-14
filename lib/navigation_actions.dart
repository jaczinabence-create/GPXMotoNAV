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
      ways: cachedNearbyRoads,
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

    final binaryFrame = _encodeNavigationPacket(
      distanceToTurnM: stepDistM,
      turnType: turnType,
      remainingKm: remMeters / 1000.0,
      speedKmh: isSimulating ? 54 : currentSpeedKmh.round(),
      imperial: unitSystem == 'imperial',
      speedLimitKmh: currentSpeedLimitKmh ?? -1,
      headingDeg: displayHeading,
      routePoints: pts,
      roadSegments: bgSegs,
    );
    // ASCII Base64 envelope keeps embedded zero bytes intact through the
    // ESP32 Arduino BLE String callback while staying below the 509-byte MTU.
    final payload = utf8.encode('!${base64Encode(binaryFrame)}');

    if (navCharacteristic != null) {
      try {
        // The packet is capped below the 509-byte ATT payload available at
        // the negotiated 512-byte MTU.
        await navCharacteristic!.write(payload, withoutResponse: true);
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

  List<int> _encodeNavigationPacket({
    required int distanceToTurnM,
    required int turnType,
    required double remainingKm,
    required int speedKmh,
    required bool imperial,
    required int speedLimitKmh,
    required double headingDeg,
    required List<List<int>> routePoints,
    required List<List<int>> roadSegments,
  }) {
    final routeCount = min(routePoints.length, 10);
    final roadCount = min(roadSegments.length, 35);
    final byteData = ByteData(18 + routeCount * 4 + roadCount * 9);
    // "GPXN" + protocol version 1.
    byteData.setUint8(0, 0x47);
    byteData.setUint8(1, 0x50);
    byteData.setUint8(2, 0x58);
    byteData.setUint8(3, 0x4E);
    byteData.setUint8(4, 1);
    byteData.setUint16(5, distanceToTurnM.clamp(0, 65535).toInt(), Endian.little);
    byteData.setUint8(7, turnType.clamp(0, 3).toInt());
    byteData.setUint8(8, speedKmh.clamp(0, 255).toInt());
    byteData.setInt16(9, speedLimitKmh.clamp(-1, 32767).toInt(), Endian.little);
    byteData.setUint16(
      11,
      (remainingKm.isFinite ? remainingKm.clamp(0, 6553.5) * 10 : 0)
          .round()
          .clamp(0, 65535).toInt(),
      Endian.little,
    );
    byteData.setUint16(
      13,
      (headingDeg.isFinite ? headingDeg.round() : 0).clamp(0, 359).toInt(),
      Endian.little,
    );
    byteData.setUint8(15, imperial ? 1 : 0);
    byteData.setUint8(16, routeCount);
    byteData.setUint8(17, roadCount);

    var offset = 18;
    for (var i = 0; i < routeCount; i++) {
      byteData.setInt16(offset, routePoints[i][0].clamp(-205, 205).toInt(), Endian.little);
      byteData.setInt16(offset + 2, routePoints[i][1].clamp(-210, 160).toInt(), Endian.little);
      offset += 4;
    }
    for (var i = 0; i < roadCount; i++) {
      final segment = roadSegments[i];
      byteData.setUint8(offset, segment[0].clamp(0, 3).toInt());
      byteData.setInt16(offset + 1, segment[1].clamp(-205, 205).toInt(), Endian.little);
      byteData.setInt16(offset + 3, segment[2].clamp(-210, 160).toInt(), Endian.little);
      byteData.setInt16(offset + 5, segment[3].clamp(-205, 205).toInt(), Endian.little);
      byteData.setInt16(offset + 7, segment[4].clamp(-210, 160).toInt(), Endian.little);
      offset += 9;
    }
    return byteData.buffer.asUint8List().toList(growable: false);
  }

  List<List<int>> _projectBackgroundRoads({
    required LatLng userPos,
    required double headingDeg,
    required List<VectorRoadFeature> ways,
    double viewRadiusMeters = 210.0,
  }) {
    const double metersPerLat = 111320.0;
    final double metersPerLon = 111320.0 * cos(userPos.latitude * pi / 180.0);
    final double headingRad = headingDeg * pi / 180.0;
    final cosH = cos(headingRad), sinH = sin(headingRad);
    final scale = 175.0 / viewRadiusMeters;
    final candidates = <({
      double score,
      int wayIndex,
      List<int> segment,
    })>[];

    List<double> project(LatLng point) {
      final dx = (point.longitude - userPos.longitude) * metersPerLon;
      final dy = (point.latitude - userPos.latitude) * metersPerLat;
      final right = dx * cosH - dy * sinH;
      final forward = dx * sinH + dy * cosH;
      return [right * scale, -forward * scale];
    }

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
      for (var i = 0; i < way.points.length - 1; i++) {
        final a = project(way.points[i]);
        final b = project(way.points[i + 1]);
        final line = clip(a[0], a[1], b[0], b[1]);
        if (line == null) continue;
        final dx = line[2] - line[0], dy = line[3] - line[1];
        if (dx * dx + dy * dy < 5.0) continue;
        final mx = (line[0] + line[2]) / 2;
        final my = (line[1] + line[3]) / 2;
        // Keep nearby roads first, with a modest preference for important roads.
        final score = mx * mx + my * my - way.style * 100.0;
        candidates.add((
          score: score,
          wayIndex: wayIndex,
          segment: [
            way.style,
            line[0].round(), line[1].round(),
            line[2].round(), line[3].round(),
          ],
        ));
      }
    }

    candidates.sort((a, b) => a.score.compareTo(b.score));
    final perWay = <int, int>{};
    final selected = <List<int>>[];
    final seen = <String>{};
    for (final item in candidates) {
      if ((perWay[item.wayIndex] ?? 0) >= 10) continue;
      final key = item.segment.join(',');
      if (!seen.add(key)) continue;
      perWay[item.wayIndex] = (perWay[item.wayIndex] ?? 0) + 1;
      selected.add(item.segment);
      if (selected.length >= 48) break;
    }
    return selected;
  }

}
