part of 'main.dart';

extension _TelemetryActions on _MotoNavScreenState {
  void _updateGpsTelemetry(Position position) {
    final now = DateTime.now();
    final speed = max(0.0, position.speed * 3.6);
    if (previousGpsSpeedKmh != null && previousGpsSampleAt != null) {
      final seconds = now.difference(previousGpsSampleAt!).inMilliseconds / 1000.0;
      if (seconds >= 0.5 && seconds <= 5.0) {
        final acceleration = (speed - previousGpsSpeedKmh!) / 3.6 / seconds;
        currentLongitudinalAccel = acceleration;
        if (acceleration > maxAcceleration) maxAcceleration = acceleration;
        if (acceleration < 0 && acceleration.abs() > maxDeceleration) {
          maxDeceleration = acceleration.abs();
        }
      }
    }
    previousGpsSpeedKmh = speed;
    previousGpsSampleAt = now;
    if (speed > maxRecordedSpeedKmh) maxRecordedSpeedKmh = speed;
    _checkSpeedLimitAlert(speed);
    _updateTripGpsAnalytics(position, now);
  }

  void _updateTripGpsAnalytics(Position position, DateTime now) {
    if (!isRecordingTrip) return;
    if (position.accuracy.isFinite && position.accuracy > tripMaxGpsAccuracyM) {
      tripMaxGpsAccuracyM = position.accuracy;
    }
    if (tripLastGpsFixAt != null) {
      final gap = now.difference(tripLastGpsFixAt!).inSeconds;
      if (gap > 5) {
        tripGpsGapCount++;
        tripGpsGapSeconds += gap;
        tripGapPending = true;
      }
    }
    tripLastGpsFixAt = now;
    final speedKmh = max(0.0, position.speed * 3.6);
    if (speedKmh < 3.0) {
      tripStopStartedAt ??= now;
    } else if (tripStopStartedAt != null) {
      final stopped = now.difference(tripStopStartedAt!).inSeconds;
      if (stopped >= 5) {
        tripStopCount++;
        tripStoppedSeconds += stopped;
      }
      tripStopStartedAt = null;
    }
  }

  void _updateTripImuAnalytics() {
    if (!isRecordingTrip || !imuOnline || !imuCalibrated) return;
    final now = lastImuUpdate ?? DateTime.now();
    final lean = imuLeanAngleDeg.abs();
    if (lean.isFinite && lean > tripMaxLeanDeg) tripMaxLeanDeg = lean;
    if (!tripInCorner && lean >= 12.0) {
      tripCornerCount++;
      tripInCorner = true;
    } else if (tripInCorner && lean <= 7.0) {
      tripInCorner = false;
    }
    if (_previousImuSampleAt != null) {
      final dt = now.difference(_previousImuSampleAt!).inMilliseconds / 1000.0;
      if (dt >= 0.01 && dt <= 0.20) {
        final dx = imuAx - _previousImuAx;
        final dy = imuAy - _previousImuAy;
        final dz = imuAz - _previousImuAz;
        final deltaG = sqrt(dx * dx + dy * dy + dz * dz);
        if (deltaG.isFinite && deltaG > tripMaxJoltG) tripMaxJoltG = deltaG;
        if (deltaG >= 0.35 &&
            (_lastJoltAt == null || now.difference(_lastJoltAt!).inMilliseconds >= 500)) {
          tripJoltCount++;
          _lastJoltAt = now;
        }
      }
    }
    _previousImuAx = imuAx;
    _previousImuAy = imuAy;
    _previousImuAz = imuAz;
    _previousImuSampleAt = now;
  }

  void _checkSpeedLimitAlert(double speedKmh) {
    if (!speedLimitAlertEnabled || currentSpeedLimitKmh == null) return;
    if (speedKmh < currentSpeedLimitKmh! + 5) return;
    final now = DateTime.now();
    if (lastSpeedAlertAt != null &&
        now.difference(lastSpeedAlertAt!).inSeconds < 30) return;
    lastSpeedAlertAt = now;
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        duration: const Duration(seconds: 4),
        backgroundColor: const Color(0xFF7A2929),
        content: Text(lang == 'hu'
          ? 'Sebességhatár túllépve • ${speedKmh.round()} / ${currentSpeedLimitKmh} km/h'
          : 'Speed limit exceeded • ${speedKmh.round()} / ${currentSpeedLimitKmh} km/h'),
      ));
  }

  Widget _telemetryValue(String label, String value, String unit, IconData icon) {
    return Card(
      color: racingPanel,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: const Color(0xFFD4AF37), size: 20),
          const SizedBox(height: 10),
          Text(value, style: const TextStyle(
            color: Colors.white, fontSize: 25, fontWeight: FontWeight.w800)),
          Text(unit, style: const TextStyle(color: Colors.white54, fontSize: 11)),
          const SizedBox(height: 5),
          Text(label, style: const TextStyle(
            color: Color(0xFFD4AF37), fontSize: 11, fontWeight: FontWeight.w700)),
        ]),
      ),
    );
  }

  Widget _buildTelemetryPage() {
    final isHu = lang == 'hu';
    final speedUnit = unitSystem == 'imperial' ? 'mph' : 'km/h';
    final speed = unitSystem == 'imperial'
        ? currentSpeedKmh * 0.621371 : currentSpeedKmh;
    final accel = unitSystem == 'imperial'
        ? currentLongitudinalAccel * 3.28084 : currentLongitudinalAccel;
    final maxAccel = unitSystem == 'imperial'
        ? maxAcceleration * 3.28084 : maxAcceleration;
    final maxBrake = unitSystem == 'imperial'
        ? maxDeceleration * 3.28084 : maxDeceleration;
    final distanceKm = activeTripPoints.length > 1
      ? _telemetryDistanceKm(activeTripPoints) : 0.0;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          RacingPageHeader(
            eyebrow: 'GPX / RIDE DATA',
            title: isHu ? 'Telemetria' : 'Telemetry',
            subtitle: isHu ? 'Élő menetadatok és teljesítmény' : 'Live ride data and performance',
            horizontalPadding: 0,
          ),
          Row(children: [
            Icon(Icons.gps_fixed, size: 15,
              color: currentSpeedKmh >= 0 ? const Color(0xFF8DE0B5) : Colors.white38),
            const SizedBox(width: 7),
            Text(isHu ? 'GPS ADATOK AKTÍVAK' : 'GPS DATA ACTIVE',
              style: const TextStyle(color: Color(0xFF8DE0B5),
                fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
            const Spacer(),
            if (isRecordingTrip)
              const Chip(
                avatar: Icon(Icons.fiber_manual_record, color: Colors.red, size: 12),
                label: Text('REC', style: TextStyle(fontSize: 10)),
                backgroundColor: Color(0xFF302126),
              ),
          ]),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: 1.35,
            children: [
              _telemetryValue(isHu ? 'Sebesség' : 'Speed', speed.toStringAsFixed(0), speedUnit, Icons.speed),
              _telemetryValue(isHu ? 'Irány' : 'Heading', currentHeading.round().toString(), '°', Icons.explore),
              _telemetryValue(isHu ? 'Pillanatnyi gyorsulás' : 'Current acceleration', accel.toStringAsFixed(2), unitSystem == 'imperial' ? 'ft/s²' : 'm/s²', Icons.trending_up),
              _telemetryValue(isHu ? 'Sebességhatár' : 'Speed limit', currentSpeedLimitKmh == null ? '—' : (unitSystem == 'imperial' ? (currentSpeedLimitKmh! * 0.621371).round() : currentSpeedLimitKmh!).toString(), speedUnit, Icons.signpost),
              _telemetryValue(isHu ? 'Max. gyorsulás' : 'Max acceleration', maxAccel.toStringAsFixed(2), unitSystem == 'imperial' ? 'ft/s²' : 'm/s²', Icons.north_east),
              _telemetryValue(isHu ? 'Max. lassulás' : 'Max deceleration', maxBrake.toStringAsFixed(2), unitSystem == 'imperial' ? 'ft/s²' : 'm/s²', Icons.south_east),
            ],
          ),
          Card(
            color: racingPanel,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(isHu ? 'MENETRÖGZÍTÉS' : 'RIDE RECORDING',
                  style: const TextStyle(color: Color(0xFFD4AF37), fontWeight: FontWeight.w800, letterSpacing: 1)),
                const SizedBox(height: 12),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text(isHu ? 'Rögzített pontok' : 'Recorded points', style: const TextStyle(color: Colors.white60)),
                  Text('${activeTripPoints.length}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 8),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text(isHu ? 'Rögzített út' : 'Recorded distance', style: const TextStyle(color: Colors.white60)),
                  Text(_formatDistance(distanceKm), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 8),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text(isHu ? 'Legnagyobb sebesség' : 'Maximum speed', style: const TextStyle(color: Colors.white60)),
                  Text('${_formatSpeed(maxRecordedSpeedKmh)} $speedUnit', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                ]),
              ]),
            ),
          ),
          Card(
            color: racingPanel,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.sensors, color: Color(0xFFD4AF37)),
                  const SizedBox(width: 9),
                  const Text('IMU / QMI8658',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  Chip(label: Text(!imuOnline ? 'OFFLINE' : (imuCalibrated ? 'READY' : 'CALIBRATE'),
                    style: const TextStyle(fontSize: 9)),
                    backgroundColor: const Color(0xFF302126)),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: _telemetryValue(isHu ? 'Dőlésszög' : 'Lean angle',
                    imuOnline && imuCalibrated ? imuLeanAngleDeg.toStringAsFixed(1) : '—',
                    '°', Icons.two_wheeler)),
                  const SizedBox(width: 10),
                  Expanded(child: _telemetryValue(isHu ? 'Szenzor' : 'Sensor',
                    imuOnline ? (imuCalibrated ? 'READY' : 'ZERO') : 'OFF',
                    '', Icons.sensors)),
                ]),
                const SizedBox(height: 8),
                Text('ACCEL  ${imuAx.toStringAsFixed(2)} / ${imuAy.toStringAsFixed(2)} / ${imuAz.toStringAsFixed(2)} g',
                  style: const TextStyle(color: Colors.white70, fontSize: 11)),
                Text('GYRO  ${imuGx.toStringAsFixed(1)} / ${imuGy.toStringAsFixed(1)} / ${imuGz.toStringAsFixed(1)} °/s',
                  style: const TextStyle(color: Colors.white70, fontSize: 11)),
                const SizedBox(height: 5),
                Text(lastImuUpdate == null
                  ? (isHu ? 'Várakozás a kijelző IMU-adataira.' : 'Waiting for display IMU data.')
                  : '${isHu ? 'Utolsó adat' : 'Last packet'}: ${DateTime.now().difference(lastImuUpdate!).inMilliseconds} ms',
                  style: const TextStyle(color: Colors.white38, fontSize: 10)),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            color: racingPanel,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(isHu ? 'MENETKIÉRTÉKELÉS' : 'RIDE ANALYTICS',
                  style: const TextStyle(color: Color(0xFFD4AF37), fontWeight: FontWeight.w800, letterSpacing: 1)),
                const SizedBox(height: 10),
                Wrap(spacing: 18, runSpacing: 12, children: [
                  _analyticsMetric(isHu ? 'Max. dőlés' : 'Peak lean', tripMaxLeanDeg.toStringAsFixed(1) + '°'),
                  _analyticsMetric(isHu ? 'Kanyarok' : 'Corners', tripCornerCount.toString()),
                  _analyticsMetric(isHu ? 'Megállások' : 'Stops', tripStopCount.toString()),
                  _analyticsMetric(isHu ? 'Rázkódási események' : 'Jolts', tripJoltCount.toString()),
                  _analyticsMetric(isHu ? 'GPS-kimaradások' : 'GPS gaps', tripGpsGapCount.toString()),
                  _analyticsMetric(isHu ? 'Max. GPS-pontosság' : 'Worst GPS accuracy', tripMaxGpsAccuracyM.toStringAsFixed(0) + ' m'),
                ]),
                const SizedBox(height: 6),
                Text(isHu
                  ? 'A dőlés és a rázkódás a kijelzőben lévő IMU becslése; nem professzionális járműdinamikai mérés.'
                  : 'Lean and jolt figures are estimates from the display-mounted IMU, not professional vehicle-dynamics measurements.',
                  style: const TextStyle(color: Colors.white38, fontSize: 10)),
              ]),
            ),
          ),
          _buildFuelConsumptionCard(isHu),
          Text(isHu
            ? 'A gyorsulási érték GPS-sebességből számított becslés, nem műszeres fék- vagy gyorsulásmérés.'
            : 'Acceleration is estimated from GPS speed changes, not measured by a dedicated accelerometer.',
            style: const TextStyle(color: Colors.white38, fontSize: 11)),
        ],
      ),
    );
  }

  Map<String, double>? _fuelConsumptionSummary() {
    final fuelStops = serviceEvents.where((event) =>
      event['type'] == 'refuelling').map((event) =>
        Map<String, dynamic>.from(event)).toList();
    fuelStops.sort((a, b) =>
      ((a['mileage'] as num?)?.toInt() ?? 0)
        .compareTo((b['mileage'] as num?)?.toInt() ?? 0));
    final fullTankIndexes = <int>[];
    for (var i = 0; i < fuelStops.length; i++) {
      if (fuelStops[i]['fullTank'] == true) fullTankIndexes.add(i);
    }
    double totalMiles = 0;
    double totalLitres = 0;
    int intervals = 0;
    for (var i = 1; i < fullTankIndexes.length; i++) {
      final startIndex = fullTankIndexes[i - 1];
      final endIndex = fullTankIndexes[i];
      final startMiles = (fuelStops[startIndex]['mileage'] as num?)?.toDouble();
      final endMiles = (fuelStops[endIndex]['mileage'] as num?)?.toDouble();
      if (startMiles == null || endMiles == null || endMiles <= startMiles) continue;
      double intervalLitres = 0;
      bool validLitres = true;
      for (var j = startIndex + 1; j <= endIndex; j++) {
        final amount = (fuelStops[j]['litres'] as num?)?.toDouble();
        if (amount == null || amount <= 0) {
          validLitres = false;
          break;
        }
        intervalLitres += amount;
      }
      if (!validLitres || intervalLitres <= 0) continue;
      totalMiles += endMiles - startMiles;
      totalLitres += intervalLitres;
      intervals++;
    }
    if (intervals == 0 || totalMiles <= 0 || totalLitres <= 0) return null;
    return {
      'l100': totalLitres / (totalMiles * 1.609344) * 100,
      'ukMpg': totalMiles / (totalLitres / 4.54609),
      'miles': totalMiles,
      'litres': totalLitres,
      'intervals': intervals.toDouble(),
    };
  }

  Widget _buildFuelConsumptionCard(bool isHu) {
    final summary = _fuelConsumptionSummary();
    final fuelEntries = serviceEvents.where((event) => event['type'] == 'refuelling').length;
    return Card(
      color: racingPanel,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.local_gas_station, color: Color(0xFFD4AF37)),
            const SizedBox(width: 9),
            Text(isHu ? 'ÜZEMANYAG-FOGYASZTÁS' : 'FUEL CONSUMPTION',
              style: const TextStyle(color: Color(0xFFD4AF37), fontWeight: FontWeight.w800, letterSpacing: 0.8)),
          ]),
          const SizedBox(height: 12),
          if (summary == null) ...[
            Text(isHu ? 'Még nincs elegendő tankolási adat.' : 'Not enough refuelling data yet.',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
            const SizedBox(height: 5),
            Text(isHu
              ? 'Rögzíts legalább két tele tankolást, mindkettőnél megadva a mérföldállást és a betöltött litereket. A becslés a tele tankok közötti szakaszokból készül.'
              : 'Log at least two full-tank refuels with odometer readings and litres added. The estimate uses distance between full tanks.',
              style: const TextStyle(color: Colors.white54, fontSize: 11)),
          ] else ...[
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(summary['l100']!.toStringAsFixed(2),
                  style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
                const Text('L/100 km', style: TextStyle(color: Colors.white54, fontSize: 11)),
              ])),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(summary['ukMpg']!.toStringAsFixed(1),
                  style: const TextStyle(color: Colors.white, fontSize: 25, fontWeight: FontWeight.w800)),
                const Text('UK MPG', style: TextStyle(color: Colors.white54, fontSize: 11)),
              ])),
            ]),
            const SizedBox(height: 10),
            Text(isHu
              ? '${summary['intervals']!.round()} teljes tankolási szakasz • ${summary['miles']!.round()} mérföld • ${summary['litres']!.toStringAsFixed(1)} liter'
              : '${summary['intervals']!.round()} full-tank intervals • ${summary['miles']!.round()} miles • ${summary['litres']!.toStringAsFixed(1)} litres',
              style: const TextStyle(color: Colors.white54, fontSize: 11)),
            Text(isHu
              ? 'Becsült átlag a naplózott tele tankolások alapján.'
              : 'Estimated average from logged full-tank refuels.',
              style: const TextStyle(color: Colors.white38, fontSize: 10)),
          ],
          if (fuelEntries < 2)
            Padding(padding: const EdgeInsets.only(top: 6),
              child: Text(isHu ? 'Tankolási bejegyzések: $fuelEntries' : 'Refuelling entries: $fuelEntries',
                style: const TextStyle(color: Colors.white38, fontSize: 10))),
        ]),
      ),
    );
  }

  Widget _analyticsMetric(String label, String value) => SizedBox(
    width: 132,
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(value, style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800)),
      Text(label, style: const TextStyle(color: Colors.white54, fontSize: 10)),
    ]),
  );

  double _telemetryDistanceKm(List<Map<String, dynamic>> points) {
    double meters = 0;
    for (var i = 1; i < points.length; i++) {
      if (points[i]['gapBefore'] == true) continue;
      meters += Geolocator.distanceBetween(
        (points[i - 1]['lat'] as num).toDouble(),
        (points[i - 1]['lon'] as num).toDouble(),
        (points[i]['lat'] as num).toDouble(),
        (points[i]['lon'] as num).toDouble(),
      );
    }
    return meters / 1000;
  }
}
