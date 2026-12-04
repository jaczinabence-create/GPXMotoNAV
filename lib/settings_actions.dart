part of 'main.dart';

extension _SettingsActions on _MotoNavScreenState {
  String get _speedUnit => unitSystem == 'imperial' ? 'mph' : 'km/h';

  String _formatSpeed(double speedKmh) =>
      (unitSystem == 'imperial' ? speedKmh * 0.621371 : speedKmh)
          .round()
          .toString();

  String _formatDistance(double distanceKm) {
    if (unitSystem == 'imperial') {
      final miles = distanceKm * 0.621371;
      return miles < 0.1
          ? '${(distanceKm * 1000 * 3.28084).round()} ft'
          : '${miles.toStringAsFixed(1)} mi';
    }
    return distanceKm < 1.0
        ? '${(distanceKm * 1000).round()} m'
        : '${distanceKm.toStringAsFixed(1)} km';
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      lang = prefs.getString('language') ?? 'hu';
      mapMode = prefs.getString('map_mode') ?? 'auto';
      unitSystem = prefs.getString('unit_system') ?? 'metric';
    });
    _refreshMapTheme();
  }

  Future<void> _setLanguage(String value) async {
    setState(() {
      lang = value;
      bleStatus = connectedDevice != null
          ? "${t('connected')}:${connectedDevice!.platformName.isNotEmpty ? connectedDevice!.platformName : 'GPXMotoNAV-ESP32'}"
          : t('disconnected');
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('language', value);
    _updateNavigationAndSend();
  }

  Future<void> _setUnitSystem(String value) async {
    setState(() => unitSystem = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('unit_system', value);
    _updateNavigationAndSend();
  }

  Future<void> _setMapMode(String value) async {
    setState(() => mapMode = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('map_mode', value);
    _refreshMapTheme();
  }

  void _startThemeMonitor() {
    _refreshMapTheme();
    themeTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      _refreshMapTheme();
    });
  }

  void _refreshMapTheme() {
    bool night;
    if (mapMode == 'night') {
      night = true;
    } else if (mapMode == 'day') {
      night = false;
    } else {
      final now = DateTime.now();
      final sunrise = _sunTime(now, true);
      final sunset = _sunTime(now, false);
      night = now.isBefore(sunrise) || now.isAfter(sunset);
    }
    if (mounted && night != isNightMap) {
      setState(() => isNightMap = night);
    }
  }

  DateTime _sunTime(DateTime localDate, bool sunrise) {
    final utcDate = DateTime.utc(localDate.year, localDate.month, localDate.day);
    final n = utcDate.difference(DateTime.utc(localDate.year, 1, 1)).inDays + 1;
    final longitudeHour = currentPos.longitude / 15.0;
    final t = n + ((sunrise ? 6.0 : 18.0) - longitudeHour) / 24.0;
    final meanAnomaly = 0.9856 * t - 3.289;
    double trueLongitude = meanAnomaly +
        1.916 * sin(meanAnomaly * pi / 180.0) +
        0.020 * sin(2 * meanAnomaly * pi / 180.0) + 282.634;
    trueLongitude = (trueLongitude % 360 + 360) % 360;
    double rightAscension = atan(0.91764 * tan(trueLongitude * pi / 180.0)) * 180.0 / pi;
    rightAscension = (rightAscension % 360 + 360) % 360;
    rightAscension += (trueLongitude / 90).floor() * 90 -
        (rightAscension / 90).floor() * 90;
    rightAscension /= 15.0;
    final sinDeclination = 0.39782 * sin(trueLongitude * pi / 180.0);
    final cosDeclination = cos(asin(sinDeclination));
    final latitudeRad = currentPos.latitude * pi / 180.0;
    final cosHourAngle = (cos(90.833 * pi / 180.0) -
            sinDeclination * sin(latitudeRad)) /
        (cosDeclination * cos(latitudeRad));
    if (cosHourAngle > 1) return DateTime(localDate.year, localDate.month, localDate.day, 23, 59);
    if (cosHourAngle < -1) return DateTime(localDate.year, localDate.month, localDate.day);
    final hourAngle = sunrise
        ? 360.0 - acos(cosHourAngle) * 180.0 / pi
        : acos(cosHourAngle) * 180.0 / pi;
    final localMeanTime = hourAngle / 15.0 + rightAscension - 0.06571 * t - 6.622;
    final utcHour = (localMeanTime - longitudeHour + 24.0) % 24.0;
    final utcMinutes = (utcHour * 60).round();
    return utcDate.add(Duration(minutes: utcMinutes)).toLocal();
  }

  Widget _buildSettingsPage() {
    final isHu = lang == 'hu';
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Text(isHu ? 'BEÁLLÍTÁSOK' : 'SETTINGS',
              style: const TextStyle(color: Color(0xFFD4AF37), fontSize: 13,
                  fontWeight: FontWeight.w800, letterSpacing: 2)),
          const SizedBox(height: 8),
          Text(isHu ? 'Személyre szabás' : 'Personalisation',
              style: const TextStyle(color: Color(0xFFD9DDE3), fontSize: 25,
                  fontWeight: FontWeight.w700)),
          const SizedBox(height: 22),
          Card(
            color: const Color(0xFF171C23),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0xFF343B45))),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.language, color: Color(0xFFD4AF37)),
                  const SizedBox(width: 10),
                  Text(isHu ? 'Nyelv' : 'Language',
                      style: const TextStyle(color: Colors.white, fontSize: 17,
                          fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 12),
                RadioListTile<String>(
                  value: 'hu', groupValue: lang, activeColor: const Color(0xFFD4AF37),
                  contentPadding: EdgeInsets.zero, title: const Text('Magyar'),
                  onChanged: (v) { if (v != null) _setLanguage(v); }),
                RadioListTile<String>(
                  value: 'en', groupValue: lang, activeColor: const Color(0xFFD4AF37),
                  contentPadding: EdgeInsets.zero, title: const Text('English'),
                  onChanged: (v) { if (v != null) _setLanguage(v); }),
              ]),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            color: const Color(0xFF171C23),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0xFF343B45))),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.speed, color: Color(0xFFD4AF37)),
                  const SizedBox(width: 10),
                  Text(isHu ? 'Mértékegységek' : 'Units',
                      style: const TextStyle(color: Colors.white, fontSize: 17,
                          fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 8),
                RadioListTile<String>(
                  value: 'metric', groupValue: unitSystem,
                  activeColor: const Color(0xFFD4AF37),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Metric  •  km / km/h'),
                  onChanged: (v) { if (v != null) _setUnitSystem(v); }),
                RadioListTile<String>(
                  value: 'imperial', groupValue: unitSystem,
                  activeColor: const Color(0xFFD4AF37),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Imperial  •  mi / mph'),
                  onChanged: (v) { if (v != null) _setUnitSystem(v); }),
              ]),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            color: const Color(0xFF171C23),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0xFF343B45))),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(isNightMap ? Icons.nightlight_round : Icons.wb_sunny,
                      color: const Color(0xFFD4AF37)),
                  const SizedBox(width: 10),
                  Text(isHu ? 'Térkép megjelenése' : 'Map appearance',
                      style: const TextStyle(color: Colors.white, fontSize: 17,
                          fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 6),
                Text(isHu ? 'Válaszd ki, mikor váltson a térkép.' :
                    'Choose when the map switches its appearance.',
                    style: const TextStyle(color: Colors.white60, fontSize: 13)),
                const SizedBox(height: 10),
                RadioListTile<String>(
                  value: 'auto', groupValue: mapMode, activeColor: const Color(0xFFD4AF37),
                  contentPadding: EdgeInsets.zero,
                  title: Text(isHu ? 'Automatikus (napkelte / napnyugta)' : 'Automatic (sunrise / sunset)'),
                  onChanged: (v) { if (v != null) _setMapMode(v); }),
                RadioListTile<String>(
                  value: 'day', groupValue: mapMode, activeColor: const Color(0xFFD4AF37),
                  contentPadding: EdgeInsets.zero,
                  title: Text(isHu ? 'Mindig nappali' : 'Always daytime'),
                  onChanged: (v) { if (v != null) _setMapMode(v); }),
                RadioListTile<String>(
                  value: 'night', groupValue: mapMode, activeColor: const Color(0xFFD4AF37),
                  contentPadding: EdgeInsets.zero,
                  title: Text(isHu ? 'Mindig éjszakai' : 'Always nighttime'),
                  onChanged: (v) { if (v != null) _setMapMode(v); }),
                const SizedBox(height: 4),
                Row(children: [
                  Icon(Icons.circle, size: 9,
                      color: isNightMap ? const Color(0xFF8DA9D6) : const Color(0xFFE3BD55)),
                  const SizedBox(width: 8),
                  Text(isNightMap ? (isHu ? 'Éjszakai térkép aktív' : 'Night map active') :
                      (isHu ? 'Nappali térkép aktív' : 'Day map active'),
                      style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ]),
              ]),
            ),
          ),
          const SizedBox(height: 20),
          Center(child: Text('GPX motoNAV  •  1.0.0',
              style: TextStyle(color: Colors.white.withOpacity(0.35), fontSize: 11))),
        ],
      ),
    );
  }
}
