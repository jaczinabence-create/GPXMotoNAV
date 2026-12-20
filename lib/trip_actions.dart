part of 'main.dart';

const String _tripHistoryKey = 'saved_trips_v1';

extension _TripActions on _MotoNavScreenState {

  Future<void> _loadTripHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_tripHistoryKey);
    if (raw == null || !mounted) return;
    try {
      final decoded = jsonDecode(raw) as List;
      final loadedTrips = decoded
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .take(30)
          .toList();
      setState(() {
        savedTrips = loadedTrips;
      });
      // Older trip records may contain coordinate labels from a failed or
      // unavailable reverse-geocoding request. Retry those lookups on load.
      _refreshSavedTripLabels();
    } catch (_) {}
  }

  bool _isCoordinateTripLabel(dynamic value) {
    final label = value?.toString().trim() ?? '';
    return RegExp(r'^-?\d{1,3}\.\d+\s*,\s*-?\d{1,3}\.\d+ await _finishTripRecording();
    final now = DateTime.now();
    _resetTripAnalytics();
    setState(() {
      isRecordingTrip = true;
      tripStartedAt = now;
      tripStartPosition = currentPos;
      activeTripPoints = [
        {'lat': currentPos.latitude, 'lon': currentPos.longitude, 'time': now.toIso8601String()}
      ];
    });
    tripSaveTimer?.cancel();
    tripSaveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      _persistActiveTrip();
    });
    await _persistActiveTrip();
  }

  void _recordTripPosition(Position position) {
    _recordTripPoint(
      LatLng(position.latitude, position.longitude),
      speedKmh: max(0.0, position.speed * 3.6),
      timestamp: position.timestamp,
    );
  }

  void _recordTripPoint(LatLng point, {double speedKmh = 0, DateTime? timestamp}) {
    if (!isRecordingTrip) return;
    if (activeTripPoints.isNotEmpty) {
      final last = activeTripPoints.last;
      final meters = Geolocator.distanceBetween(
        (last['lat'] as num).toDouble(), (last['lon'] as num).toDouble(),
        point.latitude, point.longitude,
      );
      if (meters < 8 && !tripGapPending) return;
    }
    activeTripPoints.add({
      'lat': point.latitude,
      'lon': point.longitude,
      'time': (timestamp ?? DateTime.now()).toIso8601String(),
      'speedKmh': max(0.0, speedKmh),
      if (tripGapPending) 'gapBefore': true,
      if (imuOnline) ...{
        'imuLeanDeg': imuLeanAngleDeg,
        'imuCalibrated': imuCalibrated,
        'imuAxG': imuAx, 'imuAyG': imuAy, 'imuAzG': imuAz,
        'imuGxDps': imuGx, 'imuGyDps': imuGy, 'imuGzDps': imuGz,
      },
    });
    tripGapPending = false;
    if (activeTripPoints.length % 5 == 0) _persistActiveTrip();
  }

  Future<void> _persistActiveTrip() async {
    if (!isRecordingTrip || tripStartedAt == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('active_trip_v1', jsonEncode({
      'startedAt': tripStartedAt!.toIso8601String(),
      'startLat': tripStartPosition?.latitude,
      'startLon': tripStartPosition?.longitude,
      'destination': destinationName,
      'analytics': _tripAnalyticsMap(),
      'points': activeTripPoints,
    }));
  }

  Future<String> _tripLocationLabel(LatLng? point) async {
    if (point == null) return 'GPS';
    final fallback = '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}';
    try {
      final uri = Uri.https('photon.komoot.io', '/reverse', {
        'lat': point.latitude.toString(),
        'lon': point.longitude.toString(),
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) return fallback;
      final data = jsonDecode(response.body);
      final features = data['features'] as List? ?? [];
      if (features.isEmpty) return fallback;
      final props = Map<String, dynamic>.from(features.first['properties'] as Map? ?? {});
      final street = (props['street'] ?? props['name'] ?? '').toString().trim();
      final house = (props['housenumber'] ?? '').toString().trim();
      final city = (props['city'] ?? props['town'] ?? props['village'] ?? props['district'] ?? '').toString().trim();
      final postcode = (props['postcode'] ?? '').toString().trim();
      final parts = <String>[
        if (street.isNotEmpty) (house.isNotEmpty ? '$street $house' : street),
        if (city.isNotEmpty && city != street) city,
        if (postcode.isNotEmpty) postcode,
      ];
      return parts.isEmpty ? fallback : parts.join(', ');
    } catch (_) {
      return fallback;
    }
  }

  Future<void> _finishTripRecording({String? endLabel}) async {
    if (!isRecordingTrip || tripStartedAt == null) return;
    tripSaveTimer?.cancel();
    final points = List<Map<String, dynamic>>.from(activeTripPoints);
    if (points.isEmpty) return;
    final started = tripStartedAt!;
    final ended = DateTime.now();
    double distanceMeters = 0;
    double maxSpeed = 0;
    for (int i = 0; i < points.length; i++) {
      final speed = (points[i]['speedKmh'] as num?)?.toDouble() ?? 0;
      if (speed > maxSpeed) maxSpeed = speed;
      if (i > 0) {
        if (points[i]['gapBefore'] != true) distanceMeters += Geolocator.distanceBetween(
          (points[i - 1]['lat'] as num).toDouble(),
          (points[i - 1]['lon'] as num).toDouble(),
          (points[i]['lat'] as num).toDouble(),
          (points[i]['lon'] as num).toDouble(),
        );
      }
    }
    if (tripStopStartedAt != null) {
      final stopped = ended.difference(tripStopStartedAt!).inSeconds;
      if (stopped >= 5) { tripStopCount++; tripStoppedSeconds += stopped; }
      tripStopStartedAt = null;
    }
    final seconds = max(1, ended.difference(started).inSeconds);
    final startLabel = await _tripLocationLabel(tripStartPosition);
    final finishLabel = endLabel ?? await _tripLocationLabel(currentPos);
    final trip = <String, dynamic>{
      'startedAt': started.toIso8601String(),
      'endedAt': ended.toIso8601String(),
      'startLat': tripStartPosition?.latitude,
      'startLon': tripStartPosition?.longitude,
      'endLat': currentPos.latitude,
      'endLon': currentPos.longitude,
      'startLabel': startLabel,
      'endLabel': finishLabel,
      'distanceKm': distanceMeters / 1000,
      'durationSeconds': seconds,
      'averageKmh': distanceMeters / seconds * 3.6,
      'maxSpeedKmh': maxSpeed,
      'analytics': _tripAnalyticsMap(),
      'points': points,
    };
    final updated = [trip, ...savedTrips];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tripHistoryKey, jsonEncode(updated.take(30).toList()));
    await prefs.remove('active_trip_v1');
    if (!mounted) return;
    setState(() {
      savedTrips = updated.take(30).toList();
      isRecordingTrip = false;
      tripStartedAt = null;
      tripStartPosition = null;
      activeTripPoints = [];
    });
  }

  Widget _buildTripHistoryPage() {
    final isHu = lang == 'hu';
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                RacingPageHeader(
                  eyebrow: 'GPX / RIDE LOG',
                  title: isHu ? 'Megtett utak' : 'Recorded trips',
                  subtitle: isHu ? 'Menetek és útvonalak' : 'Your rides and routes',
                ),
                if (isRecordingTrip)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(18, 0, 18, 10),
                    child: Chip(
                      avatar: Icon(Icons.fiber_manual_record, color: Colors.red, size: 13),
                      label: Text('RECORDING'),
                      backgroundColor: Color(0xFF302126),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: savedTrips.isEmpty
              ? Center(child: Text(isHu ? 'Még nincs elmentett út. Indíts egy navigációt, és automatikusan rögzítjük.' :
                  'No saved trips yet. Start navigation and recording begins automatically.',
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60)))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: savedTrips.length,
                  itemBuilder: (context, index) {
                    final trip = savedTrips[index];
                    final start = DateTime.tryParse(trip['startedAt']?.toString() ?? '');
                    final end = DateTime.tryParse(trip['endedAt']?.toString() ?? '');
                    final km = (trip['distanceKm'] as num?)?.toDouble() ?? 0;
                    final duration = (trip['durationSeconds'] as num?)?.toInt() ?? 0;
                    final distText = _formatDistance(km);
                    final avg = (trip['averageKmh'] as num?)?.toDouble() ?? 0;
                    return Card(
                      color: racingPanel,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: racingBorder)),
                      child: ListTile(
                        leading: const CircleAvatar(backgroundColor: Color(0xFF29251A),
                          child: Icon(Icons.motorcycle, color: Color(0xFFD4AF37))),
                        title: Text('${trip['startLabel'] ?? 'Start'} → ${trip['endLabel'] ?? 'Finish'}',
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                        subtitle: Text(
                          '${start == null ? '—' : start.toLocal().toString().substring(0, 16)}'
                          '  •  ${end == null ? '—' : end.toLocal().toString().substring(11, 16)}\n'
                          '$distText  •  ${(duration / 60).round()} min  •  ${_formatSpeed(avg)} $_speedUnit' + '\n' + (trip['analytics'] is Map ? ((trip['analytics']['maxLeanDeg'] as num?)?.toStringAsFixed(1) ?? '—') + '° lean  •  ' + ((trip['analytics']['corners'] as num?)?.toString() ?? '0') + ' corners  •  ' + ((trip['analytics']['stops'] as num?)?.toString() ?? '0') + ' stops' : ''),
                          style: const TextStyle(color: Colors.white60, height: 1.5)),
                        isThreeLine: true,
                        trailing: PopupMenuButton<String>(
                          icon: const Icon(Icons.more_vert, color: Color(0xFFD4AF37)),
                          onSelected: (action) {
                            if (action == 'export') _exportTripGpx(trip);
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(value: 'export',
                              child: Text(lang == 'hu' ? 'GPX exportálása' : 'Export GPX')),
                          ],
                        ),
                        onTap: () {
                          final raw = trip['points'] as List? ?? [];
                          final pts = raw.whereType<Map>().map((p) => LatLng(
                            (p['lat'] as num).toDouble(), (p['lon'] as num).toDouble())).toList();
                          if (pts.length < 2) return;
                          setState(() {
                            routePoints = pts;
                            routeSteps = [];
                            destinationPos = null;
                            destinationName = lang == 'hu' ? 'Mentett útvonal' : 'Saved route';
                            selectedTab = 0;
                            totalRemainingKm = 0;
                            totalEtaMin = 0;
                          });
                          _updateNavigationAndSend();
                          mapController.fitCamera(CameraFit.bounds(
                            bounds: LatLngBounds.fromPoints(pts),
                            padding: const EdgeInsets.all(50)));
                        },
                      ),
                    );
                  },
                ),
          ),
        ],
      ),
    );
  }
}

    final refreshed = List<Map<String, dynamic>>.from(savedTrips);
    bool changed = false;
    for (final trip in refreshed) {
      final startLat = (trip['startLat'] as num?)?.toDouble();
      final startLon = (trip['startLon'] as num?)?.toDouble();
      final endLat = (trip['endLat'] as num?)?.toDouble();
      final endLon = (trip['endLon'] as num?)?.toDouble();

      if (_isCoordinateTripLabel(trip['startLabel']) &&
          startLat != null && startLon != null) {
        final label = await _tripLocationLabel(LatLng(startLat, startLon));
        if (!_isCoordinateTripLabel(label)) {
          trip['startLabel'] = label;
          changed = true;
        }
      }
      if (_isCoordinateTripLabel(trip['endLabel']) &&
          endLat != null && endLon != null) {
        final label = await _tripLocationLabel(LatLng(endLat, endLon));
        if (!_isCoordinateTripLabel(label)) {
          trip['endLabel'] = label;
          changed = true;
        }
      }
    }
    if (!changed || !mounted) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tripHistoryKey, jsonEncode(refreshed));
    if (mounted) setState(() => savedTrips = refreshed);
  }

  Future<void> _startTripRecording() async {
    if (isRecordingTrip) await _finishTripRecording();
    final now = DateTime.now();
    _resetTripAnalytics();
    setState(() {
      isRecordingTrip = true;
      tripStartedAt = now;
      tripStartPosition = currentPos;
      activeTripPoints = [
        {'lat': currentPos.latitude, 'lon': currentPos.longitude, 'time': now.toIso8601String()}
      ];
    });
    tripSaveTimer?.cancel();
    tripSaveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      _persistActiveTrip();
    });
    await _persistActiveTrip();
  }

  void _recordTripPosition(Position position) {
    _recordTripPoint(
      LatLng(position.latitude, position.longitude),
      speedKmh: max(0.0, position.speed * 3.6),
      timestamp: position.timestamp,
    );
  }

  void _recordTripPoint(LatLng point, {double speedKmh = 0, DateTime? timestamp}) {
    if (!isRecordingTrip) return;
    if (activeTripPoints.isNotEmpty) {
      final last = activeTripPoints.last;
      final meters = Geolocator.distanceBetween(
        (last['lat'] as num).toDouble(), (last['lon'] as num).toDouble(),
        point.latitude, point.longitude,
      );
      if (meters < 8 && !tripGapPending) return;
    }
    activeTripPoints.add({
      'lat': point.latitude,
      'lon': point.longitude,
      'time': (timestamp ?? DateTime.now()).toIso8601String(),
      'speedKmh': max(0.0, speedKmh),
      if (tripGapPending) 'gapBefore': true,
      if (imuOnline) ...{
        'imuLeanDeg': imuLeanAngleDeg,
        'imuCalibrated': imuCalibrated,
        'imuAxG': imuAx, 'imuAyG': imuAy, 'imuAzG': imuAz,
        'imuGxDps': imuGx, 'imuGyDps': imuGy, 'imuGzDps': imuGz,
      },
    });
    tripGapPending = false;
    if (activeTripPoints.length % 5 == 0) _persistActiveTrip();
  }

  Future<void> _persistActiveTrip() async {
    if (!isRecordingTrip || tripStartedAt == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('active_trip_v1', jsonEncode({
      'startedAt': tripStartedAt!.toIso8601String(),
      'startLat': tripStartPosition?.latitude,
      'startLon': tripStartPosition?.longitude,
      'destination': destinationName,
      'analytics': _tripAnalyticsMap(),
      'points': activeTripPoints,
    }));
  }

  Future<String> _tripLocationLabel(LatLng? point) async {
    if (point == null) return 'GPS';
    final fallback = '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}';
    try {
      final uri = Uri.https('photon.komoot.io', '/reverse', {
        'lat': point.latitude.toString(),
        'lon': point.longitude.toString(),
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) return fallback;
      final data = jsonDecode(response.body);
      final features = data['features'] as List? ?? [];
      if (features.isEmpty) return fallback;
      final props = Map<String, dynamic>.from(features.first['properties'] as Map? ?? {});
      final street = (props['street'] ?? props['name'] ?? '').toString().trim();
      final house = (props['housenumber'] ?? '').toString().trim();
      final city = (props['city'] ?? props['town'] ?? props['village'] ?? props['district'] ?? '').toString().trim();
      final postcode = (props['postcode'] ?? '').toString().trim();
      final parts = <String>[
        if (street.isNotEmpty) (house.isNotEmpty ? '$street $house' : street),
        if (city.isNotEmpty && city != street) city,
        if (postcode.isNotEmpty) postcode,
      ];
      return parts.isEmpty ? fallback : parts.join(', ');
    } catch (_) {
      return fallback;
    }
  }

  Future<void> _finishTripRecording({String? endLabel}) async {
    if (!isRecordingTrip || tripStartedAt == null) return;
    tripSaveTimer?.cancel();
    final points = List<Map<String, dynamic>>.from(activeTripPoints);
    if (points.isEmpty) return;
    final started = tripStartedAt!;
    final ended = DateTime.now();
    double distanceMeters = 0;
    double maxSpeed = 0;
    for (int i = 0; i < points.length; i++) {
      final speed = (points[i]['speedKmh'] as num?)?.toDouble() ?? 0;
      if (speed > maxSpeed) maxSpeed = speed;
      if (i > 0) {
        if (points[i]['gapBefore'] != true) distanceMeters += Geolocator.distanceBetween(
          (points[i - 1]['lat'] as num).toDouble(),
          (points[i - 1]['lon'] as num).toDouble(),
          (points[i]['lat'] as num).toDouble(),
          (points[i]['lon'] as num).toDouble(),
        );
      }
    }
    if (tripStopStartedAt != null) {
      final stopped = ended.difference(tripStopStartedAt!).inSeconds;
      if (stopped >= 5) { tripStopCount++; tripStoppedSeconds += stopped; }
      tripStopStartedAt = null;
    }
    final seconds = max(1, ended.difference(started).inSeconds);
    final startLabel = await _tripLocationLabel(tripStartPosition);
    final finishLabel = endLabel ?? await _tripLocationLabel(currentPos);
    final trip = <String, dynamic>{
      'startedAt': started.toIso8601String(),
      'endedAt': ended.toIso8601String(),
      'startLat': tripStartPosition?.latitude,
      'startLon': tripStartPosition?.longitude,
      'endLat': currentPos.latitude,
      'endLon': currentPos.longitude,
      'startLabel': startLabel,
      'endLabel': finishLabel,
      'distanceKm': distanceMeters / 1000,
      'durationSeconds': seconds,
      'averageKmh': distanceMeters / seconds * 3.6,
      'maxSpeedKmh': maxSpeed,
      'analytics': _tripAnalyticsMap(),
      'points': points,
    };
    final updated = [trip, ...savedTrips];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tripHistoryKey, jsonEncode(updated.take(30).toList()));
    await prefs.remove('active_trip_v1');
    if (!mounted) return;
    setState(() {
      savedTrips = updated.take(30).toList();
      isRecordingTrip = false;
      tripStartedAt = null;
      tripStartPosition = null;
      activeTripPoints = [];
    });
  }

  Widget _buildTripHistoryPage() {
    final isHu = lang == 'hu';
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                RacingPageHeader(
                  eyebrow: 'GPX / RIDE LOG',
                  title: isHu ? 'Megtett utak' : 'Recorded trips',
                  subtitle: isHu ? 'Menetek és útvonalak' : 'Your rides and routes',
                ),
                if (isRecordingTrip)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(18, 0, 18, 10),
                    child: Chip(
                      avatar: Icon(Icons.fiber_manual_record, color: Colors.red, size: 13),
                      label: Text('RECORDING'),
                      backgroundColor: Color(0xFF302126),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: savedTrips.isEmpty
              ? Center(child: Text(isHu ? 'Még nincs elmentett út. Indíts egy navigációt, és automatikusan rögzítjük.' :
                  'No saved trips yet. Start navigation and recording begins automatically.',
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60)))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: savedTrips.length,
                  itemBuilder: (context, index) {
                    final trip = savedTrips[index];
                    final start = DateTime.tryParse(trip['startedAt']?.toString() ?? '');
                    final end = DateTime.tryParse(trip['endedAt']?.toString() ?? '');
                    final km = (trip['distanceKm'] as num?)?.toDouble() ?? 0;
                    final duration = (trip['durationSeconds'] as num?)?.toInt() ?? 0;
                    final distText = _formatDistance(km);
                    final avg = (trip['averageKmh'] as num?)?.toDouble() ?? 0;
                    return Card(
                      color: racingPanel,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: racingBorder)),
                      child: ListTile(
                        leading: const CircleAvatar(backgroundColor: Color(0xFF29251A),
                          child: Icon(Icons.motorcycle, color: Color(0xFFD4AF37))),
                        title: Text('${trip['startLabel'] ?? 'Start'} → ${trip['endLabel'] ?? 'Finish'}',
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                        subtitle: Text(
                          '${start == null ? '—' : start.toLocal().toString().substring(0, 16)}'
                          '  •  ${end == null ? '—' : end.toLocal().toString().substring(11, 16)}\n'
                          '$distText  •  ${(duration / 60).round()} min  •  ${_formatSpeed(avg)} $_speedUnit' + '\n' + (trip['analytics'] is Map ? ((trip['analytics']['maxLeanDeg'] as num?)?.toStringAsFixed(1) ?? '—') + '° lean  •  ' + ((trip['analytics']['corners'] as num?)?.toString() ?? '0') + ' corners  •  ' + ((trip['analytics']['stops'] as num?)?.toString() ?? '0') + ' stops' : ''),
                          style: const TextStyle(color: Colors.white60, height: 1.5)),
                        isThreeLine: true,
                        trailing: PopupMenuButton<String>(
                          icon: const Icon(Icons.more_vert, color: Color(0xFFD4AF37)),
                          onSelected: (action) {
                            if (action == 'export') _exportTripGpx(trip);
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(value: 'export',
                              child: Text(lang == 'hu' ? 'GPX exportálása' : 'Export GPX')),
                          ],
                        ),
                        onTap: () {
                          final raw = trip['points'] as List? ?? [];
                          final pts = raw.whereType<Map>().map((p) => LatLng(
                            (p['lat'] as num).toDouble(), (p['lon'] as num).toDouble())).toList();
                          if (pts.length < 2) return;
                          setState(() {
                            routePoints = pts;
                            routeSteps = [];
                            destinationPos = null;
                            destinationName = lang == 'hu' ? 'Mentett útvonal' : 'Saved route';
                            selectedTab = 0;
                            totalRemainingKm = 0;
                            totalEtaMin = 0;
                          });
                          _updateNavigationAndSend();
                          mapController.fitCamera(CameraFit.bounds(
                            bounds: LatLngBounds.fromPoints(pts),
                            padding: const EdgeInsets.all(50)));
                        },
                      ),
                    );
                  },
                ),
          ),
        ],
      ),
    );
  }
}
)
        .hasMatch(label);
  }

  Future<void> _refreshSavedTripLabels() async {
    final refreshed = List<Map<String, dynamic>>.from(savedTrips);
    bool changed = false;
    for (final trip in refreshed) {
      final startLat = (trip['startLat'] as num?)?.toDouble();
      final startLon = (trip['startLon'] as num?)?.toDouble();
      final endLat = (trip['endLat'] as num?)?.toDouble();
      final endLon = (trip['endLon'] as num?)?.toDouble();

      if (_isCoordinateTripLabel(trip['startLabel']) &&
          startLat != null && startLon != null) {
        final label = await _tripLocationLabel(LatLng(startLat, startLon));
        if (!_isCoordinateTripLabel(label)) {
          trip['startLabel'] = label;
          changed = true;
        }
      }
      if (_isCoordinateTripLabel(trip['endLabel']) &&
          endLat != null && endLon != null) {
        final label = await _tripLocationLabel(LatLng(endLat, endLon));
        if (!_isCoordinateTripLabel(label)) {
          trip['endLabel'] = label;
          changed = true;
        }
      }
    }
    if (!changed || !mounted) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tripHistoryKey, jsonEncode(refreshed));
    if (mounted) setState(() => savedTrips = refreshed);
  }

  Future<void> _startTripRecording() async {
    if (isRecordingTrip) await _finishTripRecording();
    final now = DateTime.now();
    _resetTripAnalytics();
    setState(() {
      isRecordingTrip = true;
      tripStartedAt = now;
      tripStartPosition = currentPos;
      activeTripPoints = [
        {'lat': currentPos.latitude, 'lon': currentPos.longitude, 'time': now.toIso8601String()}
      ];
    });
    tripSaveTimer?.cancel();
    tripSaveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      _persistActiveTrip();
    });
    await _persistActiveTrip();
  }

  void _recordTripPosition(Position position) {
    _recordTripPoint(
      LatLng(position.latitude, position.longitude),
      speedKmh: max(0.0, position.speed * 3.6),
      timestamp: position.timestamp,
    );
  }

  void _recordTripPoint(LatLng point, {double speedKmh = 0, DateTime? timestamp}) {
    if (!isRecordingTrip) return;
    if (activeTripPoints.isNotEmpty) {
      final last = activeTripPoints.last;
      final meters = Geolocator.distanceBetween(
        (last['lat'] as num).toDouble(), (last['lon'] as num).toDouble(),
        point.latitude, point.longitude,
      );
      if (meters < 8 && !tripGapPending) return;
    }
    activeTripPoints.add({
      'lat': point.latitude,
      'lon': point.longitude,
      'time': (timestamp ?? DateTime.now()).toIso8601String(),
      'speedKmh': max(0.0, speedKmh),
      if (tripGapPending) 'gapBefore': true,
      if (imuOnline) ...{
        'imuLeanDeg': imuLeanAngleDeg,
        'imuCalibrated': imuCalibrated,
        'imuAxG': imuAx, 'imuAyG': imuAy, 'imuAzG': imuAz,
        'imuGxDps': imuGx, 'imuGyDps': imuGy, 'imuGzDps': imuGz,
      },
    });
    tripGapPending = false;
    if (activeTripPoints.length % 5 == 0) _persistActiveTrip();
  }

  Future<void> _persistActiveTrip() async {
    if (!isRecordingTrip || tripStartedAt == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('active_trip_v1', jsonEncode({
      'startedAt': tripStartedAt!.toIso8601String(),
      'startLat': tripStartPosition?.latitude,
      'startLon': tripStartPosition?.longitude,
      'destination': destinationName,
      'analytics': _tripAnalyticsMap(),
      'points': activeTripPoints,
    }));
  }

  Future<String> _tripLocationLabel(LatLng? point) async {
    if (point == null) return 'GPS';
    final fallback = '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}';
    try {
      final uri = Uri.https('photon.komoot.io', '/reverse', {
        'lat': point.latitude.toString(),
        'lon': point.longitude.toString(),
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) return fallback;
      final data = jsonDecode(response.body);
      final features = data['features'] as List? ?? [];
      if (features.isEmpty) return fallback;
      final props = Map<String, dynamic>.from(features.first['properties'] as Map? ?? {});
      final street = (props['street'] ?? props['name'] ?? '').toString().trim();
      final house = (props['housenumber'] ?? '').toString().trim();
      final city = (props['city'] ?? props['town'] ?? props['village'] ?? props['district'] ?? '').toString().trim();
      final postcode = (props['postcode'] ?? '').toString().trim();
      final parts = <String>[
        if (street.isNotEmpty) (house.isNotEmpty ? '$street $house' : street),
        if (city.isNotEmpty && city != street) city,
        if (postcode.isNotEmpty) postcode,
      ];
      return parts.isEmpty ? fallback : parts.join(', ');
    } catch (_) {
      return fallback;
    }
  }

  Future<void> _finishTripRecording({String? endLabel}) async {
    if (!isRecordingTrip || tripStartedAt == null) return;
    tripSaveTimer?.cancel();
    final points = List<Map<String, dynamic>>.from(activeTripPoints);
    if (points.isEmpty) return;
    final started = tripStartedAt!;
    final ended = DateTime.now();
    double distanceMeters = 0;
    double maxSpeed = 0;
    for (int i = 0; i < points.length; i++) {
      final speed = (points[i]['speedKmh'] as num?)?.toDouble() ?? 0;
      if (speed > maxSpeed) maxSpeed = speed;
      if (i > 0) {
        if (points[i]['gapBefore'] != true) distanceMeters += Geolocator.distanceBetween(
          (points[i - 1]['lat'] as num).toDouble(),
          (points[i - 1]['lon'] as num).toDouble(),
          (points[i]['lat'] as num).toDouble(),
          (points[i]['lon'] as num).toDouble(),
        );
      }
    }
    if (tripStopStartedAt != null) {
      final stopped = ended.difference(tripStopStartedAt!).inSeconds;
      if (stopped >= 5) { tripStopCount++; tripStoppedSeconds += stopped; }
      tripStopStartedAt = null;
    }
    final seconds = max(1, ended.difference(started).inSeconds);
    final startLabel = await _tripLocationLabel(tripStartPosition);
    final finishLabel = endLabel ?? await _tripLocationLabel(currentPos);
    final trip = <String, dynamic>{
      'startedAt': started.toIso8601String(),
      'endedAt': ended.toIso8601String(),
      'startLat': tripStartPosition?.latitude,
      'startLon': tripStartPosition?.longitude,
      'endLat': currentPos.latitude,
      'endLon': currentPos.longitude,
      'startLabel': startLabel,
      'endLabel': finishLabel,
      'distanceKm': distanceMeters / 1000,
      'durationSeconds': seconds,
      'averageKmh': distanceMeters / seconds * 3.6,
      'maxSpeedKmh': maxSpeed,
      'analytics': _tripAnalyticsMap(),
      'points': points,
    };
    final updated = [trip, ...savedTrips];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tripHistoryKey, jsonEncode(updated.take(30).toList()));
    await prefs.remove('active_trip_v1');
    if (!mounted) return;
    setState(() {
      savedTrips = updated.take(30).toList();
      isRecordingTrip = false;
      tripStartedAt = null;
      tripStartPosition = null;
      activeTripPoints = [];
    });
  }

  Widget _buildTripHistoryPage() {
    final isHu = lang == 'hu';
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                RacingPageHeader(
                  eyebrow: 'GPX / RIDE LOG',
                  title: isHu ? 'Megtett utak' : 'Recorded trips',
                  subtitle: isHu ? 'Menetek és útvonalak' : 'Your rides and routes',
                ),
                if (isRecordingTrip)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(18, 0, 18, 10),
                    child: Chip(
                      avatar: Icon(Icons.fiber_manual_record, color: Colors.red, size: 13),
                      label: Text('RECORDING'),
                      backgroundColor: Color(0xFF302126),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: savedTrips.isEmpty
              ? Center(child: Text(isHu ? 'Még nincs elmentett út. Indíts egy navigációt, és automatikusan rögzítjük.' :
                  'No saved trips yet. Start navigation and recording begins automatically.',
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60)))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: savedTrips.length,
                  itemBuilder: (context, index) {
                    final trip = savedTrips[index];
                    final start = DateTime.tryParse(trip['startedAt']?.toString() ?? '');
                    final end = DateTime.tryParse(trip['endedAt']?.toString() ?? '');
                    final km = (trip['distanceKm'] as num?)?.toDouble() ?? 0;
                    final duration = (trip['durationSeconds'] as num?)?.toInt() ?? 0;
                    final distText = _formatDistance(km);
                    final avg = (trip['averageKmh'] as num?)?.toDouble() ?? 0;
                    return Card(
                      color: racingPanel,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: racingBorder)),
                      child: ListTile(
                        leading: const CircleAvatar(backgroundColor: Color(0xFF29251A),
                          child: Icon(Icons.motorcycle, color: Color(0xFFD4AF37))),
                        title: Text('${trip['startLabel'] ?? 'Start'} → ${trip['endLabel'] ?? 'Finish'}',
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                        subtitle: Text(
                          '${start == null ? '—' : start.toLocal().toString().substring(0, 16)}'
                          '  •  ${end == null ? '—' : end.toLocal().toString().substring(11, 16)}\n'
                          '$distText  •  ${(duration / 60).round()} min  •  ${_formatSpeed(avg)} $_speedUnit' + '\n' + (trip['analytics'] is Map ? ((trip['analytics']['maxLeanDeg'] as num?)?.toStringAsFixed(1) ?? '—') + '° lean  •  ' + ((trip['analytics']['corners'] as num?)?.toString() ?? '0') + ' corners  •  ' + ((trip['analytics']['stops'] as num?)?.toString() ?? '0') + ' stops' : ''),
                          style: const TextStyle(color: Colors.white60, height: 1.5)),
                        isThreeLine: true,
                        trailing: PopupMenuButton<String>(
                          icon: const Icon(Icons.more_vert, color: Color(0xFFD4AF37)),
                          onSelected: (action) {
                            if (action == 'export') _exportTripGpx(trip);
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(value: 'export',
                              child: Text(lang == 'hu' ? 'GPX exportálása' : 'Export GPX')),
                          ],
                        ),
                        onTap: () {
                          final raw = trip['points'] as List? ?? [];
                          final pts = raw.whereType<Map>().map((p) => LatLng(
                            (p['lat'] as num).toDouble(), (p['lon'] as num).toDouble())).toList();
                          if (pts.length < 2) return;
                          setState(() {
                            routePoints = pts;
                            routeSteps = [];
                            destinationPos = null;
                            destinationName = lang == 'hu' ? 'Mentett útvonal' : 'Saved route';
                            selectedTab = 0;
                            totalRemainingKm = 0;
                            totalEtaMin = 0;
                          });
                          _updateNavigationAndSend();
                          mapController.fitCamera(CameraFit.bounds(
                            bounds: LatLngBounds.fromPoints(pts),
                            padding: const EdgeInsets.all(50)));
                        },
                      ),
                    );
                  },
                ),
          ),
        ],
      ),
    );
  }
}
)
        .hasMatch(label);
  }

  Future<void> _refreshSavedTripLabels() async {
    final refreshed = List<Map<String, dynamic>>.from(savedTrips);
    bool changed = false;
    for (final trip in refreshed) {
      final startLat = (trip['startLat'] as num?)?.toDouble();
      final startLon = (trip['startLon'] as num?)?.toDouble();
      final endLat = (trip['endLat'] as num?)?.toDouble();
      final endLon = (trip['endLon'] as num?)?.toDouble();

      if (_isCoordinateTripLabel(trip['startLabel']) &&
          startLat != null && startLon != null) {
        final label = await _tripLocationLabel(LatLng(startLat, startLon));
        if (!_isCoordinateTripLabel(label)) {
          trip['startLabel'] = label;
          changed = true;
        }
      }
      if (_isCoordinateTripLabel(trip['endLabel']) &&
          endLat != null && endLon != null) {
        final label = await _tripLocationLabel(LatLng(endLat, endLon));
        if (!_isCoordinateTripLabel(label)) {
          trip['endLabel'] = label;
          changed = true;
        }
      }
    }
    if (!changed || !mounted) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tripHistoryKey, jsonEncode(refreshed));
    if (mounted) setState(() => savedTrips = refreshed);
  }

  Future<void> _startTripRecording() async {
    if (isRecordingTrip) await _finishTripRecording();
    final now = DateTime.now();
    _resetTripAnalytics();
    setState(() {
      isRecordingTrip = true;
      tripStartedAt = now;
      tripStartPosition = currentPos;
      activeTripPoints = [
        {'lat': currentPos.latitude, 'lon': currentPos.longitude, 'time': now.toIso8601String()}
      ];
    });
    tripSaveTimer?.cancel();
    tripSaveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      _persistActiveTrip();
    });
    await _persistActiveTrip();
  }

  void _recordTripPosition(Position position) {
    _recordTripPoint(
      LatLng(position.latitude, position.longitude),
      speedKmh: max(0.0, position.speed * 3.6),
      timestamp: position.timestamp,
    );
  }

  void _recordTripPoint(LatLng point, {double speedKmh = 0, DateTime? timestamp}) {
    if (!isRecordingTrip) return;
    if (activeTripPoints.isNotEmpty) {
      final last = activeTripPoints.last;
      final meters = Geolocator.distanceBetween(
        (last['lat'] as num).toDouble(), (last['lon'] as num).toDouble(),
        point.latitude, point.longitude,
      );
      if (meters < 8 && !tripGapPending) return;
    }
    activeTripPoints.add({
      'lat': point.latitude,
      'lon': point.longitude,
      'time': (timestamp ?? DateTime.now()).toIso8601String(),
      'speedKmh': max(0.0, speedKmh),
      if (tripGapPending) 'gapBefore': true,
      if (imuOnline) ...{
        'imuLeanDeg': imuLeanAngleDeg,
        'imuCalibrated': imuCalibrated,
        'imuAxG': imuAx, 'imuAyG': imuAy, 'imuAzG': imuAz,
        'imuGxDps': imuGx, 'imuGyDps': imuGy, 'imuGzDps': imuGz,
      },
    });
    tripGapPending = false;
    if (activeTripPoints.length % 5 == 0) _persistActiveTrip();
  }

  Future<void> _persistActiveTrip() async {
    if (!isRecordingTrip || tripStartedAt == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('active_trip_v1', jsonEncode({
      'startedAt': tripStartedAt!.toIso8601String(),
      'startLat': tripStartPosition?.latitude,
      'startLon': tripStartPosition?.longitude,
      'destination': destinationName,
      'analytics': _tripAnalyticsMap(),
      'points': activeTripPoints,
    }));
  }

  Future<String> _tripLocationLabel(LatLng? point) async {
    if (point == null) return 'GPS';
    final fallback = '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}';
    try {
      final uri = Uri.https('photon.komoot.io', '/reverse', {
        'lat': point.latitude.toString(),
        'lon': point.longitude.toString(),
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) return fallback;
      final data = jsonDecode(response.body);
      final features = data['features'] as List? ?? [];
      if (features.isEmpty) return fallback;
      final props = Map<String, dynamic>.from(features.first['properties'] as Map? ?? {});
      final street = (props['street'] ?? props['name'] ?? '').toString().trim();
      final house = (props['housenumber'] ?? '').toString().trim();
      final city = (props['city'] ?? props['town'] ?? props['village'] ?? props['district'] ?? '').toString().trim();
      final postcode = (props['postcode'] ?? '').toString().trim();
      final parts = <String>[
        if (street.isNotEmpty) (house.isNotEmpty ? '$street $house' : street),
        if (city.isNotEmpty && city != street) city,
        if (postcode.isNotEmpty) postcode,
      ];
      return parts.isEmpty ? fallback : parts.join(', ');
    } catch (_) {
      return fallback;
    }
  }

  Future<void> _finishTripRecording({String? endLabel}) async {
    if (!isRecordingTrip || tripStartedAt == null) return;
    tripSaveTimer?.cancel();
    final points = List<Map<String, dynamic>>.from(activeTripPoints);
    if (points.isEmpty) return;
    final started = tripStartedAt!;
    final ended = DateTime.now();
    double distanceMeters = 0;
    double maxSpeed = 0;
    for (int i = 0; i < points.length; i++) {
      final speed = (points[i]['speedKmh'] as num?)?.toDouble() ?? 0;
      if (speed > maxSpeed) maxSpeed = speed;
      if (i > 0) {
        if (points[i]['gapBefore'] != true) distanceMeters += Geolocator.distanceBetween(
          (points[i - 1]['lat'] as num).toDouble(),
          (points[i - 1]['lon'] as num).toDouble(),
          (points[i]['lat'] as num).toDouble(),
          (points[i]['lon'] as num).toDouble(),
        );
      }
    }
    if (tripStopStartedAt != null) {
      final stopped = ended.difference(tripStopStartedAt!).inSeconds;
      if (stopped >= 5) { tripStopCount++; tripStoppedSeconds += stopped; }
      tripStopStartedAt = null;
    }
    final seconds = max(1, ended.difference(started).inSeconds);
    final startLabel = await _tripLocationLabel(tripStartPosition);
    final finishLabel = endLabel ?? await _tripLocationLabel(currentPos);
    final trip = <String, dynamic>{
      'startedAt': started.toIso8601String(),
      'endedAt': ended.toIso8601String(),
      'startLat': tripStartPosition?.latitude,
      'startLon': tripStartPosition?.longitude,
      'endLat': currentPos.latitude,
      'endLon': currentPos.longitude,
      'startLabel': startLabel,
      'endLabel': finishLabel,
      'distanceKm': distanceMeters / 1000,
      'durationSeconds': seconds,
      'averageKmh': distanceMeters / seconds * 3.6,
      'maxSpeedKmh': maxSpeed,
      'analytics': _tripAnalyticsMap(),
      'points': points,
    };
    final updated = [trip, ...savedTrips];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tripHistoryKey, jsonEncode(updated.take(30).toList()));
    await prefs.remove('active_trip_v1');
    if (!mounted) return;
    setState(() {
      savedTrips = updated.take(30).toList();
      isRecordingTrip = false;
      tripStartedAt = null;
      tripStartPosition = null;
      activeTripPoints = [];
    });
  }

  Widget _buildTripHistoryPage() {
    final isHu = lang == 'hu';
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                RacingPageHeader(
                  eyebrow: 'GPX / RIDE LOG',
                  title: isHu ? 'Megtett utak' : 'Recorded trips',
                  subtitle: isHu ? 'Menetek és útvonalak' : 'Your rides and routes',
                ),
                if (isRecordingTrip)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(18, 0, 18, 10),
                    child: Chip(
                      avatar: Icon(Icons.fiber_manual_record, color: Colors.red, size: 13),
                      label: Text('RECORDING'),
                      backgroundColor: Color(0xFF302126),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: savedTrips.isEmpty
              ? Center(child: Text(isHu ? 'Még nincs elmentett út. Indíts egy navigációt, és automatikusan rögzítjük.' :
                  'No saved trips yet. Start navigation and recording begins automatically.',
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60)))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: savedTrips.length,
                  itemBuilder: (context, index) {
                    final trip = savedTrips[index];
                    final start = DateTime.tryParse(trip['startedAt']?.toString() ?? '');
                    final end = DateTime.tryParse(trip['endedAt']?.toString() ?? '');
                    final km = (trip['distanceKm'] as num?)?.toDouble() ?? 0;
                    final duration = (trip['durationSeconds'] as num?)?.toInt() ?? 0;
                    final distText = _formatDistance(km);
                    final avg = (trip['averageKmh'] as num?)?.toDouble() ?? 0;
                    return Card(
                      color: racingPanel,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: racingBorder)),
                      child: ListTile(
                        leading: const CircleAvatar(backgroundColor: Color(0xFF29251A),
                          child: Icon(Icons.motorcycle, color: Color(0xFFD4AF37))),
                        title: Text('${trip['startLabel'] ?? 'Start'} → ${trip['endLabel'] ?? 'Finish'}',
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                        subtitle: Text(
                          '${start == null ? '—' : start.toLocal().toString().substring(0, 16)}'
                          '  •  ${end == null ? '—' : end.toLocal().toString().substring(11, 16)}\n'
                          '$distText  •  ${(duration / 60).round()} min  •  ${_formatSpeed(avg)} $_speedUnit' + '\n' + (trip['analytics'] is Map ? ((trip['analytics']['maxLeanDeg'] as num?)?.toStringAsFixed(1) ?? '—') + '° lean  •  ' + ((trip['analytics']['corners'] as num?)?.toString() ?? '0') + ' corners  •  ' + ((trip['analytics']['stops'] as num?)?.toString() ?? '0') + ' stops' : ''),
                          style: const TextStyle(color: Colors.white60, height: 1.5)),
                        isThreeLine: true,
                        trailing: PopupMenuButton<String>(
                          icon: const Icon(Icons.more_vert, color: Color(0xFFD4AF37)),
                          onSelected: (action) {
                            if (action == 'export') _exportTripGpx(trip);
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(value: 'export',
                              child: Text(lang == 'hu' ? 'GPX exportálása' : 'Export GPX')),
                          ],
                        ),
                        onTap: () {
                          final raw = trip['points'] as List? ?? [];
                          final pts = raw.whereType<Map>().map((p) => LatLng(
                            (p['lat'] as num).toDouble(), (p['lon'] as num).toDouble())).toList();
                          if (pts.length < 2) return;
                          setState(() {
                            routePoints = pts;
                            routeSteps = [];
                            destinationPos = null;
                            destinationName = lang == 'hu' ? 'Mentett útvonal' : 'Saved route';
                            selectedTab = 0;
                            totalRemainingKm = 0;
                            totalEtaMin = 0;
                          });
                          _updateNavigationAndSend();
                          mapController.fitCamera(CameraFit.bounds(
                            bounds: LatLngBounds.fromPoints(pts),
                            padding: const EdgeInsets.all(50)));
                        },
                      ),
                    );
                  },
                ),
          ),
        ],
      ),
    );
  }
}
