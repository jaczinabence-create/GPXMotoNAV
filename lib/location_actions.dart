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

  Future<void> _fetchSpeedLimitIfNeeded(LatLng center) async {
    final now = DateTime.now();
    if (lastSpeedLimitFetch != null &&
        now.difference(lastSpeedLimitFetch!).inSeconds < 25) return;
    if (lastSpeedLimitPosition != null) {
      const Distance distance = Distance();
      if (distance.as(LengthUnit.Meter, lastSpeedLimitPosition!, center) < 45) return;
    }
    lastSpeedLimitFetch = now;
    lastSpeedLimitPosition = center;
    // Request road geometry, not way-centres: the centre of a long road can be
    // hundreds of metres away from the rider even when the road is adjacent.
    final query = '[out:json][timeout:8];'
        'way(around:70,${center.latitude},${center.longitude})'
        '["highway"]["maxspeed"];out geom;';
    final endpoints = [
      'https://overpass-api.de/api/interpreter',
      'https://overpass.kumi.systems/api/interpreter',
    ];
    try {
      for (final endpoint in endpoints) {
        try {
          final response = await http.post(Uri.parse(endpoint),
            headers: {'Content-Type': 'application/x-www-form-urlencoded'},
            body: {'data': query}).timeout(const Duration(seconds: 7));
          if (response.statusCode != 200) continue;
          final data = jsonDecode(response.body);
          final elements = data['elements'] as List? ?? [];
          if (elements.isEmpty) continue;
          double nearest = double.infinity;
          int? foundLimit;
          final metersPerLat = 111320.0;
          final metersPerLon = 111320.0 * cos(center.latitude * pi / 180.0);
          double distanceToSegmentMeters(double ax, double ay, double bx, double by) {
            final vx = bx - ax, vy = by - ay;
            final lengthSquared = vx * vx + vy * vy;
            final t = lengthSquared <= 1e-9
                ? 0.0
                : (-(ax * vx + ay * vy) / lengthSquared).clamp(0.0, 1.0);
            final px = ax + t * vx, py = ay + t * vy;
            return sqrt(px * px + py * py);
          }
          for (final element in elements) {
            final tags = element['tags'] as Map?;
            final raw = tags?['maxspeed']?.toString();
            final geometry = element['geometry'] as List? ?? [];
            if (raw == null || geometry.isEmpty) continue;
            final match = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(raw);
            if (match == null) continue;
            double value = double.parse(match.group(1)!);
            if (raw.toLowerCase().contains('mph')) value *= 1.609344;
            for (var i = 0; i < geometry.length - 1; i++) {
              final a = geometry[i], b = geometry[i + 1];
              final ax = ((a['lon'] as num).toDouble() - center.longitude) * metersPerLon;
              final ay = ((a['lat'] as num).toDouble() - center.latitude) * metersPerLat;
              final bx = ((b['lon'] as num).toDouble() - center.longitude) * metersPerLon;
              final by = ((b['lat'] as num).toDouble() - center.latitude) * metersPerLat;
              final meters = distanceToSegmentMeters(ax, ay, bx, by);
              if (meters < nearest) {
                nearest = meters;
                foundLimit = value.round();
              }
            }
          }
          if (nearest > 70) foundLimit = null;
          if (mounted && currentSpeedLimitKmh != foundLimit) {
            setState(() => currentSpeedLimitKmh = foundLimit);
            _updateNavigationAndSend();
          }
          return;
        } catch (_) {}
      }
    } catch (_) {}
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
        '[out:json][timeout:8];way(around:450,${center.latitude},${center.longitude})["highway"]["highway"!~"footway|path|steps|cycleway|pedestrian"];out geom;';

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
              .timeout(const Duration(seconds: 5));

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
