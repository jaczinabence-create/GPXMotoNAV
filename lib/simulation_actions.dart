part of 'main.dart';

extension _SimulationActions on _MotoNavScreenState {
  void _toggleSimulation() {
    if (routePoints.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('plan_first'))),
      );
      return;
    }

    if (isSimulating) {
      simTimer?.cancel();
      setState(() {
        isSimulating = false;
        currentSpeedKmh = 0.0;
        hasValidGpsHeading = false;
      });
      return;
    }

    List<LatLng> smoothPoints = [];
    const Distance dist = Distance();
    // At 54 km/h the simulator travels about 1.5 m per 100 ms tick.
    // Keep the spatial sampling aligned with the new 10 Hz update rate.
    const double simulationStepMeters = 1.5;
    for (int i = 0; i < routePoints.length - 1; i++) {
      LatLng p1 = routePoints[i];
      LatLng p2 = routePoints[i + 1];
      double segDist = dist.as(LengthUnit.Meter, p1, p2);
      int steps = max(1, (segDist / simulationStepMeters).ceil());

      for (int s = 0; s < steps; s++) {
        double ratio = s / steps;
        smoothPoints.add(LatLng(
          p1.latitude + (p2.latitude - p1.latitude) * ratio,
          p1.longitude + (p2.longitude - p1.longitude) * ratio,
        ));
      }
    }
    smoothPoints.add(routePoints.last);

    _resetRouteTracker();
    setState(() {
      isSimulating = true;
      currentSpeedKmh = 54.0;
      simIndex = 0;
    });

    simTimer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      if (simIndex >= smoothPoints.length - 1) {
        timer.cancel();
        final finalPoint = smoothPoints.last;
        setState(() {
          currentPos = finalPoint;
          isSimulating = false;
          currentSpeedKmh = 0.0;
        });
        _recordTripPoint(finalPoint, speedKmh: 54.0);
        _finishTripRecording();
        return;
      }

      LatLng p1 = smoothPoints[simIndex];
      LatLng p2 = smoothPoints[simIndex + 1];
      double bearing = dist.bearing(p1, p2);

      setState(() {
        currentPos = p1;
        currentHeading = (bearing % 360 + 360) % 360;
        hasValidGpsHeading = true;
        currentSpeedKmh = 54.0;
        simIndex++;
      });

      _updateRouteProgressFromFix(
        position: currentPos,
        speedMps: 15.0,
        headingDeg: currentHeading,
        accuracyM: 5.0,
        timestamp: DateTime.now(),
      );
      _recordTripPoint(currentPos, speedKmh: 54.0);
      _fetchNearbyRoadsIfNeeded(currentPos);
      _fetchSpeedLimitIfNeeded(currentPos);
      mapController.move(currentPos, 16.0);
      _updateNavigationAndSend();
    });
  }
}
