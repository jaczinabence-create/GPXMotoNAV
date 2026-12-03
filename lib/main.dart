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

class SearchSuggestion {
  final String title;
  final String subtitle;
  final LatLng location;
  final double distanceKm;

  SearchSuggestion({
    required this.title,
    required this.subtitle,
    required this.location,
    required this.distanceKm,
  });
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
  final FocusNode searchFocusNode = FocusNode();

  BluetoothDevice? connectedDevice;
  BluetoothCharacteristic? navCharacteristic;
  StreamSubscription<Position>? positionStream;
  StreamSubscription<List<ScanResult>>? scanSubscription;
  Timer? simTimer;
  Timer? searchDebounce;

  String lang = 'hu';
  late String bleStatus;
  LatLng currentPos = const LatLng(47.4979, 19.0402);
  LatLng? destinationPos;
  String? destinationName;
  double currentHeading = 0.0;
  double currentSpeedKmh = 0.0;

  List<SearchSuggestion> suggestions = [];
  bool isSearchingPlaces = false;
  bool isSearchFocused = false;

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
      'search_hint': 'Keress utcát, várost, benzinkutat...',
      'addr_not_found': 'Nem található ilyen hely.',
      'plan_first': 'Előbb válassz egy úti célt!',
      'connect_btn': 'ESP32 Csatlakozás',
      'sim_start': 'Szimuláció',
      'sim_stop': 'Stop',
      'min': 'perc',
      'map_pin': 'Térképen kijelölt pont',
      'poi_fuel': 'Benzinkút',
      'poi_food': 'Étterem / Kávézó',
      'poi_shop': 'Bolt',
      'poi_parking': 'Parkoló',
    },
    'en': {
      'disconnected': 'Display disconnected',
      'searching': 'Scanning for ESP32...',
      'not_found': 'ESP32 display not found',
      'connected': 'Connected',
      'search_hint': 'Search street, town, fuel, POI...',
      'addr_not_found': 'Place not found.',
      'plan_first': 'Select a destination first!',
      'connect_btn': 'Connect ESP32',
      'sim_start': 'Simulate',
      'sim_stop': 'Stop',
      'min': 'min',
      'map_pin': 'Pinned location',
      'poi_fuel': 'Petrol station',
      'poi_food': 'Cafe / Food',
      'poi_shop': 'Supermarket',
      'poi_parking': 'Parking',
    },
  };

  String t(String key) => _strings[lang]![key] ?? key;

  @override
  void initState() {
    super.initState();
    bleStatus = t('disconnected');
    searchFocusNode.addListener(() {
      if (mounted) {
        setState(() {
          isSearchFocused = searchFocusNode.hasFocus;
        });
      }
    });
    _initPermissionsAndLocation();
  }

  void _toggleLanguage() {
    setState(() {
      lang = (lang == 'hu') ? 'en' : 'hu';
      if (connectedDevice != null) {
        String name = connectedDevice!.platformName.isNotEmpty
            ? connectedDevice!.platformName
            : "GPXMotoNAV-ESP32";
        bleStatus = "${t('connected')}:$name";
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
                      bleStatus = "${t('connected')}:$displayName";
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
      void _onSearchChanged(String value) {
    searchDebounce?.cancel();
    setState(() {});
    if (value.trim().length < 2) {
      setState(() {
        suggestions = [];
        isSearchingPlaces = false;
      });
      return;
    }

    setState(() => isSearchingPlaces = true);
    searchDebounce = Timer(const Duration(milliseconds: 250), () async {
      await _fetchNearbyAutocomplete(value.trim());
    });
  }

  Future<void> _fetchNearbyAutocomplete(String query) async {
    const Distance distCalc = Distance();
    List<SearchSuggestion> combined = [];

    final photonUrl = Uri.parse(
        "https://photon.komoot.io/api/?q=${Uri.encodeComponent(query)}&lat=${currentPos.latitude}&lon=${currentPos.longitude}&limit=8");
    final mapboxUrl = Uri.parse(
        "https://api.mapbox.com/geocoding/v5/mapbox.places/${Uri.encodeComponent(query)}.json?autocomplete=true&limit=6&language=$lang&proximity=${currentPos.longitude},${currentPos.latitude}&access_token=$mapboxToken");

    try {
      final responses = await Future.wait([
        http
            .get(photonUrl)
            .timeout(const Duration(seconds: 4))
            .catchError((_) => http.Response('', 500)),
        http
            .get(mapboxUrl)
            .timeout(const Duration(seconds: 4))
            .catchError((_) => http.Response('', 500)),
      ]);

      if (responses[0].statusCode == 200 && responses[0].body.isNotEmpty) {
        final pData = jsonDecode(responses[0].body);
        final features = pData['features'] as List? ?? [];
        for (var f in features) {
          final coords = f['geometry']['coordinates'] as List;
          final props = f['properties'] as Map<String, dynamic>? ?? {};
          final loc = LatLng(
              (coords[1] as num).toDouble(), (coords[0] as num).toDouble());

          final name =
              (props['name'] ?? props['street'] ?? props['city'] ?? "").toString();
          if (name.isEmpty) continue;

          List<String> subParts = [];
          if (props['street'] != null && props['street'] != name) {
            String st = props['street'].toString();
            if (props['housenumber'] != null) st += " ${props['housenumber']}";
            subParts.add(st);
          }
          if (props['postcode'] != null) {
            subParts.add(props['postcode'].toString());
          }
          if (props['city'] != null && props['city'] != name) {
            subParts.add(props['city'].toString());
          } else if (props['town'] != null && props['town'] != name) {
            subParts.add(props['town'].toString());
          } else if (props['village'] != null && props['village'] != name) {
            subParts.add(props['village'].toString());
          }

          final distKm = distCalc.as(LengthUnit.Meter, currentPos, loc) / 1000.0;
          combined.add(SearchSuggestion(
            title: name,
            subtitle: subParts.isNotEmpty
                ? subParts.join(", ")
                : (props['country'] ?? "").toString(),
            location: loc,
            distanceKm: distKm,
          ));
        }
      }

      if (responses[1].statusCode == 200 && responses[1].body.isNotEmpty) {
        final mData = jsonDecode(responses[1].body);
        final features = mData['features'] as List? ?? [];
        for (var f in features) {
          final coords = f['center'] as List;
          final loc = LatLng(
              (coords[1] as num).toDouble(), (coords[0] as num).toDouble());
          final fullName = (f['place_name'] ?? f['text'] ?? "").toString();
          final title = (f['text'] ?? fullName).toString();
          String subtitle = fullName;
          if (subtitle.startsWith("$title, ")) {
            subtitle = subtitle.substring(title.length + 2);
          }

          final distKm = distCalc.as(LengthUnit.Meter, currentPos, loc) / 1000.0;
          bool alreadyExists = combined.any((existing) =>
              distCalc.as(LengthUnit.Meter, existing.location, loc) < 120 &&
              existing.title.toLowerCase() == title.toLowerCase());

          if (!alreadyExists) {
            combined.add(SearchSuggestion(
              title: title,
              subtitle: subtitle,
              location: loc,
              distanceKm: distKm,
            ));
          }
        }
      }

      combined.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));

      if (mounted) {
        setState(() {
          suggestions = combined.take(8).toList();
          isSearchingPlaces = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => isSearchingPlaces = false);
    }
  }

  Future<void> _routeToDestination(LatLng destLatLng, String label) async {
    FocusScope.of(context).unfocus();
    setState(() {
      suggestions = [];
      isSearchFocused = false;
      destinationPos = destLatLng;
      destinationName = label;
      searchController.text = label;
    });

    final dirUrl = Uri.parse(
        "https://api.mapbox.com/directions/v5/mapbox/driving/${currentPos.longitude},${currentPos.latitude};${destLatLng.longitude},${destLatLng.latitude}?geometries=geojson&overview=full&steps=true&language=$lang&access_token=$mapboxToken");
    final dirRes = await http.get(dirUrl);
    if (dirRes.statusCode != 200) return;

    final dirData = jsonDecode(dirRes.body);
    final routes = dirData['routes'] as List;
    if (routes.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t('addr_not_found'))),
        );
      }
      return;
    }

    final route = routes[0];
    final coords = route['geometry']['coordinates'] as List;
    final legs = route['legs'] as List;

    setState(() {
      routePoints = coords.map((c) => LatLng(c[1], c[0])).toList();
      routeSteps = legs[0]['steps'] as List;
      totalRemainingKm = (route['distance'] as num) / 1000.0;
      totalEtaMin = max(1, ((route['duration'] as num) / 60.0).round());
      simIndex = 0;
    });

    final bounds =
        LatLngBounds.fromPoints([currentPos, destLatLng, ...routePoints]);
    mapController.fitCamera(
      CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(55)),
    );

    lastWaysFetchPos = null;
    await _fetchNearbyRoadsIfNeeded(currentPos);
    _updateNavigationAndSend();
  }

  void _clearRouteAndSearch() {
    simTimer?.cancel();
    setState(() {
      isSimulating = false;
      searchController.clear();
      suggestions = [];
      routePoints = [];
      routeSteps = [];
      destinationPos = null;
      destinationName = null;
      totalRemainingKm = 0.0;
      totalEtaMin = 0;
    });
    mapController.move(currentPos, 15.0);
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

    int startIdx = min(closestIdx + 1, routePoints.length - 1);
    List<LatLng> upcoming = [currentPos, ...routePoints.sublist(startIdx)];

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
    List<List<int>> screenPoints = [
      [0, 0]
    ];
    const double metersPerLat = 111320.0;
    final double metersPerLon = 111320.0 * cos(userPos.latitude * pi / 180.0);

    final double rad = -headingDeg * pi / 180.0;
    final double cosA = cos(rad);
    final double sinA = sin(rad);
    final double scale = 140.0 / viewRadiusMeters;

    for (var pt in route.skip(1)) {
      double dx = (pt.longitude - userPos.longitude) * metersPerLon;
      double dy = (pt.latitude - userPos.latitude) * metersPerLat;

      double rotX = dx * cosA - dy * sinA;
      double rotY = dx * sinA + dy * cosA;

      int px = (rotX * scale).round().clamp(-165, 165);
      int py = (-rotY * scale).round().clamp(-140, 50);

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
          if ((x2 - x1).abs() + (y2 - y1).abs() > 8) {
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

  void _triggerQuickPoiSearch(String keyword) {
    searchController.text = keyword;
    searchController.selection = TextSelection.fromPosition(
      TextPosition(offset: keyword.length),
    );
    _onSearchChanged(keyword);
  }

  @override
  void dispose() {
    simTimer?.cancel();
    searchDebounce?.cancel();
    scanSubscription?.cancel();
    positionStream?.cancel();
    searchFocusNode.dispose();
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
            padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 16),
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
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
            child: TextField(
              controller: searchController,
              focusNode: searchFocusNode,
              style: const TextStyle(color: Colors.white),
              onChanged: _onSearchChanged,
              onSubmitted: (val) async {
                if (suggestions.isNotEmpty) {
                  await _routeToDestination(
                      suggestions.first.location, suggestions.first.title);
                } else if (val.trim().isNotEmpty) {
                  await _fetchNearbyAutocomplete(val.trim());
                  if (suggestions.isNotEmpty) {
                    await _routeToDestination(
                        suggestions.first.location, suggestions.first.title);
                  }
                }
              },
              decoration: InputDecoration(
                hintText: t('search_hint'),
                hintStyle: const TextStyle(color: Colors.white54),
                prefixIcon: const Icon(Icons.search, color: Colors.orange),
                suffixIcon: isSearchingPlaces
                    ? const Padding(
                        padding: EdgeInsets.all(12.0),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.orange,
                          ),
                        ),
                      )
                    : (searchController.text.isNotEmpty ||
                            routePoints.isNotEmpty)
                        ? IconButton(
                            icon: const Icon(Icons.close,
                                color: Colors.white70),
                            onPressed: _clearRouteAndSearch,
                          )
                        : null,
                filled: true,
                fillColor: const Color(0xFF222222),
                contentPadding:
                    const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          if (isSearchFocused && searchController.text.length < 2)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                children: [
                  _poiChip(Icons.local_gas_station, t('poi_fuel')),
                  const SizedBox(width: 6),
                  _poiChip(Icons.restaurant, t('poi_food')),
                  const SizedBox(width: 6),
                  _poiChip(Icons.shopping_cart, t('poi_shop')),
                  const SizedBox(width: 6),
                  _poiChip(Icons.local_parking, t('poi_parking')),
                ],
              ),
            ),
          Expanded(
            child: Stack(
              children: [
                FlutterMap(
                  mapController: mapController,
                  options: MapOptions(
                    initialCenter: currentPos,
                    initialZoom: 14.0,
                    onTap: (_, __) {
                      if (searchFocusNode.hasFocus) {
                        searchFocusNode.unfocus();
                      }
                    },
                    onLongPress: (tapPosition, point) {
                      _routeToDestination(point, t('map_pin'));
                    },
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
                          width: 32,
                          height: 32,
                          child: const Icon(Icons.navigation,
                              color: Colors.orange, size: 28),
                        ),
                        if (destinationPos != null)
                          Marker(
                            point: destinationPos!,
                            width: 36,
                            height: 36,
                            child: const Icon(Icons.location_on,
                                color: Colors.redAccent, size: 34),
                          ),
                      ],
                    ),
                  ],
                ),
                if (suggestions.isNotEmpty)
                  Positioned(
                    top: 2,
                    left: 10,
                    right: 10,
                    child: Material(
                      color: const Color(0xFF1C1C1C),
                      elevation: 10,
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: Colors.orange.withOpacity(0.5), width: 1),
                        ),
                        constraints: const BoxConstraints(maxHeight: 310),
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: EdgeInsets.zero,
                          itemCount: suggestions.length,
                          separatorBuilder: (_, __) => const Divider(
                              height: 1, color: Colors.white12),
                          itemBuilder: (context, index) {
                            final item = suggestions[index];
                            return ListTile(
                              dense: true,
                              leading: const Icon(Icons.place,
                                  color: Colors.orangeAccent),
                              title: Text(
                                item.title,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                item.subtitle,
                                style: const TextStyle(
                                    color: Colors.white60, fontSize: 12),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.green.withOpacity(0.2),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  item.distanceKm < 1.0
                                      ? "${(item.distanceKm * 1000).round()} m"
                                      : "${item.distanceKm.toStringAsFixed(1)} km",
                                  style: const TextStyle(
                                      color: Colors.greenAccent,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold),
                                ),
                              ),
                              onTap: () => _routeToDestination(
                                  item.location, item.title),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                if (routePoints.isNotEmpty && suggestions.isEmpty)
                  Positioned(
                    bottom: 10,
                    left: 12,
                    right: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          vertical: 10, horizontal: 14),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.88),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: const Color(0xFFD4AF37), width: 1),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.route,
                              color: Colors.greenAccent, size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              destinationName ?? "",
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            "${totalRemainingKm.toStringAsFixed(1)} km • $totalEtaMin ${t('min')}",
                            style: const TextStyle(
                                color: Colors.greenAccent,
                                fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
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

  Widget _poiChip(IconData icon, String label) {
    return ActionChip(
      avatar: Icon(icon, size: 16, color: Colors.orangeAccent),
      label: Text(label,
          style: const TextStyle(color: Colors.white, fontSize: 12)),
      backgroundColor: const Color(0xFF262626),
      side: const BorderSide(color: Colors.white12),
      onPressed: () => _triggerQuickPoiSearch(label),
    );
  }
}
