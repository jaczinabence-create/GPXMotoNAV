import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:permission_handler/permission_handler.dart';

const String mapboxToken =
    "pk.eyJ1IjoiamFjemluYWJlbmNlIiwiYSI6ImNteDVkY3AzYjA2b2cyeXF3eGh6cGI2MzUifQ.wkWd_7EPYqVYWwAWJCkTeQ";

void main() {
  runApp(const MaterialApp(
    debugShowCheckedModeBanner: false,
    home: MotoNavScreen(),
  ));
}

class MotoNavScreen extends StatefulWidget {
  const MotoNavScreen({super.key});

  @override
  State<MotoNavScreen> createState() => _MotoNavScreenState();
}

class _MotoNavScreenState extends State<MotoNavScreen> {
  final Guid serviceUuid = Guid("4fafc201-1fb5-459e-8fcc-c5c9c331914b");
  final Guid charUuid = Guid("beb5483e-36e1-4688-b7f5-ea07361b26a8");

  final MapController mapController = MapController();
  final TextEditingController searchController = TextEditingController();

  BluetoothDevice? connectedDevice;
  BluetoothCharacteristic? navCharacteristic;
  StreamSubscription<Position>? positionStream;
  StreamSubscription<List<ScanResult>>? scanSubscription;
  Timer? simTimer;

  String lang = 'hu';
  late String bleStatus;
  LatLng currentPos = const LatLng(47.4979, 19.0402);
  double currentHeading = 0.0;
  double currentSpeedKmh = 0.0;

  List<LatLng> routePoints = [];
  List<dynamic> routeSteps = [];
  double totalRemainingKm = 0.0;
  int totalEtaMin = 0;

  List<List<LatLng>> cachedNearbyWays = [];
  LatLng? lastWaysFetchPos;
  bool isFetchingWays = false;

  bool isSimulating = false;
  bool isConnecting = false;
  int simIndex = 0;

  static const Map<String, Map<String, String>> _strings = {
    'hu': {
      'disconnected': 'Kijelző nincs csatlakoztatva',
      'searching': 'ESP32 keresése...',
      'not_found': 'Nem található ESP32 kijelző',
      'connected': 'Csatlakozva',
      'search_hint': 'Hová motorozunk? (pl. Kékestető)',
      'addr_not_found': 'Nem található ilyen cím.',
      'plan_first': 'Előbb tervezz egy útvonalat!',
      'connect_btn': 'ESP32 Csatlakozás',
      'sim_start': 'Szimuláció',
      'sim_stop': 'Stop',
    },
    'en': {
      'disconnected': 'Display disconnected',
      'searching': 'Scanning for ESP32...',
      'not_found': 'ESP32 display not found',
      'connected': 'Connected',
      'search_hint': 'Where to ride? (e.g. Cheddar Gorge)',
      'addr_not_found': 'Address not found.',
      'plan_first': 'Plan a route first!',
      'connect_btn': 'Connect ESP32',
      'sim_start': 'Simulate',
      'sim_stop': 'Stop',
    },
  };

  String t(String key) => _strings[lang]![key] ?? key;

  @override
  void initState() {
    super.initState();
    bleStatus = t('disconnected');
    _initPermissionsAndLocation();
  }

  void _toggleLanguage() {
    setState(() {
      lang = (lang == 'hu') ? 'en' : 'hu';
      if (connectedDevice != null) {
        String name = connectedDevice!.platformName.isNotEmpty
            ? connectedDevice!.platformName
            : "GPXMotoNAV-ESP32";
        bleStatus = "${t('connected')}: $name";
      } else {
        bleStatus = t('disconnected');
      }
    });
    _updateNavigationAndSend();
  }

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
      if (d.as(LengthUnit.Meter, lastWaysFetchPos!, center) < 80.0) {
        return;
      }
    }

    isFetchingWays = true;
    lastWaysFetchPos = center;

    try {
      final url = Uri.parse(
          "https://api.mapbox.com/v4/mapbox.mapbox-streets-v8/tilequery/${center.longitude},${center.latitude}.json?radius=220&layers=road&limit=25&access_token=$mapboxToken");
      final res = await http.get(url).timeout(const Duration(seconds: 4));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final features = data['features'] as List? ?? [];
        List<List<LatLng>> ways = [];

        for (var f in features) {
          final geom = f['geometry'];
          if (geom == null) continue;
          if (geom['type'] == 'LineString') {
            List<LatLng> pts = [];
            for (var c in geom['coordinates']) {
              pts.add(
                  LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()));
            }
            if (pts.length >= 2) ways.add(pts);
          } else if (geom['type'] == 'MultiLineString') {
            for (var line in geom['coordinates']) {
              List<LatLng> pts = [];
              for (var c in line) {
                pts.add(
                    LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()));
              }
              if (pts.length >= 2) ways.add(pts);
            }
          }
        }
        if (ways.isNotEmpty) {
          cachedNearbyWays = ways;
          _updateNavigationAndSend();
        }
      }
    } catch (_) {
    } finally {
      isFetchingWays = false;
    }
  }

  Future<void> _connectToEsp32() async {
    if (isConnecting) return;
    isConnecting = true;

    setState(() => bleStatus = t('searching'));
    await scanSubscription?.cancel();
    await FlutterBluePlus.stopScan();

    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));

    scanSubscription = FlutterBluePlus.scanResults.listen((results) async {
      for (ScanResult r in results) {
        final devName = r.device.platformName;
        final advName = r.advertisementData.advName;
        final hasTargetService =
            r.advertisementData.serviceUuids.contains(serviceUuid);

        final isTargetDevice = devName == "GPXMotoNAV-ESP32" ||
            devName == "MotoNav-ESP32" ||
            advName == "GPXMotoNAV-ESP32" ||
            advName == "MotoNav-ESP32" ||
            hasTargetService;

        if (isTargetDevice && connectedDevice == null) {
          await FlutterBluePlus.stopScan();
          await scanSubscription?.cancel();

          try {
            await r.device.connect(autoConnect: false);
            connectedDevice = r.device;
            try {
              await r.device.requestMtu(512);
            } catch (_) {}

            List<BluetoothService> services =
                await r.device.discoverServices();
            for (var s in services) {
              if (s.uuid == serviceUuid) {
                for (var c in s.characteristics) {
                  if (c.uuid == charUuid) {
                    navCharacteristic = c;
                    final displayName =
                        devName.isNotEmpty ? devName : "GPXMotoNAV-ESP32";
                    setState(() {
                      bleStatus = "${t('connected')}: $displayName";
                    });
                    _updateNavigationAndSend();
                  }
                }
              }
            }
          } catch (_) {
            connectedDevice = null;
          } finally {
            isConnecting = false;
          }
          break;
        }
      }
    });

    Future.delayed(const Duration(seconds: 8), () {
      if (mounted && connectedDevice == null) {
        setState(() => bleStatus = t('not_found'));
        isConnecting = false;
      }
    });
  }

  Future<void> _searchAndRoute(String query) async {
    if (query.trim().isEmpty) return;
    FocusScope.of(context).unfocus();

    final geoUrl = Uri.parse(
        "https://api.mapbox.com/geocoding/v5/mapbox.places/${Uri.encodeComponent(query)}.json?language=$lang&proximity=${currentPos.longitude},${currentPos.latitude}&access_token=$mapboxToken");
    final geoRes = await http.get(geoUrl);
    if (geoRes.statusCode != 200) return;

    final geoData = jsonDecode(geoRes.body);
    final features = geoData['features'] as List;
    if (features.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t('addr_not_found'))),
        );
      }
      return;
    }

    final destCoords = features[0]['center'];
    final destLatLng = LatLng(destCoords[1], destCoords[0]);

    final dirUrl = Uri.parse(
        "https://api.mapbox.com/directions/v5/mapbox/driving/${currentPos.longitude},${currentPos.latitude};${destLatLng.longitude},${destLatLng.latitude}?geometries=geojson&overview=full&steps=true&language=$lang&access_token=$mapboxToken");
    final dirRes = await http.get(dirUrl);
    if (dirRes.statusCode != 200) return;

    final dirData = jsonDecode(dirRes.body);
    final routes = dirData['routes'] as List;
    if (routes.isEmpty) return;

    final route = routes[0];
    final coords = route['geometry']['coordinates'] as List;
    final legs = route['legs'] as List;

    setState(() {
      routePoints = coords.map((c) => LatLng(c[1], c[0])).toList();
      routeSteps = legs[0]['steps'] as List;
      totalRemainingKm = (route['distance'] as num) / 1000.0;
      totalEtaMin = ((route['duration'] as num) / 60.0).round();
      simIndex = 0;
    });

    mapController.move(currentPos, 15.0);
    lastWaysFetchPos = null;
    await _fetchNearbyRoadsIfNeeded(currentPos);
    _updateNavigationAndSend();
  }
      Future<void> _updateNavigationAndSend() async {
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

    List<LatLng> upcoming = routePoints.sublist(closestIdx);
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

    final payload = jsonEncode({
      "d": stepDistM,
      "t": turnType,
      "r": double.parse((remMeters / 1000.0).toStringAsFixed(1)),
      "s": isSimulating ? 54 : currentSpeedKmh.round(),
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
    List<List<int>> screenPoints = [];
    const double metersPerLat = 111320.0;
    final double metersPerLon = 111320.0 * cos(userPos.latitude * pi / 180.0);

    final double rad = -headingDeg * pi / 180.0;
    final double cosA = cos(rad);
    final double sinA = sin(rad);
    final double scale = 140.0 / viewRadiusMeters;

    for (var pt in route) {
      double dx = (pt.longitude - userPos.longitude) * metersPerLon;
      double dy = (pt.latitude - userPos.latitude) * metersPerLat;

      double rotX = dx * cosA - dy * sinA;
      double rotY = dx * sinA + dy * cosA;

      int px = (rotX * scale).round().clamp(-165, 165);
      int py = (-rotY * scale).round().clamp(-140, 50);

      if (screenPoints.isEmpty ||
          (screenPoints.last[0] - px).abs() > 4 ||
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
          if ((x2 - x1).abs() + (y2 - y1).abs() > 10) {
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

  void _toggleSimulation() {
    if (routePoints.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('plan_first'))),
      );
      return;
    }

    if (isSimulating) {
      simTimer?.cancel();
      setState(() => isSimulating = false);
      return;
    }

    List<LatLng> smoothPoints = [];
    const Distance dist = Distance();
    for (int i = 0; i < routePoints.length - 1; i++) {
      LatLng p1 = routePoints[i];
      LatLng p2 = routePoints[i + 1];
      double segDist = dist.as(LengthUnit.Meter, p1, p2);
      int steps = max(1, (segDist / 4.0).round());

      for (int s = 0; s < steps; s++) {
        double ratio = s / steps;
        smoothPoints.add(LatLng(
          p1.latitude + (p2.latitude - p1.latitude) * ratio,
          p1.longitude + (p2.longitude - p1.longitude) * ratio,
        ));
      }
    }
    smoothPoints.add(routePoints.last);

    setState(() {
      isSimulating = true;
      simIndex = 0;
    });

    simTimer = Timer.periodic(const Duration(milliseconds: 250), (timer) {
      if (simIndex >= smoothPoints.length - 1) {
        timer.cancel();
        setState(() => isSimulating = false);
        return;
      }

      LatLng p1 = smoothPoints[simIndex];
      LatLng p2 = smoothPoints[simIndex + 1];
      double bearing = dist.bearing(p1, p2);

      setState(() {
        currentPos = p1;
        currentHeading = bearing;
        simIndex++;
      });

      _fetchNearbyRoadsIfNeeded(currentPos);
      mapController.move(currentPos, 16.0);
      _updateNavigationAndSend();
    });
  }

  @override
  void dispose() {
    simTimer?.cancel();
    scanSubscription?.cancel();
    positionStream?.cancel();
    connectedDevice?.disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: RichText(
          text: const TextSpan(
            children: [
              TextSpan(
                text: "GPX ",
                style: TextStyle(
                  color: Color(0xFFD9D9D9),
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  fontStyle: FontStyle.italic,
                  letterSpacing: 1.2,
                ),
              ),
              TextSpan(
                text: "motoNAV",
                style: TextStyle(
                  color: Color(0xFFD4AF37),
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: _toggleLanguage,
            icon: const Icon(Icons.language, color: Colors.white70, size: 18),
            label: Text(
              lang.toUpperCase(),
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          IconButton(
            icon: Icon(
              connectedDevice != null
                  ? Icons.bluetooth_connected
                  : Icons.bluetooth,
              color:
                  connectedDevice != null ? Colors.greenAccent : Colors.orange,
            ),
            onPressed: _connectToEsp32,
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: Colors.black87,
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
            child: Text(
              bleStatus,
              style: TextStyle(
                color: connectedDevice != null
                    ? Colors.greenAccent
                    : Colors.orangeAccent,
                fontSize: 13,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(10.0),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: searchController,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      hintText: t('search_hint'),
                      hintStyle: const TextStyle(color: Colors.white54),
                      filled: true,
                      fillColor: const Color(0xFF222222),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onSubmitted: _searchAndRoute,
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () => _searchAndRoute(searchController.text),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    padding: const EdgeInsets.symmetric(
                        vertical: 16, horizontal: 16),
                  ),
                  child: const Icon(Icons.navigation, color: Colors.white),
                ),
              ],
            ),
          ),
          Expanded(
            child: FlutterMap(
              mapController: mapController,
              options: MapOptions(
                initialCenter: currentPos,
                initialZoom: 14.0,
              ),
              children: [
                TileLayer(
                  urlTemplate:
                      "https://api.mapbox.com/styles/v1/mapbox/dark-v11/tiles/256/{z}/{x}/{y}@2x?access_token=$mapboxToken",
                  userAgentPackageName: 'com.motonav.app',
                ),
                if (routePoints.isNotEmpty)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: routePoints,
                        strokeWidth: 5.0,
                        color: Colors.greenAccent,
                      ),
                    ],
                  ),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: currentPos,
                      width: 30,
                      height: 30,
                      child: const Icon(Icons.navigation,
                          color: Colors.orange, size: 28),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(12),
            color: Colors.black,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                ElevatedButton.icon(
                  onPressed: _connectToEsp32,
                  icon: const Icon(Icons.bluetooth_searching),
                  label: Text(t('connect_btn')),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange,
                    foregroundColor: Colors.black,
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: _toggleSimulation,
                  icon: Icon(isSimulating ? Icons.stop : Icons.play_arrow),
                  label: Text(isSimulating ? t('sim_stop') : t('sim_start')),
                  style: ElevatedButton.styleFrom(
                    backgroundColor:
                        isSimulating ? Colors.red : Colors.blueGrey,
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
