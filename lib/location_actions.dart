part of 'main.dart';

extension _LocationActions on _MotoNavScreenState {
  Future<void> _initPermissionsAndLocation() async {
    await [
      Permission.location,
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
    ].request();

    Position? initialPosition;
    try {
      initialPosition = await Geolocator.getCurrentPosition();
    } catch (_) {
      try {
        initialPosition = await Geolocator.getLastKnownPosition();
      } catch (_) {}
    }
    if (!mounted) return;
    final hasInitialFix = initialPosition != null &&
        initialPosition.latitude.isFinite &&
        initialPosition.longitude.isFinite &&
        initialPosition.accuracy.isFinite &&
        initialPosition.accuracy <= 40;
    if (hasInitialFix) {
      final pos = initialPosition!;
      currentPos = LatLng(pos.latitude, pos.longitude);
      _lastAcceptedGpsPosition = currentPos;
      _lastAcceptedGpsTime = DateTime.now();
      _lastAcceptedGpsSpeed = max(0.0, pos.speed);
      _lastAcceptedGpsAccuracy = pos.accuracy;
      mapController.move(currentPos, 15.0);
      _fetchNearbyRoadsIfNeeded(currentPos);
      _fetchSpeedLimitIfNeeded(currentPos);
    } else {
      debugPrint('GPXMotoNAV: waiting for a usable GPS fix; using UK overview centre');
    }
    _refreshMapTheme();
    setState(() {});

    positionStream = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 1,
      ),
    ).listen((Position pos) {
      if (!isSimulating) {
        // Reject invalid or very inaccurate fixes before they can jump the
        // route cursor, fetch a different road neighbourhood, or rotate the map.
        if (!pos.latitude.isFinite || !pos.longitude.isFinite ||
            pos.latitude < -90 || pos.latitude > 90 ||
            pos.longitude < -180 || pos.longitude > 180 ||
            !pos.accuracy.isFinite || pos.accuracy <= 0 || pos.accuracy > 40 ||
            !pos.speed.isFinite || pos.speed < 0 || pos.speed > 100) {
          debugPrint('GPXMotoNAV: ignoring poor GPS fix (' + pos.accuracy.toString() + ' m)');
          return;
        }
        final candidate = LatLng(pos.latitude, pos.longitude);
        final now = DateTime.now();
        if (_lastAcceptedGpsPosition != null && _lastAcceptedGpsTime != null) {
          final elapsed = max(0.1,
              now.difference(_lastAcceptedGpsTime!).inMilliseconds / 1000.0);
          final moved = const Distance().as(
              LengthUnit.Meter, _lastAcceptedGpsPosition!, candidate);
          final expectedSpeed = max(pos.speed, _lastAcceptedGpsSpeed);
          final plausible = max(45.0, expectedSpeed * elapsed +
              (pos.accuracy + _lastAcceptedGpsAccuracy) * 0.65 + 18.0);
          final impliedSpeed = moved / elapsed;
          if (moved > plausible || impliedSpeed > max(65.0, expectedSpeed + 22.0)) {
            debugPrint('GPXMotoNAV: rejecting GPS jump (' + moved.toStringAsFixed(0) + ' m)');
            return;
          }
        }
        _lastAcceptedGpsPosition = candidate;
        _lastAcceptedGpsTime = now;
        _lastAcceptedGpsSpeed = max(0.0, pos.speed);
        _lastAcceptedGpsAccuracy = pos.accuracy;
        setState(() {
          currentPos = candidate;
          hasValidGpsHeading =
              pos.speed >= 1.5 && pos.heading >= 0 && pos.heading <= 360;
          if (hasValidGpsHeading) currentHeading = pos.heading;
          currentSpeedKmh = max(0.0, pos.speed * 3.6);
        });
        lastDeadReckonAt = null;
        _updateRouteProgressFromFix(
          position: candidate,
          speedMps: max(0.0, pos.speed),
          headingDeg: hasValidGpsHeading ? pos.heading : _headingAtRouteProgress(routeProgressM),
          accuracyM: pos.accuracy,
          timestamp: now,
        );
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

    final match = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(value);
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
      // A missing maxspeed result is not proof that the road's limit ended:
      // OSM coverage and Overpass responses can be incomplete between nearby
      // lookups. Keep the last confirmed value instead of making the display
      // blink to "—". A newly matched, confirmed limit still replaces it.
      if (mounted && foundLimit != null &&
          currentSpeedLimitKmh != foundLimit) {
        setState(() => currentSpeedLimitKmh = foundLimit);
        _updateNavigationAndSend();
      }
    }
  }

  Future<List<VectorRoadFeature>> _fetchNearbyRoadsFromOverpass(LatLng center) async {
    // Reliable fallback when vector tiles are unavailable or their road layer
    // cannot be decoded. The screen only needs geometry within ~210 m.
    final query = '[out:json][timeout:15];'
        'way(around:650,${center.latitude},${center.longitude})'
        '["highway"];out tags geom;';
    const endpoints = [
      'https://overpass-api.de/api/interpreter',
      'https://overpass.kumi.systems/api/interpreter',
      'https://maps.mail.ru/osm/tools/overpass/api/interpreter',
    ];
    for (final endpoint in endpoints) {
      try {
        final response = await http.post(
          Uri.parse(endpoint),
          headers: {'Content-Type': 'application/x-www-form-urlencoded'},
          body: {'data': query},
        ).timeout(const Duration(seconds: 18));
        if (response.statusCode != 200) continue;
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final elements = data['elements'] as List? ?? const [];
        final roads = <VectorRoadFeature>[];
        for (final element in elements) {
          if (element is! Map) continue;
          final tags = element['tags'] as Map?;
          final highway = tags?['highway']?.toString() ?? '';
          var style = 0;
          if (highway == 'motorway' || highway == 'motorway_link' ||
              highway == 'trunk' || highway == 'trunk_link') {
            style = 3;
          } else if (highway == 'primary' || highway == 'primary_link') {
            style = 2;
          } else if (highway == 'secondary' || highway == 'secondary_link' ||
              highway == 'tertiary' || highway == 'tertiary_link' ||
              highway == 'unclassified') {
            style = 1;
          } else if (!const {
            'residential', 'service', 'living_street', 'road', 'track',
            'pedestrian', 'footway', 'path', 'cycleway'
          }.contains(highway)) {
            continue;
          }
          final geometry = element['geometry'] as List? ?? const [];
          final points = <LatLng>[];
          for (final point in geometry) {
            if (point is! Map || point['lat'] is! num || point['lon'] is! num) continue;
            points.add(LatLng(
              (point['lat'] as num).toDouble(),
              (point['lon'] as num).toDouble(),
            ));
          }
          if (points.length >= 2) {
            roads.add(VectorRoadFeature(
              points: points,
              style: style,
              id: 'overpass-${element['id'] ?? roads.length}',
            ));
          }
        }
        debugPrint('GPXMotoNAV Overpass fallback: ${roads.length} nearby roads');
        if (roads.isNotEmpty) return roads;
      } catch (error) {
        debugPrint('GPXMotoNAV Overpass fallback failed: $error');
      }
    }
    return const [];
  }

  Future<void> _fetchNearbyRoadsIfNeeded(LatLng center) async {
    // If GPS moves while a tile request is in flight, invalidate that request's
    // result and schedule a fresh snapshot for the latest accepted position.
    if (isFetchingWays) {
      // Keep the in-flight tile request alive. GPS callbacks arrive much more
      // frequently than vector tiles can download; incrementing the generation
      // here invalidated every request before it could ever be accepted.
      // The completed snapshot is still checked against the latest GPS fix
      // below, and a fresh request is scheduled if the bike moved too far.
      return;
    }
    if (lastWaysFetchPos != null) {
      const Distance d = Distance();
      final moved = d.as(LengthUnit.Meter, lastWaysFetchPos!, center);
      if (moved < 180.0 &&
          (cachedNearbyRoads.isNotEmpty ||
           (lastWaysFetchAt != null &&
            DateTime.now().difference(lastWaysFetchAt!).inSeconds < 20))) {
        return;
      }
    }

    isFetchingWays = true;
    final fetchGeneration = ++roadFetchGeneration;
    lastWaysFetchPos = center;
    lastWaysFetchAt = DateTime.now();
    try {
      // Load the complete nearby road network. Do not crop road geometry into
      // artificial arms; the display projection handles the visible viewport.
      var roads = await vectorRoadTileEngine.loadAround(center, tileRadius: 1);
      if (roads.isEmpty) {
        debugPrint('GPXMotoNAV: vector tiles returned no roads; trying Overpass fallback');
        roads = await _fetchNearbyRoadsFromOverpass(center);
      }
      const Distance distance = Distance();
      final stillNearRequestedFix = distance.as(
        LengthUnit.Meter, center, currentPos) <= 300.0;
      if (roads.isNotEmpty && mounted &&
          fetchGeneration == roadFetchGeneration && stillNearRequestedFix) {
        cachedNearbyRoads = roads;
        debugPrint('GPXMotoNAV: atomically accepted ${roads.length} nearby road features');
        _updateNavigationAndSend();
      }
    } catch (error) {
      debugPrint('GPXMotoNAV nearby road fetch failed: $error');
      try {
        final roads = await _fetchNearbyRoadsFromOverpass(center);
        const Distance distance = Distance();
        final stillNearRequestedFix = distance.as(
          LengthUnit.Meter, center, currentPos) <= 300.0;
        if (roads.isNotEmpty && mounted &&
            fetchGeneration == roadFetchGeneration && stillNearRequestedFix) {
          cachedNearbyRoads = roads;
          debugPrint('GPXMotoNAV: atomically accepted ${roads.length} fallback road features');
          _updateNavigationAndSend();
        }
      } catch (fallbackError) {
        debugPrint('GPXMotoNAV fallback error: $fallbackError');
      }
    } finally {
      isFetchingWays = false;
      if (mounted && fetchGeneration != roadFetchGeneration) {
        _fetchNearbyRoadsIfNeeded(currentPos);
      }
    }
  }
}
