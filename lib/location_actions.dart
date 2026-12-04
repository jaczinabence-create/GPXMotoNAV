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
          if (pos.heading > 0) currentHeading = pos.heading;
          currentSpeedKmh = max(0.0, pos.speed * 3.6);
        });
        _fetchNearbyRoadsIfNeeded(currentPos);
        _updateNavigationAndSend();
      }
    });
  }

  Future<void> _fetchNearbyRoadsIfNeeded(LatLng center) async {
    if (isFetchingWays) return;
    if (lastWaysFetchPos != null) {
      const Distance d = Distance();
      if (d.as(LengthUnit.Meter, lastWaysFetchPos!, center) < 90.0) {
        return;
      }
    }

    isFetchingWays = true;
    lastWaysFetchPos = center;

    final query =
        '[out:json][timeout:6];way(around:320,${center.latitude},${center.longitude})["highway"~"motorway|trunk|primary|secondary|tertiary|residential|unclassified|roundabout|service"];out geom;';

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

            if (ways.isNotEmpty) {
              cachedNearbyWays = ways;
              _updateNavigationAndSend();
              break;
            }
          }
        } catch (_) {}
      }
    } finally {
      isFetchingWays = false;
    }
  }
}
