part of 'main.dart';

const String _serviceEventsKey = 'service_events_v1';
const Map<String, String> _serviceEventLabelsHu = {
  'oil': 'Olajcsere', 'oil_filter': 'Olajszűrőcsere', 'air_filter': 'Levegőszűrő',
  'spark_plugs': 'Gyertyacsere', 'brake_pads': 'Fékbetétcsere',
  'brake_discs': 'Féktárcsacsere', 'brake_fluid': 'Fékfolyadék',
  'chain': 'Lánc és lánckerék', 'tyres': 'Gumicsere', 'coolant': 'Hűtőfolyadék',
  'refuelling': 'Tankolás', 'repair': 'Javítás', 'inspection': 'Ellenőrzés', 'other': 'Egyéb',
};
const Map<String, String> _serviceEventLabelsEn = {
  'oil': 'Oil change', 'oil_filter': 'Oil filter', 'air_filter': 'Air filter',
  'spark_plugs': 'Spark plugs', 'brake_pads': 'Brake pads',
  'brake_discs': 'Brake discs', 'brake_fluid': 'Brake fluid',
  'chain': 'Chain and sprockets', 'tyres': 'Tyres', 'coolant': 'Coolant',
  'refuelling': 'Refuelling', 'repair': 'Repair', 'inspection': 'Inspection', 'other': 'Other',
};

extension _ServiceLogActions on _MotoNavScreenState {
  Map<String, String> get _serviceLabels => lang == 'hu' ? _serviceEventLabelsHu : _serviceEventLabelsEn;

  Future<void> _loadServiceEvents() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_serviceEventsKey);
    if (!mounted || raw == null) return;
    try {
      final decoded = jsonDecode(raw) as List;
      setState(() => serviceEvents = decoded.whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item)).toList());
    } catch (_) {}
  }

  Future<void> _persistServiceEvents() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_serviceEventsKey, jsonEncode(serviceEvents));
  }

  String _serviceDateLabel(String? raw) {
    final date = DateTime.tryParse(raw ?? '');
    if (date == null) return '—';
    return '\${date.day.toString().padLeft(2, '0')}.\${date.month.toString().padLeft(2, '0')}.\${date.year}';
  }

  Future<void> _showServiceEventDialog({Map<String, dynamic>? existing}) async {
    final isHu = lang == 'hu';
    final mileage = TextEditingController(text: existing?['mileage']?.toString() ?? '');
    final notes = TextEditingController(text: existing?['notes']?.toString() ?? '');
    final litres = TextEditingController(text: existing?['litres']?.toString() ?? '');
    final cost = TextEditingController(text: existing?['cost']?.toString() ?? '');
    String type = existing?['type']?.toString() ?? 'oil';
    DateTime date = DateTime.tryParse(existing?['date']?.toString() ?? '') ?? DateTime.now();
    bool fullTank = existing?['fullTank'] == true;
    final formKey = GlobalKey<FormState>();

    await showDialog<void>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, refresh) {
        final isFuel = type == 'refuelling';
        return AlertDialog(
          title: Text(existing == null ? (isHu ? 'Új esemény' : 'New event') :
            (isHu ? 'Esemény szerkesztése' : 'Edit event')),
          content: SizedBox(width: 440, child: SingleChildScrollView(child: Form(
            key: formKey,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              DropdownButtonFormField<String>(
                value: type, isExpanded: true,
                decoration: InputDecoration(labelText: isHu ? 'Esemény' : 'Event'),
                items: _serviceLabels.entries.map((entry) =>
                  DropdownMenuItem(value: entry.key, child: Text(entry.value))).toList(),
                onChanged: (value) => refresh(() => type = value ?? type),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: mileage, keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: isHu ? 'Kilométeróra (mérföld)' : 'Odometer (miles)', hintText: 'e.g. 12450'),
                validator: (value) {
                  final parsed = int.tryParse((value ?? '').trim());
                  return parsed == null || parsed < 0 ? (isHu ? 'Adj meg érvényes mérföldállást.' : 'Enter valid mileage.') : null;
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.calendar_month, color: Color(0xFFD4AF37)),
                title: Text(isHu ? 'Dátum' : 'Date'),
                subtitle: Text(_serviceDateLabel(date.toIso8601String())),
                trailing: const Icon(Icons.edit_calendar, color: Colors.white54),
                onTap: () async {
                  final picked = await showDatePicker(context: ctx, initialDate: date,
                    firstDate: DateTime(1970), lastDate: DateTime(2100));
                  if (picked != null) refresh(() => date = picked);
                },
              ),
              if (isFuel) ...[
                TextFormField(
                  controller: litres,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: isHu ? 'Tankolt mennyiség (liter)' : 'Fuel added (litres)'),
                  validator: (value) {
                    if ((value ?? '').trim().isEmpty) return null;
                    final parsed = double.tryParse(value!.replaceAll(',', '.'));
                    return parsed == null || parsed <= 0 ? (isHu ? 'Adj meg érvényes litermennyiséget.' : 'Enter valid litres.') : null;
                  },
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero, value: fullTank,
                  onChanged: (value) => refresh(() => fullTank = value ?? false),
                  title: Text(isHu ? 'Tele tankolás' : 'Filled to full'),
                  controlAffinity: ListTileControlAffinity.leading,
                ),
              ],
              TextFormField(
                controller: cost, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: isHu ? 'Költség (£) – opcionális' : 'Cost (£) – optional'),
              ),
              const SizedBox(height: 8),
              TextFormField(controller: notes, minLines: 2, maxLines: 4,
                decoration: InputDecoration(labelText: isHu ? 'Megjegyzés – opcionális' : 'Notes – optional',
                  hintText: isHu ? 'Pl. 10W-40, alkatrész...' : 'e.g. oil grade, parts...')),
            ]),
          ))),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(isHu ? 'Mégse' : 'Cancel')),
            ElevatedButton(onPressed: () async {
              if (!(formKey.currentState?.validate() ?? false)) return;
              final event = <String, dynamic>{
                'id': existing?['id'] ?? DateTime.now().microsecondsSinceEpoch.toString(),
                'type': type, 'mileage': int.parse(mileage.text.trim()),
                'date': DateTime(date.year, date.month, date.day).toIso8601String(),
                'notes': notes.text.trim(),
                'cost': double.tryParse(cost.text.trim().replaceAll(',', '.')),
                if (isFuel) 'litres': double.tryParse(litres.text.trim().replaceAll(',', '.')),
                if (isFuel) 'fullTank': fullTank,
              };
              setState(() {
                final index = serviceEvents.indexWhere((item) => item['id'] == event['id']);
                if (index >= 0) { serviceEvents[index] = event; } else { serviceEvents.add(event); }
              });
              await _persistServiceEvents();
              if (ctx.mounted) Navigator.pop(ctx);
            }, child: Text(isHu ? 'Mentés' : 'Save')),
          ],
        );
      },
    ));
    mileage.dispose(); notes.dispose(); litres.dispose(); cost.dispose();
  }

  Future<void> _deleteServiceEvent(Map<String, dynamic> event) async {
    final isHu = lang == 'hu';
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(isHu ? 'Esemény törlése?' : 'Delete event?'),
      content: Text(_serviceLabels[event['type']] ?? (isHu ? 'Egyéb' : 'Other')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(isHu ? 'Mégse' : 'Cancel')),
        ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(isHu ? 'Törlés' : 'Delete')),
      ],
    ));
    if (confirmed != true) return;
    setState(() => serviceEvents.removeWhere((item) => item['id'] == event['id']));
    await _persistServiceEvents();
  }

  Widget _buildServiceLogPage() {
    final isHu = lang == 'hu';
    final sorted = List<Map<String, dynamic>>.from(serviceEvents);
    sorted.sort((a, b) {
      if (serviceLogSort == 'event') {
        final left = _serviceLabels[a['type']?.toString()] ?? '';
        final right = _serviceLabels[b['type']?.toString()] ?? '';
        final byEvent = left.compareTo(right);
        return byEvent != 0 ? byEvent : ((b['mileage'] as num?)?.toInt() ?? 0)
            .compareTo((a['mileage'] as num?)?.toInt() ?? 0);
      }
      return ((b['mileage'] as num?)?.toInt() ?? 0)
          .compareTo((a['mileage'] as num?)?.toInt() ?? 0);
    });
    final fuelCount = sorted.where((event) => event['type'] == 'refuelling').length;
    return SafeArea(child: Column(children: [
      Padding(padding: const EdgeInsets.fromLTRB(18, 8, 18, 10), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          RacingPageHeader(eyebrow: 'GPX / GARAGE HISTORY',
            title: isHu ? 'Szerviznapló' : 'Service log',
            subtitle: isHu ? 'Karbantartások, javítások és tankolások' : 'Maintenance, repairs and fuel stops',
            horizontalPadding: 0),
          Row(children: [
            Expanded(child: _serviceLogStat(isHu ? 'SZERVIZ' : 'SERVICE', (sorted.length - fuelCount).toString())),
            const SizedBox(width: 8),
            Expanded(child: _serviceLogStat(isHu ? 'TANKOLÁS' : 'FUEL STOPS', fuelCount.toString())),
            const SizedBox(width: 8),
            Expanded(child: _serviceLogStat(isHu ? 'ÖSSZES' : 'TOTAL', sorted.length.toString())),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Text(isHu ? 'RENDEZÉS' : 'SORT BY',
              style: const TextStyle(color: Colors.white38, fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 0.8)),
            const SizedBox(width: 10),
            DropdownButton<String>(
              value: serviceLogSort,
              dropdownColor: const Color(0xFF171C23),
              underline: const SizedBox.shrink(),
              style: const TextStyle(color: Colors.white, fontSize: 12),
              items: [
                DropdownMenuItem(value: 'mileage', child: Text(isHu ? 'Mérföldállás' : 'Mileage')),
                DropdownMenuItem(value: 'event', child: Text(isHu ? 'Esemény típusa' : 'Event type')),
              ],
              onChanged: (value) => setState(() => serviceLogSort = value ?? 'mileage'),
            ),
          ]),
          const SizedBox(height: 2),
          SizedBox(width: double.infinity, child: ElevatedButton.icon(
            onPressed: () => _showServiceEventDialog(), icon: const Icon(Icons.add),
            label: Text(isHu ? 'Új esemény hozzáadása' : 'Add new event'),
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD4AF37), foregroundColor: Colors.black),
          )),
        ],
      )),
      Expanded(child: sorted.isEmpty
        ? Center(child: Padding(padding: const EdgeInsets.all(28), child: Column(
            mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.build_circle_outlined, size: 48, color: Colors.white24),
              const SizedBox(height: 12),
              Text(isHu ? 'Még nincs naplózott esemény.' : 'No logged events yet.',
                style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.w600)),
              const SizedBox(height: 5),
              Text(isHu ? 'Rögzítsd az első olajcserét, javítást vagy tankolást.' : 'Record your first oil change, repair or fuel stop.',
                textAlign: TextAlign.center, style: const TextStyle(color: Colors.white38, fontSize: 12)),
            ],
          )))
        : ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 18), children: [
            Card(child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: DataTable(
              headingTextStyle: const TextStyle(color: Color(0xFFD4AF37), fontSize: 11, fontWeight: FontWeight.w800),
              dataTextStyle: const TextStyle(color: Colors.white, fontSize: 12),
              columns: [
                DataColumn(label: Text(isHu ? 'MÉRFÖLD' : 'MILES')),
                DataColumn(label: Text(isHu ? 'ESEMÉNY' : 'EVENT')),
                DataColumn(label: Text(isHu ? 'DÁTUM' : 'DATE')),
                DataColumn(label: Text(isHu ? 'MŰVELET' : 'ACTIONS')),
              ],
              rows: sorted.map((event) {
                final type = event['type']?.toString() ?? 'other';
                final isFuel = type == 'refuelling';
                final litresValue = (event['litres'] as num?)?.toDouble();
                final note = (event['notes'] ?? '').toString();
                return DataRow(cells: [
                  DataCell(Text('\${(event['mileage'] as num?)?.toInt() ?? 0}', style: const TextStyle(fontWeight: FontWeight.w800))),
                  DataCell(SizedBox(width: 150, child: Column(mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(_serviceLabels[type] ?? (isHu ? 'Egyéb' : 'Other'), maxLines: 1, overflow: TextOverflow.ellipsis),
                      if (isFuel && litresValue != null)
                        Text('\${litresValue.toStringAsFixed(2)} L\${event['fullTank'] == true ? ' • FULL' : ''}',
                          style: const TextStyle(color: Colors.white54, fontSize: 10)),
                      if (note.isNotEmpty) Text(note, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white38, fontSize: 10)),
                    ]))),
                  DataCell(Text(_serviceDateLabel(event['date']?.toString()))),
                  DataCell(Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(tooltip: isHu ? 'Szerkesztés' : 'Edit', visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.edit_outlined, color: Color(0xFFD4AF37), size: 18),
                      onPressed: () => _showServiceEventDialog(existing: event)),
                    IconButton(tooltip: isHu ? 'Törlés' : 'Delete', visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.delete_outline, color: Colors.white54, size: 18),
                      onPressed: () => _deleteServiceEvent(event)),
                  ])),
                ]);
              }).toList(),
            ))),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Text(isHu
                ? 'Helyben tárolódik a telefonon. A tankolási adatokból később fogyasztásbecslés készülhet a Telemetria oldalon.'
                : 'Stored locally on this phone. Fuel records can later power consumption estimates in Telemetry.',
                style: const TextStyle(color: Colors.white38, fontSize: 11))),
          ])),
    ]));
  }

  Widget _serviceLogStat(String label, String value) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
    decoration: BoxDecoration(color: const Color(0xFF171C23), borderRadius: BorderRadius.circular(10),
      border: Border.all(color: racingBorder)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(value, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
      Text(label, style: const TextStyle(color: Colors.white38, fontSize: 9, letterSpacing: 0.6)),
    ]),
  );
}
