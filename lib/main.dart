import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'vector_map_engine.dart';
import 'startup_screen.dart';
import 'racing_ui.dart';
part 'location_actions.dart';
part 'bluetooth_actions.dart';
part 'firmware_update_actions.dart';
part 'search_actions.dart';
part 'navigation_actions.dart';
part 'simulation_actions.dart';
part 'settings_actions.dart';
part 'trip_actions.dart';
part 'telemetry_actions.dart';
part 'ride_analytics_actions.dart';
part 'ride_tools_actions.dart';
part 'service_log_actions.dart';


const String mapboxToken =
    "pk.eyJ1IjoiamFjemluYWJlbmNlIiwiYSI6ImNteDVkY3AzYjA2b2cyeXF3eGh6cGI2MzUifQ.wkWd_7EPYqVYWwAWJCkTeQ";

void main() {
  runApp(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark().copyWith(
      scaffoldBackgroundColor: const Color(0xFF080A0D),
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFFD4AF37),
        brightness: Brightness.dark,
        surface: const Color(0xFF171C23),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFF0D1117),
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: false,
        titleSpacing: 18,
      ),
      cardTheme: CardThemeData(
        color: racingPanel,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(13),
          side: const BorderSide(color: racingBorder),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: const Color(0xFF0D1117),
        indicatorColor: racingGold.withOpacity(0.18),
        labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
          color: states.contains(WidgetState.selected) ? racingGold : Colors.white54,
          fontSize: 11,
          fontWeight: states.contains(WidgetState.selected) ? FontWeight.w800 : FontWeight.w500,
          letterSpacing: 0.3,
        )),
        iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? racingGold : Colors.white54,
        )),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFF171C23),
        contentPadding: const EdgeInsets.symmetric(vertical: 14, horizontal: 14),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: const BorderSide(color: racingBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: const BorderSide(color: racingGold, width: 1.5),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        ),
      ),
    ),
    home: StartupScreen(
      destinationBuilder: (_) => const MotoNavScreen(),
    ),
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
  StreamSubscription<List<int>>? imuSubscription;
  bool imuOnline = false, imuCalibrated = false;
  double imuLeanAngleDeg = 0.0;
  double imuAx = 0.0, imuAy = 0.0, imuAz = 0.0;
  double imuGx = 0.0, imuGy = 0.0, imuGz = 0.0;
  DateTime? lastImuUpdate;
  double _previousImuAx = 0, _previousImuAy = 0, _previousImuAz = 0;
  DateTime? _previousImuSampleAt;
  DateTime? _lastJoltAt;
  StreamSubscription<Position>? positionStream;
  StreamSubscription<List<ScanResult>>? scanSubscription;
  StreamSubscription<BluetoothConnectionState>? connectionSubscription;
  Timer? simTimer;
  Timer? searchDebounce;
  Timer? themeTimer;
  Timer? tripSaveTimer;
  Timer? navSendTimer;
  Timer? bleReconnectTimer;
  Timer? gpsDeadReckonTimer;
  DateTime? lastDeadReckonAt;
  int bleReconnectAttempt = 0;
  bool isSendingNavigation = false;
  bool navUpdateQueued = false;

  String lang = 'hu';
  String mapMode = 'auto';
  String unitSystem = 'metric';
  String routePlanningMode = 'touring';
  bool avoidMotorways = false;
  LatLng? homePosition;
  String homeAddress = '';
  final TextEditingController homeAddressController = TextEditingController();
  bool isNightMap = false;
  bool speedLimitAlertEnabled = false;
  DateTime? lastSpeedAlertAt;
  double currentLongitudinalAccel = 0.0;
  double maxAcceleration = 0.0;
  double maxDeceleration = 0.0;
  double maxRecordedSpeedKmh = 0.0;
  double? previousGpsSpeedKmh;
  DateTime? previousGpsSampleAt;
  int selectedTab = 0;
  late String bleStatus;
  LatLng currentPos = const LatLng(54.0, -2.5);
  DateTime? _lastAcceptedGpsTime;
  LatLng? _lastAcceptedGpsPosition;
  double _lastAcceptedGpsSpeed = 0;
  double _lastAcceptedGpsAccuracy = 0;
  LatLng? destinationPos;
  String? destinationName;
  double currentHeading = 0.0;
  bool hasValidGpsHeading = false;
  double currentSpeedKmh = 0.0;
  int? currentSpeedLimitKmh;
  DateTime? lastSpeedLimitFetch;
  LatLng? lastSpeedLimitPosition;
  bool isRecordingTrip = false;
  DateTime? tripStartedAt;
  LatLng? tripStartPosition;
  List<Map<String, dynamic>> activeTripPoints = [];
  List<Map<String, dynamic>> savedTrips = [];
  List<Map<String, dynamic>> serviceEvents = [];
  String serviceLogSort = 'mileage';
  double tripMaxLeanDeg = 0, tripMaxGpsAccuracyM = 0, tripMaxJoltG = 0;
  int tripCornerCount = 0, tripStopCount = 0, tripGpsGapCount = 0;
  int tripStoppedSeconds = 0, tripGpsGapSeconds = 0, tripJoltCount = 0;
  bool tripInCorner = false, tripGapPending = false;
  DateTime? tripStopStartedAt, tripLastGpsFixAt;

  List<SearchSuggestion> suggestions = [];
  bool isSearchingPlaces = false;
  bool isSearchFocused = false;

  List<LatLng> routePoints = [];
  List<dynamic> routeSteps = [];
  List<double> routeCumulativeMeters = [];
  double routeProgressM = 0.0;
  DateTime? routeLastMatchAt;
  DateTime? offRouteSince;
  DateTime? lastRerouteAt;
  int offRouteFixCount = 0;
  bool isRerouting = false;
  double routeLateralMeters = 0.0;
  bool routeWrongWay = false;
  double totalRemainingKm = 0.0;
  int totalEtaMin = 0;

  final VectorRoadTileEngine vectorRoadTileEngine =
      VectorRoadTileEngine();
  List<VectorRoadFeature> cachedNearbyRoads = [];
  LatLng? lastWaysFetchPos;
  bool isFetchingWays = false;
  int roadFetchGeneration = 0;
  DateTime? lastWaysFetchAt;

  bool isSimulating = false;
  bool isConnecting = false;
  bool otaAccessPointRequested = false;
  bool isFirmwareUploading = false;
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
    _loadPreferences();
    _startThemeMonitor();
    _loadTripHistory();
    _loadServiceEvents();
    _startGpsDeadReckoning();
  }

  @override
  void dispose() {
    simTimer?.cancel();
    themeTimer?.cancel();
    tripSaveTimer?.cancel();
    navSendTimer?.cancel();
    bleReconnectTimer?.cancel();
    gpsDeadReckonTimer?.cancel();
    searchDebounce?.cancel();
    scanSubscription?.cancel();
    connectionSubscription?.cancel();
    imuSubscription?.cancel();
    positionStream?.cancel();
    searchFocusNode.dispose();
    homeAddressController.dispose();
    connectedDevice?.disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF080A0D),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0D1117),
        toolbarHeight: 62,
        title: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            RichText(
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
            const SizedBox(height: 3),
            const RacingStripe(width: 116, height: 3),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(
              connectedDevice != null
                  ? Icons.bluetooth_connected
                  : Icons.bluetooth,
              color:
                  connectedDevice != null ? Color(0xFF8DE0B5) : Color(0xFFD4AF37),
            ),
            onPressed: _connectToEsp32,
          ),
        ],
      ),
      body: IndexedStack(
        index: selectedTab,
        children: [
          Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 16),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFF1A2028), Color(0xFF11161D)],
              ),
              border: Border(bottom: BorderSide(color: Color(0xFF343B45))),
            ),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: connectedDevice != null ? const Color(0xFF8DE0B5) : racingGold,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: (connectedDevice != null ? const Color(0xFF8DE0B5) : racingGold).withOpacity(0.55),
                        blurRadius: 7,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    bleStatus.toUpperCase(),
                    style: TextStyle(
                      color: connectedDevice != null ? const Color(0xFF8DE0B5) : racingGold,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.1,
                    ),
                  ),
                ),
                const Text('SYSTEM  /  01', style: TextStyle(
                  color: Colors.white30, fontSize: 9, letterSpacing: 1.2, fontWeight: FontWeight.w700,
                )),
              ],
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
                prefixIcon: const Icon(Icons.search, color: Color(0xFFD4AF37)),
                suffixIcon: isSearchingPlaces
                    ? const Padding(
                        padding: EdgeInsets.all(12.0),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Color(0xFFD4AF37),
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
                fillColor: const Color(0xFF171C23),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(color: Color(0xFF34363D)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(color: Color(0xFFD4AF37), width: 1.4),
                ),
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
                  _poiChip(Icons.local_gas_station, t('poi_fuel'), 'fuel'),
                  const SizedBox(width: 6),
                  _poiChip(Icons.restaurant, t('poi_food'), 'food'),
                  const SizedBox(width: 6),
                  _poiChip(Icons.shopping_cart, t('poi_shop'), 'shop'),
                  const SizedBox(width: 6),
                  _poiChip(Icons.local_parking, t('poi_parking'), 'parking'),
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
                      // OpenStreetMap standard tiles: no API key required.
                      // Keep the visible attribution below the map.
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.motonav.app',
                      maxZoom: 19,
                      keepBuffer: 3,
                    ),
                    const RichAttributionWidget(
                      attributions: [
                        TextSourceAttribution('© OpenStreetMap contributors'),
                      ],
                    ),
                    if (routePoints.isNotEmpty)
                      PolylineLayer(
                        polylines: [
                          Polyline(
                            points: routePoints,
                            strokeWidth: 9.0,
                            color: Color(0xB8000000),
                          ),
                          Polyline(
                            points: routePoints,
                            strokeWidth: 5.0,
                            color: racingGold,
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
                              color: Color(0xFFD4AF37), size: 28),
                        ),
                        if (destinationPos != null)
                          Marker(
                            point: destinationPos!,
                            width: 36,
                            height: 36,
                            child: const Icon(Icons.location_on,
                                color: const Color(0xFFFF6B62), size: 34),
                          ),
                      ],
                    ),
                  ],
                ),
                Positioned(
                  top: 12,
                  left: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                    decoration: BoxDecoration(
                      color: const Color(0xF20D1015),
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(color: const Color(0xFF59616B)),
                      boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 12)],
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          _formatSpeed(currentSpeedKmh),
                          style: const TextStyle(
                            color: Color(0xFFD7DCE2),
                            fontSize: 28,
                            height: 1,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(_speedUnit, style: const TextStyle(
                            color: Color(0xFFD4AF37),
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          )),
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  top: 66,
                  left: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(color: const Color(0xF20D1015),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF59616B))),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(width: 34, height: 34,
                        decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle,
                          border: Border.all(color: const Color(0xFFE04444), width: 3)),
                        alignment: Alignment.center,
                        child: Text(currentSpeedLimitKmh == null ? '—' :
                          (unitSystem == 'imperial' ? (currentSpeedLimitKmh! * 0.621371).round().toString() : currentSpeedLimitKmh.toString()),
                          style: const TextStyle(color: Colors.black, fontSize: 14, fontWeight: FontWeight.w900))),
                      const SizedBox(width: 7),
                      Text(_speedUnit, style: const TextStyle(color: Color(0xFFD4AF37), fontSize: 10, fontWeight: FontWeight.bold)),
                    ]),
                  ),
                ),
                Positioned(
                  top: 68,
                  right: 12,
                  child: Material(
                    color: const Color(0xF20D1015),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => _navigateHome(),
                      child: Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: racingGold.withOpacity(0.8)),
                        ),
                        child: Icon(Icons.home_rounded,
                          color: homePosition == null ? Colors.white54 : racingGold,
                          size: 23),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 12,
                  right: 12,
                  child: Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: const Color(0xF20D1015),
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0xFF59616B)),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.navigation_rounded, color: Color(0xFFD4AF37), size: 18),
                        Text('${currentHeading.round()}°', style: const TextStyle(
                          color: Color(0xFFD7DCE2), fontSize: 9, fontWeight: FontWeight.bold,
                        )),
                      ],
                    ),
                  ),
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
                              color: Color(0xFFD4AF37).withOpacity(0.5), width: 1),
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
                                  color: Color(0xFFD4AF37)),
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
                                  _formatDistance(item.distanceKm),
                                  style: const TextStyle(
                                      color: Color(0xFF8DE0B5),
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
                              color: Color(0xFF8DE0B5), size: 22),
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
                            "${_formatDistance(totalRemainingKm)} • $totalEtaMin ${t('min')}",
                            style: const TextStyle(
                                color: Color(0xFF8DE0B5),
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
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF171D25), Color(0xFF0D1117)],
              ),
              border: Border(top: BorderSide(color: Color(0xFF343B45))),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                ElevatedButton.icon(
                  onPressed: _connectToEsp32,
                  icon: const Icon(Icons.bluetooth_searching),
                  label: Text(t('connect_btn')),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Color(0xFFD4AF37),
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
          _buildSettingsPage(),
          _buildTelemetryPage(),
          _buildRideToolsPage(),
          _buildTripHistoryPage(),
          _buildServiceLogPage(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        height: 68,
        backgroundColor: const Color(0xFF0D1117),
        indicatorColor: const Color(0xFFD4AF37).withOpacity(0.18),
        selectedIndex: selectedTab,
        onDestinationSelected: (index) => setState(() => selectedTab = index),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.map_outlined), selectedIcon: const Icon(Icons.map), label: lang == 'hu' ? 'Térkép' : 'Map'),
          NavigationDestination(icon: const Icon(Icons.settings_outlined), selectedIcon: const Icon(Icons.settings), label: lang == 'hu' ? 'Beállítások' : 'Settings'),
          NavigationDestination(icon: const Icon(Icons.sensors_outlined), selectedIcon: const Icon(Icons.sensors), label: lang == 'hu' ? 'Telemetria' : 'Telemetry'),
          NavigationDestination(icon: const Icon(Icons.build_outlined), selectedIcon: const Icon(Icons.build), label: lang == 'hu' ? 'Eszközök' : 'Tools'),
          NavigationDestination(icon: const Icon(Icons.route_outlined), selectedIcon: const Icon(Icons.route), label: lang == 'hu' ? 'Utak' : 'Trips'),
          NavigationDestination(icon: const Icon(Icons.handyman_outlined), selectedIcon: const Icon(Icons.handyman), label: lang == 'hu' ? 'Napló' : 'Log'),
        ],
      ),
    );
  }

  Widget _poiChip(IconData icon, String label, String category) {
    return ActionChip(
      avatar: Icon(icon, size: 16, color: Color(0xFFD4AF37)),
      label: Text(label,
          style: const TextStyle(color: Colors.white, fontSize: 12)),
      backgroundColor: const Color(0xFF262626),
      side: const BorderSide(color: Colors.white12),
      onPressed: () => _triggerQuickPoiSearch(category),
    );
  }
}
