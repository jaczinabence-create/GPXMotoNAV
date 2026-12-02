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

// A TE MAPBOX TOKENED (kisbetus pk.-val)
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
  Timer? simTimer;

  String bleStatus = "Kijelző nincs csatlakoztatva";
  LatLng currentPos = const LatLng(47.4979, 19.0402); // Alap: Budapest
  double currentHeading = 0.0;

  List<LatLng> routePoints = [];
  List<dynamic> routeSteps = [];
  double totalRemainingKm = 0.0;
  int totalEtaMin = 0;

  bool isSimulating = false;
  int simIndex = 0;

  @override
  void initState() {
    super.initState();
    _initPermissionsAndLocation();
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
    } catch (_) {}

    positionStream = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 2,
      ),
    ).listen((Position pos) {
      if (!isSimulating) {
        setState(() {
          currentPos = LatLng(pos.latitude, pos.longitude);
          if (pos.heading > 0) currentHeading = pos.heading;
        });
        _updateNavigationAndSend();
      }
    });
  }

  // 1. BLE Csatlakozás az ESP32-höz
  Future<void> _connectToEsp32() async {
    setState(() => bleStatus = "ESP32 keresése...");
    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 6));

    FlutterBluePlus.scanResults.listen((results) async {
      for (ScanResult r in results) {
        if (r.device.platformName == "MotoNav-ESP32") {
          await FlutterBluePlus.stopScan();
          await r.device.connect();
          connectedDevice = r.device;

          List<BluetoothService> services = await r.device.discoverServices();
          for (var s in services) {
            if (s.uuid == serviceUuid) {
              for (var c in s.characteristics) {
                if (c.uuid == charUuid) {
                  navCharacteristic = c;
                  setState(() => bleStatus = "Csatlakozva: MotoNav-ESP32");
                  _updateNavigationAndSend();
                }
              }
            }
          }
        }
      }
    });
  }

  // 2. Cím keresése és útvonaltervezés Mapbox API-val
  Future<void> _searchAndRoute(String query) async {
    if (query.trim().isEmpty) return;
    FocusScope.of(context).unfocus();

    // Geokódolás (cím -> GPS koordináta)
    final geoUrl = Uri.parse(
        "https://api.mapbox.com/geocoding/v5/mapbox.places/${Uri.encodeComponent(query)}.json?proximity=${currentPos.longitude},${currentPos.latitude}&access_token=$mapboxToken");
    final geoRes = await http.get(geoUrl);
    if (geoRes.statusCode != 200) return;

    final geoData = jsonDecode(geoRes.body);
    final features = geoData['features'] as List;
    if (features.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Nem található ilyen cím.")),
        );
      }
      return;
    }

    final destCoords = features[0]['center'];
    final destLatLng = LatLng(destCoords[1], destCoords[0]);

    // Útvonal lekérése
    final dirUrl = Uri.parse(
        "https://api.mapbox.com/directions/v5/mapbox/driving/${currentPos.longitude},${currentPos.latitude};${destLatLng.longitude},${destLatLng.latitude}?geometries=geojson&steps=true&access_token=$mapboxToken");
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
    _updateNavigationAndSend();
  }

  // 3. Kanyar és vektoros mini-térkép számítása + küldés ESP32-re
  Future<void> _updateNavigationAndSend() async {
    if (routePoints.isEmpty) return;

    // Legközelebbi útvonalpont megkeresése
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

    // Következő manőver kinyerése
    String txt = "Straight";
    int turnType = 0;
    int stepDistM = 100;

    if (routeSteps.isNotEmpty) {
      // Megkeressük az első releváns lépést
      var step = routeSteps.firstWhere(
        (s) => (s['distance'] as num) > 15,
        orElse: () => routeSteps.last,
      );
      String modifier = step['maneuver']['modifier'] ?? "";
      String type = step['maneuver']['type'] ?? "";
      stepDistM = (step['distance'] as num).round();

      if (type == "arrive") {
        txt = "Arrive";
        turnType = 3;
      } else if (modifier.contains("left")) {
        txt = "Turn Left";
        turnType = 1;
      } else if (modifier.contains("right")) {
        txt = "Turn Right";
        turnType = 2;
      } else {
        txt = "Straight";
        turnType = 0;
      }
    }

    // Vektoros mini-térkép pontok generálása (következő 180 méter)
    List<LatLng> upcoming = routePoints.sublist(closestIdx);
    List<List<int>> pts = _projectRouteToDisplay(
      userPos: currentPos,
      headingDeg: currentHeading,
      route: upcoming,
      viewRadiusMeters: 180.0,
    );

    // Hátralévő táv becslése
    double remMeters = 0;
    for (int i = closestIdx; i < routePoints.length - 1; i++) {
      remMeters += distCalc.as(LengthUnit.Meter, routePoints[i], routePoints[i + 1]);
    }

    final payload = jsonEncode({
      "txt": txt,
      "d": stepDistM,
      "t": turnType,
      "rem": double.parse((remMeters / 1000.0).toStringAsFixed(1)),
      "eta": max(1, (remMeters / 800.0).round()),
      "pts": pts,
    });

    if (navCharacteristic != null) {
      try {
        await navCharacteristic!.write(utf8.encode(payload), withoutResponse: true);
      } catch (_) {}
    }
  }

  List<List<int>> _projectRouteToDisplay({
    required LatLng userPos,
    required double headingDeg,
    required List<LatLng> route,
    double viewRadiusMeters = 180.0,
  }) {
    List<List<int>> screenPoints = [];
    const double metersPerLat = 111320.0;
    final double metersPerLon = 111320.0 * cos(userPos.latitude * pi / 180.0);

    final double rad = -headingDeg * pi / 180.0;
    final double cosA = cos(rad);
    final double sinA = sin(rad);
    final double scale = 55.0 / viewRadiusMeters;

    for (var pt in route) {
      double dx = (pt.longitude - userPos.longitude) * metersPerLon;
      double dy = (pt.latitude - userPos.latitude) * metersPerLat;

      double rotX = dx * cosA - dy * sinA;
      double rotY = dx * sinA + dy * cosA;

      int px = (rotX * scale).round().clamp(-75, 75);
      int py = (-rotY * scale).round().clamp(-75, 15);

      if (screenPoints.isEmpty ||
          (screenPoints.last[0] - px).abs() > 2 ||
          (screenPoints.last[1] - py).abs() > 2) {
        screenPoints.add([px, py]);
      }
      if (screenPoints.length >= 12) break;
    }
    return screenPoints;
  }

  // Szimuláció indítása (íróasztali teszthez)
  // Szimuláció indítása (reális ~55 km/h tempóval)
  void _toggleSimulation() {
    if (routePoints.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Előbb tervezz egy útvonalat!")),
      );
      return;
    }

    if (isSimulating) {
      simTimer?.cancel();
      setState(() => isSimulating = false);
      return;
    }

    // Útvonal sűrítése kb. 15 méteres lépésekre (15 m/s ≈ 54 km/h)
    List<LatLng> smoothPoints = [];
    const Distance dist = Distance();
    for (int i = 0; i < routePoints.length - 1; i++) {
      LatLng p1 = routePoints[i];
      LatLng p2 = routePoints[i + 1];
      double segDist = dist.as(LengthUnit.Meter, p1, p2);
      int steps = max(1, (segDist / 15.0).round());

      for (int s = 0; s < steps; s++) {
        double t = s / steps;
        smoothPoints.add(LatLng(
          p1.latitude + (p2.latitude - p1.latitude) * t,
          p1.longitude + (p2.longitude - p1.longitude) * t,
        ));
      }
    }
    smoothPoints.add(routePoints.last);

    setState(() {
      isSimulating = true;
      simIndex = 0;
    });

    simTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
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

      mapController.move(currentPos, 16.0);
      _updateNavigationAndSend();
    });
  }


  @override
  void dispose() {
    simTimer?.cancel();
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
        title: const Text("MotoNav Companion", style: TextStyle(color: Colors.white)),
        actions: [
          IconButton(
            icon: Icon(
              connectedDevice != null ? Icons.bluetooth_connected : Icons.bluetooth,
              color: connectedDevice != null ? Colors.greenAccent : Colors.orange,
            ),
            onPressed: _connectToEsp32,
          ),
        ],
      ),
      body: Column(
        children: [
          // Állapotsáv
          Container(
            width: double.infinity,
            color: Colors.black87,
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
            child: Text(
              bleStatus,
              style: TextStyle(
                color: connectedDevice != null ? Colors.greenAccent : Colors.orangeAccent,
                fontSize: 13,
              ),
            ),
          ),
          // Címkereső
          Padding(
            padding: const EdgeInsets.all(10.0),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: searchController,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      hintText: "Hová motorozunk? (pl. Dobogókő)",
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
                    padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
                  ),
                  child: const Icon(Icons.navigation, color: Colors.white),
                ),
              ],
            ),
          ),
          // Mapbox Térkép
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
                      child: const Icon(Icons.navigation, color: Colors.orange, size: 28),
                    ),
                  ],
                ),
              ],
            ),
          ),
          // Alsó vezérlőpanel
          Container(
            padding: const EdgeInsets.all(12),
            color: Colors.black,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                ElevatedButton.icon(
                  onPressed: _connectToEsp32,
                  icon: const Icon(Icons.bluetooth_searching),
                  label: const Text("ESP32 Csatlakozás"),
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
                ),
                ElevatedButton.icon(
                  onPressed: _toggleSimulation,
                  icon: Icon(isSimulating ? Icons.stop : Icons.play_arrow),
                  label: Text(isSimulating ? "Stop" : "Szimuláció"),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isSimulating ? Colors.red : Colors.blueGrey,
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
