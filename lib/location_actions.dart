part of 'main.dart';

extension _LocationActions on _MotoNavScreenState {
  Future<void> _initPermissionsAndLocation() async {
    await [
      Permission.location,
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
    ].request();

    try {
      Position pos = await Geolocator.getCurrentPosition();
      setState(() {
        currentPos = LatLng(pos.latitude, pos.longitude);
      });
      mapController.move(currentPos, 15.0);
      _refreshMapTheme();
      _fetchNearbyRoadsIfNeeded(currentPos);
      _fetchSpeedLimitIfNeeded(currentPos);
    } catch (_) {}

    positionStream = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 1,
      ),
    ).listen((Position pos) {
      if (!isSimulating) {
        setState(() {
          currentPos = LatLng(pos.latitude, pos.longitude);
          hasValidGpsHeading =
              pos.speed >= 1.5 && pos.heading >= 0 && pos.heading <= 360;
          if (hasValidGpsHeading) currentHeading = pos.heading;
          currentSpeedKmh = max(0.0, pos.speed * 3.6);
        });
        _updateGpsTelemetry(pos);
        _recordTripPosition(pos);
        _fetchNearbyRoadsIfNeeded(currentPos);
        _fetchSpeedLimitIfNeeded(currentPos);
        if (destinationPos != null && Geolocator.distanceBetween(
            currentPos.latitude, currentPos.longitude,
            destinationPos!.latitude, destinationPos!.longitude) < 35) {
          _finishTripRecording(endLabel: destinationName);
        }
        _updateNavigationAndSend();
      }
    });
  }

  int? _parseUkMaxspeed(String raw) {
    final value = raw.trim().toLowerCase();
    if (value.isEmpty || value == 'none' || value == 'signals' ||
        value == 'variable' || value == 'walk') return null;

    // OpenStreetMap's UK implicit-limit values are not numeric strings.
    const ukMph = <String, double>{
      'gb:nsl_single': 60,
      'gb:nsl_dual': 70,
      'gb:motorway': 70,
      'gb:urban': 30,
      'gb:living_street': 20,
      'gb:zone20': 20,
      'gb:zone30': 30,
      'gb:zone40': 40,
    };
    if (ukMph.containsKey(value)) {
      return (ukMph[value]! * 1.609344).round();
    }

    final match = RegExp(r'(\\d+(?:\\.\\d+)?)').firstMatch(value);
    if (match == null) return null;
    final number = double.tryParse(match.group(1)!);
    if (number == null || !number.isFinite || number <= 0) return null;
    if (value.contains('km/h') || value.contains('kph')) return number.round();
    // OSM maxspeed values without a unit are interpreted using the local
    // jurisdiction; in the UK the conventional unit is miles per hour.
    return (number * 1.609344).round();
  }

  Future<void> _fetchSpeedLimitIfNeeded(LatLng center, {bool force = false}) async {
    final now = DateTime.now();
    if (!force && lastSpeedLimitFetch != null &&
        now.difference(lastSpeedLimitFetch!).inSeconds < 20) return;
    if (!force && lastSpeedLimitPosition != null) {
      const Distance distance = Distance();
      if (distance.as(LengthUnit.Meter, lastSpeedLimitPosition!, center) < 35) return;
    }
    lastSpeedLimitFetch = now;
    lastSpeedLimitPosition = center;

    final query = '[out:json][timeout:12];'
        'way(around:90,${center.latitude},${center.longitude})'
        '["highway"]["maxspeed"];out tags geom;';
    final endpoints = [
      'https://overpass-api.de/api/interpreter',
      'https://overpass.kumi.systems/api/interpreter',
      'https://maps.mail.ru/osm/tools/overpass/api/interpreter',
    ];
    bool receivedValidResponse = false;
    int? foundLimit;
    try {
      for (final endpoint in endpoints) {
        try {
          final response = await http.post(Uri.parse(endpoint),
            headers: {'Content-Type': 'application/x-www-form-urlencoded'},
            body: {'data': query}).timeout(const Duration(seconds: 13));
          if (response.statusCode != 200) continue;
          final data = jsonDecode(response.body);
          final elements = data['elements'] as List? ?? [];
          receivedValidResponse = true;

          double nearestScore = double.infinity;
          final metersPerLat = 111320.0;
          final metersPerLon = 111320.0 * cos(center.latitude * pi / 180.0);
          double distanceToSegment(double ax, double ay, double bx, double by) {
            final vx = bx - ax, vy = by - ay;
            final lengthSquared = vx * vx + vy * vy;
            final t = lengthSquared <= 1e-9
                ? 0.0
                : (-(ax * vx + ay * vy) / lengthSquared).clamp(0.0, 1.0);
            return sqrt(pow(ax + t * vx, 2) + pow(ay + t * vy, 2));
          }

          double? expectedHeading;
          if (isSimulating || (hasValidGpsHeading && currentSpeedKmh >= 5)) {
            expectedHeading = currentHeading;
          } else if (routePoints.length > 1) {
            int nearestIndex = 0;
            double nearestPoint = double.infinity;
            const Distance d = Distance();
            for (var i = 0; i < routePoints.length; i++) {
              final value = d.as(LengthUnit.Meter, center, routePoints[i]);
              if (value < nearestPoint) {
                nearestPoint = value;
                nearestIndex = i;
              }
            }
            expectedHeading = d.bearing(routePoints[nearestIndex],
                routePoints[min(nearestIndex + 1, routePoints.length - 1)]);
          }

          for (final element in elements) {
            final tags = element['tags'] as Map?;
            final raw = tags?['maxspeed']?.toString();
            if (raw == null) continue;
            final limit = _parseUkMaxspeed(raw);
            if (limit == null) continue;
            final geometry = element['geometry'] as List? ?? [];
            for (var i = 0; i < geometry.length - 1; i++) {
              final a = geometry[i], b = geometry[i + 1];
              final ax = ((a['lon'] as num).toDouble() - center.longitude) * metersPerLon;
              final ay = ((a['lat'] as num).toDouble() - center.latitude) * metersPerLat;
              final bx = ((b['lon'] as num).toDouble() - center.longitude) * metersPerLon;
              final by = ((b['lat'] as num).toDouble() - center.latitude) * metersPerLat;
              final meters = distanceToSegment(ax, ay, bx, by);
              var score = meters;
              if (expectedHeading != null) {
                final segmentHeading = const Distance().bearing(
                  LatLng((a['lat'] as num).toDouble(), (a['lon'] as num).toDouble()),
                  LatLng((b['lat'] as num).toDouble(), (b['lon'] as num).toDouble()));
                final rawDiff = (segmentHeading - expectedHeading).abs() % 360;
                final angleDiff = min(rawDiff, 360 - rawDiff);
                final undirectedDiff = min(angleDiff, 180 - angleDiff);
                score += undirectedDiff * 0.8;
              }
              if (meters <= 90 && score < nearestScore) {
                nearestScore = score;
                foundLimit = limit;
              }
            }
          }
          break;
        } catch (_) {}
      }
    } finally {
      // Clear stale limits after a successful lookup with no mapped value.
      // On a total network failure, keep the previous value only briefly.
      if (mounted && (receivedValidResponse ||
          (lastSpeedLimitFetch != null &&
           DateTime.now().difference(lastSpeedLimitFetch!).inSeconds > 45))) {
        if (currentSpeedLimitKmh != foundLimit) {
          setState(() => currentSpeedLimitKmh = foundLimit);
          _updateNavigationAndSend();
        }
      }
    }
  }

  Future<void> _fetchNearbyRoadsIfNeeded(LatLng center) async {
    if (isFetchingWays) return;
    if (lastWaysFetchPos != null) {
      const Distance d = Distance();
      if (d.as(LengthUnit.Meter, lastWaysFetchPos!, center) < 90.0) {
        // Retry failed/empty Overpass responses after 15 seconds; otherwise
        // keep the cached geometry until the rider has moved far enough.
        if (cachedNearbyWays.isNotEmpty ||
            (lastWaysFetchAt != null &&
             DateTime.now().difference(lastWaysFetchAt!).inSeconds < 15)) return;
      }
    }

    isFetchingWays = true;
    lastWaysFetchPos = center;
    lastWaysFetchAt = DateTime.now();

    final query =
        '[out:json][timeout:12];way(around:450,${center.latitude},${center.longitude})["highway"]["highway"!~"footway|path|steps|cycleway|pedestrian"];out geom;';

    final endpoints = [
      "https://overpass-api.de/api/interpreter",
      "https://overpass.kumi.systems/api/interpreter",
      "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
    ];

    try {
      for (final base in endpoints) {
        try {
          final res = await http
              .post(
                Uri.parse(base),
                headers: {"Content-Type": "application/x-www-form-urlencoded"},
                body: {"data": query},
              )
              .timeout(const Duration(seconds: 13));

          if (res.statusCode == 200) {
            final data = jsonDecode(res.body);
            final elements = data['elements'] as List? ?? [];
            List<List<LatLng>> ways = [];

            for (var el in elements) {
              if (el['geometry'] != null) {
                List<LatLng> pts = [];
                for (var g in el['geometry']) {
                  pts.add(LatLng(
                      (g['lat'] as num).toDouble(),
                      (g['lon'] as num).toDouble()));
                }
                if (pts.length >= 2) ways.add(pts);
              }
            }

            cachedNearbyWays = ways;
            _updateNavigationAndSend();
            if (ways.isNotEmpty) break;
          }
        } catch (_) {}
      }
    } finally {
      isFetchingWays = false;
    }
  }
}
