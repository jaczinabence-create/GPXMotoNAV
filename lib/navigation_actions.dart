part of 'main.dart';

extension _NavigationActions on _MotoNavScreenState {
  void _resetRouteTracker() {
    routeCumulativeMeters = List<double>.filled(routePoints.length, 0.0);
    const Distance distance = Distance();
    for (var i = 1; i < routePoints.length; i++) {
      routeCumulativeMeters[i] = routeCumulativeMeters[i - 1] +
          distance.as(LengthUnit.Meter, routePoints[i - 1], routePoints[i]);
    }
    routeProgressM = 0.0;
    routeLastMatchAt = null;
    offRouteSince = null;
    offRouteFixCount = 0;
    routeLateralMeters = 0.0;
    routeWrongWay = false;
    lastDeadReckonAt = null;
  }

  int _routeIndexAtProgress(double progress) {
    if (routeCumulativeMeters.length < 2) return 0;
    var low = 0, high = routeCumulativeMeters.length - 1;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (routeCumulativeMeters[mid] < progress) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return max(0, low - 1);
  }

  LatLng _pointAtRouteProgress(double progress) {
    if (routePoints.isEmpty) return currentPos;
    if (routePoints.length == 1 || routeCumulativeMeters.length != routePoints.length) {
      return routePoints.first;
    }
    final index = _routeIndexAtProgress(progress.clamp(0.0, routeCumulativeMeters.last));
    final start = routeCumulativeMeters[index];
    final end = routeCumulativeMeters[index + 1];
    final t = end <= start ? 0.0 : ((progress - start) / (end - start)).clamp(0.0, 1.0);
    final a = routePoints[index], b = routePoints[index + 1];
    return LatLng(
      a.latitude + (b.latitude - a.latitude) * t,
      a.longitude + (b.longitude - a.longitude) * t,
    );
  }

  double _headingAtRouteProgress(double progress) {
    if (routePoints.length < 2) return currentHeading;
    final i = _routeIndexAtProgress(progress.clamp(0.0, routeCumulativeMeters.last));
    return const Distance().bearing(routePoints[i], routePoints[i + 1]);
  }

  void _updateRouteProgressFromFix({
    required LatLng position,
    required double speedMps,
    required double headingDeg,
    required double accuracyM,
    required DateTime timestamp,
  }) {
    if (routePoints.length < 2) return;
    if (routeCumulativeMeters.length != routePoints.length) _resetRouteTracker();

    final previousMatch = routeLastMatchAt;
    final gapSeconds = previousMatch == null
        ? 0.0
        : timestamp.difference(previousMatch).inMilliseconds / 1000.0;
    final from = previousMatch == null
        ? 0.0
        : max(0.0, routeProgressM - (gapSeconds > 3.0 ? 1000.0 : 80.0));
    final to = min(routeCumulativeMeters.last,
        previousMatch == null ? 1500.0 : routeProgressM + max(180.0, speedMps * max(1.0, gapSeconds) * 2.0 + 100.0));

    const double metersPerLat = 111320.0;
    final metersPerLon = metersPerLat * cos(position.latitude * pi / 180.0);
    double bestScore = double.infinity;
    double bestLateral = double.infinity;
    double bestProgress = routeProgressM;
    double bestHeadingDifference = 0.0;

    for (var i = 0; i < routePoints.length - 1; i++) {
      final segStart = routeCumulativeMeters[i];
      final segEnd = routeCumulativeMeters[i + 1];
      if (segEnd < from || segStart > to || segEnd <= segStart) continue;
      final a = routePoints[i], b = routePoints[i + 1];
      final ax = (a.longitude - position.longitude) * metersPerLon;
      final ay = (a.latitude - position.latitude) * metersPerLat;
      final bx = (b.longitude - position.longitude) * metersPerLon;
      final by = (b.latitude - position.latitude) * metersPerLat;
      final vx = bx - ax, vy = by - ay;
      final length2 = vx * vx + vy * vy;
      final t = length2 < 1e-9 ? 0.0 : (-(ax * vx + ay * vy) / length2).clamp(0.0, 1.0);
      final ex = ax + vx * t, ey = ay + vy * t;
      final lateral = sqrt(ex * ex + ey * ey);
      final candidateProgress = segStart + (segEnd - segStart) * t;
      final roadHeading = const Distance().bearing(a, b);
      final rawDiff = (roadHeading - headingDeg).abs() % 360.0;
      final angleDiff = min(rawDiff, 360.0 - rawDiff);
      final headingDifference = min(angleDiff, 180.0 - angleDiff);
      final headingPenalty = speedMps > 3.0 ? headingDifference * 0.65 : 0.0;
      final score = lateral + headingPenalty +
          (candidateProgress < routeProgressM ? (routeProgressM - candidateProgress) * 0.12 : 0.0);
      if (score < bestScore) {
        bestScore = score;
        bestLateral = lateral;
        bestProgress = candidateProgress;
        bestHeadingDifference = headingDifference;
      }
    }

    final threshold = max(60.0, accuracyM + 30.0);
    routeLateralMeters = bestLateral;
    routeWrongWay = bestLateral <= threshold && speedMps > 3.0 &&
        bestHeadingDifference > 120.0;
    final matched = bestLateral <= threshold && !routeWrongWay;

    if (matched) {
      routeProgressM = max(routeProgressM, bestProgress);
      routeLastMatchAt = timestamp;
      offRouteSince = null;
      offRouteFixCount = 0;
    } else {
      offRouteSince ??= timestamp;
      offRouteFixCount++;
      if (!isSimulating && offRouteFixCount >= 3 &&
          timestamp.difference(offRouteSince!).inSeconds >= 4) {
        _maybeRerouteAutomatically();
      }
    }
  }

  Future<void> _maybeRerouteAutomatically() async {
    if (isRerouting || isSimulating || destinationPos == null ||
        routePoints.length < 2) return;
    final now = DateTime.now();
    if (lastRerouteAt != null && now.difference(lastRerouteAt!).inSeconds < 15) return;
    isRerouting = true;
    lastRerouteAt = now;
    try {
      await _routeToDestination(
        destinationPos!,
        destinationName ?? (lang == 'hu' ? 'Újratervezett útvonal' : 'Recalculated route'),
        isReroute: true,
      );
    } finally {
      isRerouting = false;
    }
  }

  void _startGpsDeadReckoning() {
    gpsDeadReckonTimer?.cancel();
    gpsDeadReckonTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || isSimulating || routePoints.length < 2 ||
          lastAcceptedGpsTime == null || currentSpeedKmh < 5.0) return;
      final now = DateTime.now();
      final gpsAge = now.difference(lastAcceptedGpsTime!).inSeconds;
      if (gpsAge < 2 || gpsAge > 10) {
        if (gpsAge > 10) lastDeadReckonAt = null;
        return;
      }
      final base = lastDeadReckonAt ?? lastAcceptedGpsTime!;
      final elapsed = now.difference(base).inMilliseconds / 1000.0;
      if (elapsed <= 0 || elapsed > 2.0) return;
      lastDeadReckonAt = now;
      routeProgressM = min(routeCumulativeMeters.last,
          routeProgressM + (currentSpeedKmh / 3.6) * elapsed);
      final predicted = _pointAtRouteProgress(routeProgressM);
      currentPos = predicted;
      currentHeading = _headingAtRouteProgress(routeProgressM);
      hasValidGpsHeading = true;
      _updateNavigationAndSend();
    });
  }

  int _coarsenTurnDistance(int distanceMeters, bool imperial) {
    final rawUnits = imperial
        ? (distanceMeters * 1.0936133).round()
        : distanceMeters;
    final roundedUnits = rawUnits > 500
        ? (rawUnits ~/ 100) * 100
        : rawUnits > 50
            ? (rawUnits ~/ 50) * 50
            : rawUnits > 25
                ? 50
                : rawUnits > 0
                    ? 25
                    : 0;
    return imperial ? (roundedUnits / 1.0936133).round() : roundedUnits;
  }

  Future<void> _sendNavigationPackets(List<List<int>> packets) async {
    if (navCharacteristic == null) return;
    try {
      for (final packet in packets) {
        final payload = utf8.encode('!${base64Encode(packet)}');
        await navCharacteristic!.write(payload, withoutResponse: false);
      }
    } catch (_) {}
  }

  Future<void> _updateNavigationAndSend() async {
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
    if (routePoints.isEmpty) {
      final packets = _encodeNavigationPackets(
        distanceToTurnM: 0,
        turnType: 0,
        remainingKm: 0,
        speedKmh: isSimulating ? 54 : currentSpeedKmh.round(),
        imperial: unitSystem == 'imperial',
        speedLimitKmh: currentSpeedLimitKmh ?? -1,
        headingDeg: currentHeading,
        routePoints: const [],
        roadSegments: const [],
        latitude: currentPos.latitude,
        longitude: currentPos.longitude,
      );
      await _sendNavigationPackets(packets);
      return;
    }

    const Distance distCalc = Distance();
    if (routeCumulativeMeters.length != routePoints.length) {
      _resetRouteTracker();
    }
    final currentProgress = routeProgressM.clamp(0.0, routeCumulativeMeters.last);
    final closestIdx = _routeIndexAtProgress(currentProgress);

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

    // Measure progress continuously along the route polyline. Using the
    // nearest route vertex caused the displayed turn distance to jump whenever
    // the closest vertex changed, especially on long/uneven route segments.
    final routeCumulative = List<double>.filled(routePoints.length, 0.0);
    for (int i = 1; i < routePoints.length; i++) {
      routeCumulative[i] = routeCumulative[i - 1] +
          distCalc.as(LengthUnit.Meter, routePoints[i - 1], routePoints[i]);
    }

    double progressOnRoute(LatLng position) {
      if (routePoints.length < 2) return 0.0;
      const double metersPerLat = 111320.0;
      final double metersPerLon =
          metersPerLat * cos(position.latitude * pi / 180.0);
      double bestDistanceSquared = double.infinity;
      double bestProgress = 0.0;

      for (int i = 0; i < routePoints.length - 1; i++) {
        final a = routePoints[i];
        final b = routePoints[i + 1];
        final ax = (a.longitude - position.longitude) * metersPerLon;
        final ay = (a.latitude - position.latitude) * metersPerLat;
        final bx = (b.longitude - position.longitude) * metersPerLon;
        final by = (b.latitude - position.latitude) * metersPerLat;
        final vx = bx - ax, vy = by - ay;
        final lengthSquared = vx * vx + vy * vy;
        final t = lengthSquared < 1e-9
            ? 0.0
            : (-(ax * vx + ay * vy) / lengthSquared)
                .clamp(0.0, 1.0);
        final px = ax + t * vx, py = ay + t * vy;
        final distanceSquared = px * px + py * py;
        if (distanceSquared < bestDistanceSquared) {
          bestDistanceSquared = distanceSquared;
          final segmentLength = routeCumulative[i + 1] - routeCumulative[i];
          bestProgress = routeCumulative[i] + segmentLength * t;
        }
      }
      return bestProgress;
    }

    final currentProgress = routeProgressM;
    if (routeSteps.isNotEmpty) {
      Map<String, dynamic>? nextStep;
      double nextManeuverProgress = routeCumulative.last;

      for (final rawStep in routeSteps) {
        final step = Map<String, dynamic>.from(rawStep as Map);
        final maneuver = step['maneuver'];
        if (maneuver is! Map || maneuver['location'] is! List) continue;
        final loc = maneuver['location'] as List;
        if (loc.length < 2) continue;
        final maneuverPos = LatLng(
          (loc[1] as num).toDouble(),
          (loc[0] as num).toDouble(),
        );
        final progress = progressOnRoute(maneuverPos);
        if (progress > currentProgress + 3.0) {
          nextStep = step;
          nextManeuverProgress = progress;
          break;
        }
      }

      nextStep ??= Map<String, dynamic>.from(routeSteps.last as Map);
      final maneuver = nextStep['maneuver'] as Map? ?? const {};
      final modifier = maneuver['modifier']?.toString() ?? "";
      final type = maneuver['type']?.toString() ?? "";
      stepDistM = max(0, (nextManeuverProgress - currentProgress).round());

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

    // Quantise in the selected display unit (metres or yards), then
    // convert back to metres for the stable BLE protocol field.
    final displayStepDistM =
        _coarsenTurnDistance(stepDistM, unitSystem == 'imperial');

    final packets = _encodeNavigationPackets(
      distanceToTurnM: displayStepDistM,
      turnType: turnType,
      remainingKm: remMeters / 1000.0,
      speedKmh: isSimulating ? 54 : currentSpeedKmh.round(),
      imperial: unitSystem == 'imperial',
      speedLimitKmh: currentSpeedLimitKmh ?? -1,
      headingDeg: displayHeading,
      routePoints: pts,
      roadSegments: bgSegs,
      latitude: currentPos.latitude,
      longitude: currentPos.longitude,
    );

    // Chunks are sent in order with acknowledged writes. The S3 queues
    // each frame and swaps the road layer only after the complete set arrives.
    await _sendNavigationPackets(packets);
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

  List<List<int>> _encodeNavigationPackets({
    required int distanceToTurnM,
    required int turnType,
    required double remainingKm,
    required int speedKmh,
    required bool imperial,
    required int speedLimitKmh,
    required double headingDeg,
    required List<List<int>> routePoints,
    required List<List<int>> roadSegments,
    required double latitude,
    required double longitude,
  }) {
    const int roadsPerPacket = 30;
    const int headerSize = 28;
    final routeCount = min(routePoints.length, 10);
    final totalRoads = min(roadSegments.length, 90);
    final chunkCount = max(1, (totalRoads + roadsPerPacket - 1) ~/ roadsPerPacket);
    final packets = <List<int>>[];

    for (var chunkIndex = 0; chunkIndex < chunkCount; chunkIndex++) {
      final roadStart = chunkIndex * roadsPerPacket;
      final chunkRoadCount = min(roadsPerPacket, totalRoads - roadStart);
      final byteData = ByteData(headerSize + routeCount * 4 + chunkRoadCount * 9);
      byteData.setUint8(0, 0x47);
      byteData.setUint8(1, 0x50);
      byteData.setUint8(2, 0x58);
      byteData.setUint8(3, 0x4E);
      // Protocol v3 adds chunk index/count so the S3 can assemble a complete
      // road layer without showing a partially updated map.
      byteData.setUint8(4, 3);
      byteData.setUint16(5, distanceToTurnM.clamp(0, 65535).toInt(), Endian.little);
      byteData.setUint8(7, turnType.clamp(0, 3).toInt());
      byteData.setUint8(8, speedKmh.clamp(0, 255).toInt());
      byteData.setInt16(9, speedLimitKmh.clamp(-1, 32767).toInt(), Endian.little);
      byteData.setUint16(
        11,
        (remainingKm.isFinite ? remainingKm.clamp(0, 6553.5) * 10 : 0)
            .round().clamp(0, 65535).toInt(),
        Endian.little,
      );
      byteData.setUint16(
        13,
        (headingDeg.isFinite ? headingDeg.round() : 0).clamp(0, 359).toInt(),
        Endian.little,
      );
      byteData.setUint8(15, imperial ? 1 : 0);
      byteData.setUint8(16, routeCount);
      byteData.setUint8(17, chunkRoadCount);
      byteData.setInt32(18, (latitude * 10000000).round(), Endian.little);
      byteData.setInt32(22, (longitude * 10000000).round(), Endian.little);
      byteData.setUint8(26, chunkIndex);
      byteData.setUint8(27, chunkCount);

      var offset = headerSize;
      for (var i = 0; i < routeCount; i++) {
        byteData.setInt16(offset, routePoints[i][0].clamp(-205, 205).toInt(), Endian.little);
        byteData.setInt16(offset + 2, routePoints[i][1].clamp(-210, 160).toInt(), Endian.little);
        offset += 4;
      }
      for (var i = 0; i < chunkRoadCount; i++) {
        final segment = roadSegments[roadStart + i];
        byteData.setUint8(offset, segment[0].clamp(0, 3).toInt());
        byteData.setInt16(offset + 1, segment[1].clamp(-205, 205).toInt(), Endian.little);
        byteData.setInt16(offset + 3, segment[2].clamp(-210, 160).toInt(), Endian.little);
        byteData.setInt16(offset + 5, segment[3].clamp(-205, 205).toInt(), Endian.little);
        byteData.setInt16(offset + 7, segment[4].clamp(-210, 160).toInt(), Endian.little);
        offset += 9;
      }
      packets.add(byteData.buffer.asUint8List().toList(growable: false));
    }
    return packets;
  }

  List<List<int>> _projectBackgroundRoads({
    required LatLng userPos,
    required double headingDeg,
    required List<VectorRoadFeature> ways,
    double viewRadiusMeters = 210.0,
  }) {
    // Beeline-style context: retain only roads that physically connect to
    // the planned route. Nearby parallel streets are deliberately excluded.
    const double metersPerLat = 111320.0;
    final double metersPerLon =
        111320.0 * cos(userPos.latitude * pi / 180.0);
    final double headingRad = headingDeg * pi / 180.0;
    final cosH = cos(headingRad), sinH = sin(headingRad);
    final scale = 175.0 / viewRadiusMeters;
    const double connectionToleranceM = 8.0;
    const double parallelAngleCos = 0.906307787; // cos(25 degrees)

    // Limit route comparisons to segments whose bounding boxes touch the
    // visible map plus a small margin. This avoids scanning an entire long
    // route for every background-road segment.
    final routeXY = <(double, double)>[];
    for (final point in routePoints) {
      routeXY.add((
        (point.longitude - userPos.longitude) * metersPerLon,
        (point.latitude - userPos.latitude) * metersPerLat,
      ));
    }
    final routeSegments = <({double ax, double ay, double bx, double by})>[];
    const double routeMarginM = 270.0;
    for (var i = 0; i < routeXY.length - 1; i++) {
      final (ax, ay) = routeXY[i];
      final (bx, by) = routeXY[i + 1];
      if (max(ax.abs(), bx.abs()) > routeMarginM ||
          max(ay.abs(), by.abs()) > routeMarginM) {
        // Keep long segments that cross the local window; reject only when
        // both endpoints lie beyond the same side of the window.
        if ((ax > routeMarginM && bx > routeMarginM) ||
            (ax < -routeMarginM && bx < -routeMarginM) ||
            (ay > routeMarginM && by > routeMarginM) ||
            (ay < -routeMarginM && by < -routeMarginM)) {
          continue;
        }
      }
      routeSegments.add((ax: ax, ay: ay, bx: bx, by: by));
    }
    if (routeSegments.isEmpty) return const [];

    double pointSegmentDistance(
      double px, double py, double ax, double ay, double bx, double by,
    ) {
      final vx = bx - ax, vy = by - ay;
      final length2 = vx * vx + vy * vy;
      final t = length2 < 1e-9
          ? 0.0
          : (((px - ax) * vx + (py - ay) * vy) / length2)
              .clamp(0.0, 1.0);
      final ex = px - (ax + t * vx), ey = py - (ay + t * vy);
      return sqrt(ex * ex + ey * ey);
    }

    double cross(double x1, double y1, double x2, double y2) =>
        x1 * y2 - y1 * x2;

    // Returns the position along a side-road segment where it truly crosses
    // the route, or where a short T-junction gap closes. Null means unrelated.
    double? connectionPosition(double ax, double ay, double bx, double by) {
      final wx = bx - ax, wy = by - ay;
      final wayLength = sqrt(wx * wx + wy * wy);
      if (wayLength < 1e-6) return null;

      double? bestT;
      var bestRiderDistance = double.infinity;
      for (final route in routeSegments) {
        final rx = route.bx - route.ax, ry = route.by - route.ay;
        final denom = cross(wx, wy, rx, ry);
        if (denom.abs() >= 1e-9) {
          final qx = route.ax - ax, qy = route.ay - ay;
          final t = cross(qx, qy, rx, ry) / denom;
          final u = cross(qx, qy, wx, wy) / denom;
          if (t >= 0 && t <= 1 && u >= 0 && u <= 1) {
            final ix = ax + wx * t, iy = ay + wy * t;
            final riderDistance = sqrt(ix * ix + iy * iy);
            if (riderDistance < bestRiderDistance) {
              bestRiderDistance = riderDistance;
              bestT = t;
            }
            continue;
          }
        }

        // Vector data sometimes leaves a small gap at a T-junction. Only
        // bridge a close endpoint and reject nearly parallel neighbours.
        final startGap = pointSegmentDistance(
            ax, ay, route.ax, route.ay, route.bx, route.by);
        final endGap = pointSegmentDistance(
            bx, by, route.ax, route.ay, route.bx, route.by);
        final gap = min(startGap, endGap);
        if (gap > connectionToleranceM) continue;

        final routeLength = sqrt(rx * rx + ry * ry);
        if (routeLength < 1e-6) continue;
        final alignment = ((rx * wx + ry * wy) /
            (routeLength * wayLength)).abs();
        if (alignment >= parallelAngleCos) continue;

        final candidateT = startGap <= endGap ? 0.0 : 1.0;
        final candidateX = ax + wx * candidateT;
        final candidateY = ay + wy * candidateT;
        final riderDistance =
            sqrt(candidateX * candidateX + candidateY * candidateY);
        if (riderDistance < bestRiderDistance) {
          bestRiderDistance = riderDistance;
          bestT = candidateT;
        }
      }
      return bestT;
    }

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
      return [
        x1 + t0 * dx, y1 + t0 * dy,
        x1 + t1 * dx, y1 + t1 * dy,
      ];
    }

    final featureCandidates = <({
      double score,
      List<List<int>> segments,
    })>[];

    for (final way in ways) {
      if (way.points.length < 2) continue;
      final projected = way.points.map(project).toList(growable: false);
      final local = way.points.map((point) => (
        (point.longitude - userPos.longitude) * metersPerLon,
        (point.latitude - userPos.latitude) * metersPerLat,
      )).toList(growable: false);

      final visibleSegments = <List<int>>[];
      var minRiderDistance = double.infinity;
      var closestJunctionIndex = -1;
      var closestJunctionT = 0.0;
      var closestJunctionRiderDistance = double.infinity;

      for (var i = 0; i < way.points.length - 1; i++) {
        final (ax, ay) = local[i];
        final (bx, by) = local[i + 1];
        final riderDistance = pointSegmentDistance(0, 0, ax, ay, bx, by);
        final junctionT = connectionPosition(ax, ay, bx, by);
        if (junctionT != null) {
          final junctionX = ax + (bx - ax) * junctionT;
          final junctionY = ay + (by - ay) * junctionT;
          final junctionRiderDistance =
              sqrt(junctionX * junctionX + junctionY * junctionY);
          if (junctionRiderDistance < closestJunctionRiderDistance) {
            closestJunctionRiderDistance = junctionRiderDistance;
            closestJunctionIndex = i;
            closestJunctionT = junctionT;
          }
        }
        minRiderDistance = min(minRiderDistance, riderDistance);
        final a = projected[i], b = projected[i + 1];
        final line = clip(a[0], a[1], b[0], b[1]);
        if (line == null) continue;
        final dx = line[2] - line[0], dy = line[3] - line[1];
        if (dx * dx + dy * dy < 5.0) continue;
        visibleSegments.add([
          way.style,
          line[0].round(), line[1].round(),
          line[2].round(), line[3].round(),
        ]);
      }

      if (closestJunctionIndex < 0 || visibleSegments.isEmpty) continue;

      // Keep complete roundabouts: closed road geometries are intentional
      // loops and must not be cut down to a tiny junction stub.
      var totalWayLength = 0.0;
      final cumulative = List<double>.filled(local.length, 0.0);
      for (var i = 1; i < local.length; i++) {
        final dx = local[i].$1 - local[i - 1].$1;
        final dy = local[i].$2 - local[i - 1].$2;
        totalWayLength += sqrt(dx * dx + dy * dy);
        cumulative[i] = totalWayLength;
      }
      final firstLastDx = local.first.$1 - local.last.$1;
      final firstLastDy = local.first.$2 - local.last.$2;
      final isRoundabout = totalWayLength >= 15.0 &&
          sqrt(firstLastDx * firstLastDx + firstLastDy * firstLastDy) <= 12.0;

      List<List<int>> selectedForRoad;
      if (isRoundabout) {
        selectedForRoad = List<List<int>>.of(visibleSegments);
      } else {
        // Keep up to 30 screen pixels of road extending OUT from the
        // junction on each available arm. The previous +/-15px centred stub
        // made perpendicular side roads look like railway sleepers across
        // the route. A T-junction naturally gets one 30px arm; a crossing
        // gets up to 30px on both sides.
        final junctionIndex = closestJunctionIndex.clamp(0, projected.length - 2);
        final screenCumulative = List<double>.filled(projected.length, 0.0);
        for (var i = 1; i < projected.length; i++) {
          final dx = projected[i][0] - projected[i - 1][0];
          final dy = projected[i][1] - projected[i - 1][1];
          screenCumulative[i] = screenCumulative[i - 1] + sqrt(dx * dx + dy * dy);
        }
        final junctionSegmentLength =
            screenCumulative[junctionIndex + 1] - screenCumulative[junctionIndex];
        final junctionScreenChainage = screenCumulative[junctionIndex] +
            junctionSegmentLength * closestJunctionT;

        List<double> pointAtScreenDistance(double distance) {
          for (var i = 0; i < projected.length - 1; i++) {
            if (distance <= screenCumulative[i + 1] || i == projected.length - 2) {
              final length = screenCumulative[i + 1] - screenCumulative[i];
              final t = length < 1e-9
                  ? 0.0
                  : ((distance - screenCumulative[i]) / length).clamp(0.0, 1.0);
              return [
                projected[i][0] + (projected[i + 1][0] - projected[i][0]) * t,
                projected[i][1] + (projected[i + 1][1] - projected[i][1]) * t,
              ];
            }
          }
          return projected.last;
        }

        // Build each arm separately so the junction itself is the inner
        // endpoint, rather than drawing a short bar through the main route.
        final clippedRoadArms = <List<List<double>>>[];
        final before = <List<double>>[
          pointAtScreenDistance(junctionScreenChainage),
        ];
        for (var i = junctionIndex; i >= 0; i--) {
          if (screenCumulative[i] < junctionScreenChainage &&
              screenCumulative[i] > junctionScreenChainage - 30.0) {
            before.add(projected[i]);
          }
        }
        final beforeEnd = pointAtScreenDistance(
            max(0.0, junctionScreenChainage - 30.0));
        if ((before.last[0] - beforeEnd[0]).abs() > 0.01 ||
            (before.last[1] - beforeEnd[1]).abs() > 0.01) {
          before.add(beforeEnd);
        }
        if (before.length >= 2) clippedRoadArms.add(before);

        final after = <List<double>>[
          pointAtScreenDistance(junctionScreenChainage),
        ];
        for (var i = junctionIndex + 1; i < projected.length; i++) {
          if (screenCumulative[i] > junctionScreenChainage &&
              screenCumulative[i] < junctionScreenChainage + 30.0) {
            after.add(projected[i]);
          }
        }
        final afterEnd = pointAtScreenDistance(
            min(screenCumulative.last, junctionScreenChainage + 30.0));
        if ((after.last[0] - afterEnd[0]).abs() > 0.01 ||
            (after.last[1] - afterEnd[1]).abs() > 0.01) {
          after.add(afterEnd);
        }
        if (after.length >= 2) clippedRoadArms.add(after);

        selectedForRoad = [];
        for (final clippedRoad in clippedRoadArms) {
          for (var i = 0; i < clippedRoad.length - 1; i++) {
            final a = clippedRoad[i], b = clippedRoad[i + 1];
            final line = clip(a[0], a[1], b[0], b[1]);
            if (line == null) continue;
            final dx = line[2] - line[0], dy = line[3] - line[1];
            if (dx * dx + dy * dy < 5.0) continue;
            selectedForRoad.add([
              way.style,
              line[0].round(), line[1].round(),
              line[2].round(), line[3].round(),
            ]);
          }
        }
      }
      if (selectedForRoad.isEmpty) continue;
      featureCandidates.add((
        score: minRiderDistance - way.style * 8.0,
        segments: selectedForRoad,
      ));
    }

    featureCandidates.sort((a, b) => a.score.compareTo(b.score));
    final selected = <List<int>>[];
    final seen = <String>{};
    for (final feature in featureCandidates) {
      for (final segment in feature.segments) {
        if (!seen.add(segment.join(','))) continue;
        selected.add(segment);
        if (selected.length >= 90) return selected;
      }
    }
    return selected;
  }
}