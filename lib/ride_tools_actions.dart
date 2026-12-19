part of 'main.dart';

const _maintenanceKey = 'maintenance_items_v1';

extension _ExtraRideActions on _MotoNavScreenState {
  Future<void> _saveMaintenanceItems(List<Map<String, dynamic>> items) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_maintenanceKey, jsonEncode(items));
  }

  Future<List<Map<String, dynamic>>> _loadMaintenanceItems() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_maintenanceKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) { return []; }
  }

  String _makeGpxExport(Map<String, dynamic> trip) {
    final points = (trip['points'] as List? ?? []).whereType<Map>();
    final buffer = StringBuffer('<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1" creator="GPX motoNAV" xmlns="http://www.topografix.com/GPX/1/1"><trk><name>GPX motoNAV ride</name><trkseg>');
    for (final point in points) {
      final lat = (point['lat'] as num?)?.toString() ?? '';
      final lon = (point['lon'] as num?)?.toString() ?? '';
      final time = point['time']?.toString();
      if (lat.isEmpty || lon.isEmpty) continue;
      buffer.write('<trkpt lat="$lat" lon="$lon">');
      if (time != null) buffer.write('<time>$time</time>');
      buffer.write('</trkpt>');
    }
    buffer.write('</trkseg></trk></gpx>');
    return buffer.toString();
  }

  Future<void> _exportTripGpx(Map<String, dynamic> trip) async {
    final gpx = _makeGpxExport(trip);
    final started = DateTime.tryParse(trip['startedAt']?.toString() ?? '');
    final stamp = started == null
        ? 'ride'
        : '${started.year}${started.month.toString().padLeft(2, '0')}${started.day.toString().padLeft(2, '0')}';
    final path = await FilePicker.platform.saveFile(
      dialogTitle: lang == 'hu' ? 'GPX útvonal mentése' : 'Save GPX route',
      fileName: 'GPXMotoNAV_$stamp.gpx',
      type: FileType.custom,
      allowedExtensions: ['gpx'],
      bytes: Uint8List.fromList(utf8.encode(gpx)),
    );
    if (!mounted || path == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
      lang == 'hu' ? 'GPX fájl elmentve.' : 'GPX file saved.')));
  }

  Future<void> _importGpxDialog() async {
    final controller = TextEditingController();
    final isHu = lang == 'hu';
    final accepted = await showDialog<bool>(context: context, builder: (ctx) =>
      AlertDialog(
        title: Text(isHu ? 'GPX importálása' : 'Import GPX'),
        content: SizedBox(width: 420, child: TextField(
          controller: controller, minLines: 5, maxLines: 10,
          decoration: InputDecoration(hintText: isHu
            ? 'Illeszd be a GPX fájl teljes XML-tartalmát'
            : 'Paste the full XML content of your GPX file'),
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(isHu ? 'Mégse' : 'Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(isHu ? 'Betöltés' : 'Load')),
        ],
      ));
    if (accepted != true) { controller.dispose(); return; }
    try {
      final xml = controller.text;
      final pointTags = RegExp(r'<(?:[A-Za-z_][\w.-]*:)?trkpt\b([^>]*)>',
          caseSensitive: false).allMatches(xml);
      final points = <LatLng>[];
      for (final tag in pointTags) {
        final attributes = tag.group(1) ?? '';
        final latMatch = RegExp(r"""\blat\s*=\s*["']([^"']+)["']""",
            caseSensitive: false).firstMatch(attributes);
        final lonMatch = RegExp(r"""\blon\s*=\s*["']([^"']+)["']""",
            caseSensitive: false).firstMatch(attributes);
        final lat = double.tryParse(latMatch?.group(1) ?? '');
        final lon = double.tryParse(lonMatch?.group(1) ?? '');
        if (lat != null && lon != null && lat.isFinite && lon.isFinite &&
            lat >= -90 && lat <= 90 && lon >= -180 && lon <= 180) {
          points.add(LatLng(lat, lon));
        }
      }
      if (points.length < 2) throw const FormatException('No track points');
      setState(() {
        routePoints = points;
        routeSteps = [];
        destinationPos = null;
        destinationName = lang == 'hu' ? 'Importált GPX útvonal' : 'Imported GPX route';
        totalRemainingKm = 0;
        totalEtaMin = 0;
        selectedTab = 0;
      });
      _updateNavigationAndSend();
      mapController.fitCamera(CameraFit.bounds(bounds: LatLngBounds.fromPoints(points), padding: const EdgeInsets.all(50)));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        isHu ? '${points.length} GPX pont betöltve.' : '${points.length} GPX points loaded.')));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        isHu ? 'Érvénytelen GPX vagy nincs benne útvonal.' : 'Invalid GPX or no track found.')));
    } finally { controller.dispose(); }
  }

  Future<void> _showMaintenanceDialog() async {
    final items = await _loadMaintenanceItems();
    if (!mounted) return;
    final name = TextEditingController();
    final interval = TextEditingController(text: '5000');
    await showDialog<void>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, refresh) => AlertDialog(
        title: Text(lang == 'hu' ? 'Karbantartási napló' : 'Maintenance log'),
        content: SizedBox(width: 420, child: Column(mainAxisSize: MainAxisSize.min, children: [
          ...items.map((item) => ListTile(
            title: Text(item['name'].toString()),
            subtitle: Text('${item['interval']} km intervallum'),
            trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () {
              items.remove(item); refresh(() {}); _saveMaintenanceItems(items);
            }),
          )),
          TextField(controller: name, decoration: InputDecoration(labelText: lang == 'hu' ? 'Művelet (pl. olajcsere)' : 'Task (e.g. oil change)')),
          TextField(controller: interval, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: lang == 'hu' ? 'Intervallum km-ben' : 'Interval in km')),
          const SizedBox(height: 6),
          Text(lang == 'hu' ? 'A következő verzióban az aktuális kilométeróra-álláshoz is hozzárendelhető.' : 'Odometer-based due dates can be added in the next iteration.',
            style: const TextStyle(fontSize: 11, color: Colors.white54)),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(lang == 'hu' ? 'Bezárás' : 'Close')),
          ElevatedButton(onPressed: () {
            final km = int.tryParse(interval.text) ?? 0;
            if (name.text.trim().isEmpty || km <= 0) return;
            items.add({'name': name.text.trim(), 'interval': km});
            _saveMaintenanceItems(items); refresh(() {});
            name.clear(); interval.text = '5000';
          }, child: Text(lang == 'hu' ? 'Hozzáadás' : 'Add')),
        ],
      )));
    name.dispose(); interval.dispose();
  }

  Future<void> _showWeather() async {
    try {
      final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
        'latitude': currentPos.latitude.toString(),
        'longitude': currentPos.longitude.toString(),
        'current': 'temperature_2m,precipitation,wind_speed_10m',
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) throw Exception('HTTP ${response.statusCode}');
      final current = jsonDecode(response.body)['current'];
      if (!mounted) return;
      showDialog<void>(context: context, builder: (ctx) => AlertDialog(
        title: Text(lang == 'hu' ? 'Helyi időjárás' : 'Local weather'),
        content: Text('${current['temperature_2m']} °C\n'
          '${lang == 'hu' ? 'Csapadék' : 'Precipitation'}: ${current['precipitation']} mm\n'
          '${lang == 'hu' ? 'Szél' : 'Wind'}: ${current['wind_speed_10m']} km/h'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        lang == 'hu' ? 'Az időjárási adatok most nem érhetők el.' : 'Weather data unavailable right now.')));
    }
  }

  Widget _buildRideToolsPage() => SafeArea(child: ListView(padding: const EdgeInsets.all(18), children: [
    RacingPageHeader(eyebrow: 'GPX / GARAGE TOOLS',
      title: lang == 'hu' ? 'Túra eszközök' : 'Ride tools',
      subtitle: lang == 'hu' ? 'Útvonalak, karbantartás és környezeti adatok' : 'Routes, maintenance and local conditions',
      horizontalPadding: 0),
    Card(color: racingPanel, child: Column(children: [
      ListTile(leading: const Icon(Icons.file_upload_outlined, color: Color(0xFFD4AF37)),
        title: Text(lang == 'hu' ? 'GPX importálása' : 'Import GPX'),
        subtitle: Text(lang == 'hu' ? 'GPX XML beillesztése' : 'Paste GPX XML content'),
        onTap: _importGpxDialog),
      const Divider(height: 1),
      ListTile(leading: const Icon(Icons.build_circle_outlined, color: Color(0xFFD4AF37)),
        title: Text(lang == 'hu' ? 'Karbantartási napló' : 'Maintenance log'),
        subtitle: Text(lang == 'hu' ? 'Olaj, fékfolyadék, lánc és egyéb munkák' : 'Oil, brake fluid, chain and other jobs'),
        onTap: _showMaintenanceDialog),
      const Divider(height: 1),
      ListTile(leading: const Icon(Icons.cloud_outlined, color: Color(0xFFD4AF37)),
        title: Text(lang == 'hu' ? 'Időjárás most' : 'Current weather'),
        subtitle: Text(lang == 'hu' ? 'Hőmérséklet, csapadék, szél' : 'Temperature, precipitation, wind'),
        onTap: _showWeather),
      const Divider(height: 1),
      ListTile(leading: const Icon(Icons.sensors, color: Color(0xFFD4AF37)),
        title: Text('TPMS'),
        subtitle: Text(lang == 'hu' ? 'Külső Bluetooth szenzor szükséges – integráció előkészítve' : 'External Bluetooth sensors required – integration pending')),
    ])),
  ]));
}
