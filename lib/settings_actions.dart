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
      homeAddress = prefs.getString('home_address') ?? '';
      speedLimitAlertEnabled = prefs.getBool('speed_limit_alert_enabled') ?? false;
      homeAddressController.text = homeAddress;
      final homeLat = prefs.getDouble('home_lat');
      final homeLon = prefs.getDouble('home_lon');
      homePosition = homeLat != null && homeLon != null
          ? LatLng(homeLat, homeLon) : null;
    });
    _refreshMapTheme();
  }

  Future<void> _setSpeedLimitAlert(bool enabled) async {
    setState(() => speedLimitAlertEnabled = enabled);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('speed_limit_alert_enabled', enabled);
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

  Future<void> _saveHomeAddress() async {
    final enteredAddress = homeAddressController.text.trim();
    if (enteredAddress.isEmpty) { await _clearHomeAddress(); return; }
    FocusScope.of(context).unfocus();
    try {
      // Apartment/unit numbers are useful as the saved label, but geocoders
      // generally locate the building rather than an individual flat.
      final lookupAddress = enteredAddress.replaceFirst(
        RegExp(r'^\s*(flat|apartment|apt|unit)\s*[\w-]+\s*,?\s*', caseSensitive: false),
        '',
      ).trim();
      final encodedQuery = Uri.encodeComponent(lookupAddress);
      final uri = Uri.parse(
        'https://api.mapbox.com/geocoding/v5/mapbox.places/$encodedQuery.json'
        '?autocomplete=false&limit=10&types=address,poi&language=$lang'
        '&proximity=${currentPos.longitude},${currentPos.latitude}'
        '&access_token=$mapboxToken',
      );
      final response = await http.get(uri).timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) {
        throw Exception('Geocoding HTTP ${response.statusCode}');
      }
      final data = jsonDecode(response.body);
      final features = data is Map ? data['features'] as List? ?? [] : [];
      if (features.isEmpty) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(lang == 'hu'
          ? 'Nem találtam pontos épület- vagy címpontot. Próbáld a lakásszám nélkül, az épület nevével és az utcával.'
          : 'No precise building or address result found. Try without the flat number, using the building name and street.')));
        return;
      }

      // Prefer the result matching the most parts of the supplied address.
      final tokens = lookupAddress
          .toLowerCase()
          .split(RegExp(r'[^a-z0-9áéíóöőúüű]+'))
          .where((token) => token.length > 1)
          .toSet();
      Map? bestFeature;
      var bestScore = -1;
      for (final raw in features) {
        if (raw is! Map) continue;
        final feature = raw;
        final searchable = '${feature['text'] ?? ''} ${feature['place_name'] ?? ''} ${feature['address'] ?? ''}'.toLowerCase();
        final matched = tokens.where((token) => searchable.contains(token)).length;
        final placeTypes = feature['place_type'] is List ? feature['place_type'] as List : [];
        final typeBonus = placeTypes.contains('poi') ? 2 : (placeTypes.contains('address') ? 1 : 0);
        final score = matched * 10 + typeBonus;
        if (score > bestScore) {
          bestScore = score;
          bestFeature = feature;
        }
      }
      if (bestFeature == null || bestScore < 20) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(lang == 'hu'
          ? 'Nem találtam elég pontos egyezést. Ellenőrizd az épület nevét és az utcát.'
          : 'No sufficiently accurate match found. Check the building name and street.')));
        return;
      }
      final coords = bestFeature['center'] as List;
      final point = LatLng((coords[1] as num).toDouble(), (coords[0] as num).toDouble());
      // Keep exactly what the rider entered, including Flat 8.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('home_address', enteredAddress);
      await prefs.setDouble('home_lat', point.latitude);
      await prefs.setDouble('home_lon', point.longitude);
      if (!mounted) return;
      setState(() {
        homePosition = point;
        homeAddress = enteredAddress;
        homeAddressController.text = enteredAddress;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(lang == 'hu'
        ? 'Otthoni cím elmentve. A térképpont az épületet jelöli.'
        : 'Home address saved. The map pin marks the building.')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(lang == 'hu'
        ? 'Nem sikerült menteni a címet: $error'
        : 'Could not save address: $error')));
    }
  }

  Future<void> _clearHomeAddress() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('home_address'); await prefs.remove('home_lat'); await prefs.remove('home_lon');
    if (!mounted) return;
    setState(() { homeAddress = ''; homePosition = null; homeAddressController.clear(); });
  }

  Future<void> _navigateHome() async {
    if (homePosition == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(lang == 'hu' ? 'Előbb add meg az otthoni címet a Beállításokban.' : 'Set your home address in Settings first.')));
      return;
    }
    await _routeToDestination(homePosition!, lang == 'hu' ? 'Haza • $homeAddress' : 'Home • $homeAddress');
  }
  Widget _buildSettingsPage() {
    final isHu = lang == 'hu';
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          RacingPageHeader(
            eyebrow: isHu ? 'GPX / VEZÉRLŐPULT' : 'GPX / CONTROL PANEL',
            title: isHu ? 'Beállítások' : 'Settings',
            subtitle: isHu ? 'A motoros rendszer személyre szabása' : 'Personalise your ride system',
            horizontalPadding: 0,
          ),
          Card(
            color: racingPanel,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: racingBorder)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.home_rounded, color: Color(0xFFD4AF37)),
                  const SizedBox(width: 10),
                  Text(isHu ? 'Otthoni cím' : 'Home address',
                    style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 8),
                Text(isHu ? 'Ezt a címet nyitja meg a térképen a Haza gomb.' : 'The Home button on the map will route to this address.',
                  style: const TextStyle(color: Colors.white60, fontSize: 13)),
                const SizedBox(height: 12),
                TextField(
                  controller: homeAddressController,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _saveHomeAddress(),
                  decoration: InputDecoration(
                    hintText: isHu ? 'Pl. 10 High Street, Winchester' : 'e.g. 10 High Street, Winchester',
                    prefixIcon: const Icon(Icons.location_on_outlined, color: Color(0xFFD4AF37)),
                    suffixIcon: homeAddress.isNotEmpty
                      ? IconButton(icon: const Icon(Icons.clear), onPressed: _clearHomeAddress) : null,
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _saveHomeAddress,
                    icon: const Icon(Icons.save_outlined),
                    label: Text(isHu ? 'Otthoni cím mentése' : 'Save home address'),
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD4AF37), foregroundColor: Colors.black),
                  )),
                if (homeAddress.isNotEmpty)
                  Padding(padding: const EdgeInsets.only(top: 8),
                    child: Row(children: [
                      const Icon(Icons.check_circle, size: 15, color: Color(0xFF8DE0B5)),
                      const SizedBox(width: 6),
                      Expanded(child: Text(homeAddress, style: const TextStyle(color: Colors.white70, fontSize: 12))),
                    ])),
              ]),
            ),
          ),
          Card(
            color: racingPanel,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: racingBorder)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.system_update_alt, color: Color(0xFFD4AF37)),
                  const SizedBox(width: 10),
                  Text(isHu ? 'ESP32 firmware frissítés' : 'ESP32 firmware update',
                    style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 8),
                Text(isHu
                    ? 'Vezeték nélküli frissítés Wi-Fi-n keresztül. Első alkalommal az OTA-képes firmware-t még USB-n kell telepíteni.'
                    : 'Wireless update over Wi-Fi. The first OTA-enabled firmware must still be installed over USB.',
                  style: const TextStyle(color: Colors.white60, fontSize: 12)),
                const SizedBox(height: 12),
                SizedBox(width: double.infinity, child: ElevatedButton.icon(
                  onPressed: connectedDevice != null && !isFirmwareUploading ? _requestOtaMode : null,
                  icon: const Icon(Icons.wifi),
                  label: Text(isHu ? 'Frissítő Wi-Fi indítása' : 'Start update Wi-Fi'),
                  style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD4AF37), foregroundColor: Colors.black),
                )),
                if (otaAccessPointRequested) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF101820),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: racingBorder),
                    ),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(isHu ? '1. Csatlakozz a telefon Wi-Fi beállításaiban:' : '1. Connect in your phone Wi-Fi settings:',
                        style: const TextStyle(color: Colors.white70, fontSize: 12)),
                      const SizedBox(height: 6),
                      const SelectableText('GPXMotoNAV-UPDATE',
                        style: TextStyle(color: Color(0xFFD4AF37), fontWeight: FontWeight.bold)),
                      const SelectableText('Jelszó: GPXnav-OTA-26',
                        style: TextStyle(color: Colors.white70, fontSize: 12)),
                      const SizedBox(height: 6),
                      Text(isHu ? 'Ha a telefon internet nélküli hálózatra figyelmeztet, válaszd a kapcsolat megtartását.' : 'If Android warns that this network has no internet, choose to stay connected.',
                        style: const TextStyle(color: Colors.white54, fontSize: 11)),
                    ]),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(width: double.infinity, child: OutlinedButton.icon(
                    onPressed: isFirmwareUploading ? null : _selectAndUploadFirmware,
                    icon: isFirmwareUploading
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.upload_file),
                    label: Text(isFirmwareUploading
                        ? (isHu ? 'Firmware feltöltése...' : 'Uploading firmware...')
                        : (isHu ? 'Firmware .bin kiválasztása és feltöltése' : 'Select and upload firmware .bin')),
                  )),
                  const SizedBox(height: 12),
                  SizedBox(width: double.infinity, child: OutlinedButton.icon(
                    onPressed: isFirmwareUploading ? null : _selectAndUploadMap,
                    icon: const Icon(Icons.map_outlined),
                    label: Text(isHu
                        ? 'UK offline térkép (.gpm) feltöltése'
                        : 'Upload UK offline map (.gpm)'),
                  )),
                  if (isMapUploading) ...[
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(child: Text(
                        mapUploadProgress >= 1.0
                            ? (isHu ? 'Fájl elküldve – ESP32 ellenőrzi...' : 'File sent – ESP32 is validating...')
                            : (isHu ? 'Térkép feltöltése' : 'Uploading map'),
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      )),
                      Text('${(mapUploadProgress * 100).round()}%',
                        style: const TextStyle(color: Color(0xFFD4AF37),
                          fontSize: 13, fontWeight: FontWeight.bold)),
                    ]),
                    const SizedBox(height: 7),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: mapUploadProgress,
                        minHeight: 8,
                        backgroundColor: Colors.white12,
                        valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFD4AF37)),
                      ),
                    ),
                  ],
                  const SizedBox(height: 5),
                  Text(isHu
                      ? 'A térképcsomagból a GPXMotoNAV-UK.gpm fájlt válaszd ki. A feltöltés után a kijelző ellenőrzi, majd újraindul.'
                      : 'Select GPXMotoNAV-UK.gpm from the map package. The display validates it and restarts after upload.',
                    style: const TextStyle(color: Colors.white54, fontSize: 11)),
                  const SizedBox(height: 6),
                  Text(isHu
                      ? 'A GitHub Actions firmware ZIP-ből a GPXMotoNAV_S3.ino.bin fájlt válaszd ki, ne a merged fájlt.'
                      : 'From the GitHub Actions firmware ZIP, select GPXMotoNAV_S3.ino.bin, not the merged image.',
                    style: const TextStyle(color: Colors.white54, fontSize: 11)),
                ],
              ]),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            color: racingPanel,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: racingBorder)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.usb_rounded, color: Color(0xFFD4AF37)),
                  const SizedBox(width: 10),
                  Text(isHu ? 'Offline térkép USB-kábellel' : 'Offline map over USB cable',
                    style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 8),
                Text(isHu
                    ? 'Közvetlen USB-C adatkapcsolat az ESP32-S3 és a telefon között. Nagy térképfájlokhoz ajánlott; a Wi-Fi-s feltöltés ettől függetlenül megmarad.'
                    : 'Direct USB-C data connection between the phone and ESP32-S3. Recommended for large map files; Wi-Fi upload remains available too.',
                  style: const TextStyle(color: Colors.white60, fontSize: 12)),
                const SizedBox(height: 12),
                SizedBox(width: double.infinity, child: OutlinedButton.icon(
                  onPressed: isUsbMapUploading ? null : _selectAndUploadMapUsb,
                  icon: isUsbMapUploading
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.usb_rounded),
                  label: Text(isUsbMapUploading
                      ? (isHu ? 'USB-s térképfeltöltés...' : 'Uploading map over USB...')
                      : (isHu ? 'Térkép kiválasztása és küldése USB-n' : 'Select map and send over USB')),
                )),
                if (isUsbMapUploading) ...[
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: Text(isHu ? 'ESP32 által visszaigazolt írás' : 'Bytes acknowledged by ESP32',
                      style: const TextStyle(color: Colors.white70, fontSize: 12))),
                    Text('${(usbMapUploadProgress * 100).round()}%',
                      style: const TextStyle(color: Color(0xFFD4AF37), fontWeight: FontWeight.bold)),
                  ]),
                  const SizedBox(height: 7),
                  ClipRRect(borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(value: usbMapUploadProgress, minHeight: 8,
                      backgroundColor: Colors.white12,
                      valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFD4AF37)))),
                ],
              ]),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            color: racingPanel,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: racingBorder)),
            child: SwitchListTile(
              value: speedLimitAlertEnabled,
              onChanged: _setSpeedLimitAlert,
              activeColor: const Color(0xFFD4AF37),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              secondary: const Icon(Icons.speed, color: Color(0xFFD4AF37)),
              title: Text(isHu ? 'Sebességhatár-riasztás' : 'Speed limit alert',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              subtitle: Text(isHu
                ? 'Figyelmeztetés, ha a GPS-sebesség meghaladja az útra jelzett korlátot.'
                : 'Warn when GPS speed exceeds the mapped road limit.',
                style: const TextStyle(color: Colors.white60, fontSize: 12)),
            ),
          ),
          const SizedBox(height: 14),
          const SizedBox(height: 14),
          Card(
            color: racingPanel,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: racingBorder)),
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
            color: racingPanel,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: racingBorder)),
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
            color: racingPanel,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: racingBorder)),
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
          const SizedBox(height: 18),
          Center(
            child: Text(
              isHu
                  ? 'Térképadatok: © OpenFreeMap · © OpenMapTiles · © OpenStreetMap közreműködők'
                  : 'Map data: © OpenFreeMap · © OpenMapTiles · © OpenStreetMap contributors',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ),
          const SizedBox(height: 10),
          Center(child: Text('GPX motoNAV  •  1.1.1',
              style: TextStyle(color: Colors.white.withOpacity(0.35), fontSize: 11))),
        ],
      ),
    );
  }
}
