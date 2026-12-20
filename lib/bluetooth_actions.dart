part of 'main.dart';

extension _BluetoothActions on _MotoNavScreenState {
  void _scheduleBleReconnect() {
    if (!mounted || connectedDevice != null || isConnecting) return;
    bleReconnectTimer?.cancel();
    const delays = [3, 5, 10, 20, 30, 60];
    final delaySeconds = delays[min(bleReconnectAttempt, delays.length - 1)];
    bleReconnectAttempt = min(bleReconnectAttempt + 1, delays.length - 1);
    bleReconnectTimer = Timer(Duration(seconds: delaySeconds), () {
      if (mounted && connectedDevice == null && !isConnecting) {
        _connectToEsp32();
      }
    });
  }

  void _handleImuPacket(List<int> bytes) {
    if (bytes.isEmpty) return;
    try {
      final decoded = utf8.decode(bytes, allowMalformed: true);
      final packet = jsonDecode(decoded);
      if (packet is! Map || packet['type'] != 'imu' || !mounted) return;
      // Keep the 20 Hz IMU stream out of the map widget's rebuild cycle.
      // The latest values remain available for trip logging even when telemetry
      // is not the selected page.
      imuOnline = packet['online'] == true;
      imuCalibrated = packet['calibrated'] == true;
      imuLeanAngleDeg = (packet['lean'] as num?)?.toDouble() ?? 0.0;
      imuAx = (packet['ax'] as num?)?.toDouble() ?? 0.0;
      imuAy = (packet['ay'] as num?)?.toDouble() ?? 0.0;
      imuAz = (packet['az'] as num?)?.toDouble() ?? 0.0;
      imuGx = (packet['gx'] as num?)?.toDouble() ?? 0.0;
      imuGy = (packet['gy'] as num?)?.toDouble() ?? 0.0;
      imuGz = (packet['gz'] as num?)?.toDouble() ?? 0.0;
      lastImuUpdate = DateTime.now();
      _updateTripImuAnalytics();
      if (selectedTab == 2) setState(() {});
    } catch (_) {}
  }

  Future<void> _connectToEsp32() async {
    if (isConnecting || connectedDevice != null) return;
    bleReconnectTimer?.cancel();
    isConnecting = true;

    setState(() => bleStatus = t('searching'));
    try {
      await scanSubscription?.cancel();
      await FlutterBluePlus.stopScan();
    } catch (_) {}

    try {
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
    } catch (error) {
      isConnecting = false;
      if (mounted) setState(() => bleStatus = t('not_found'));
      _scheduleBleReconnect();
      return;
    }

    bool candidateConnectionStarted = false;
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

        if (isTargetDevice && connectedDevice == null &&
            !candidateConnectionStarted) {
          candidateConnectionStarted = true;
          await FlutterBluePlus.stopScan();
          await scanSubscription?.cancel();

          try {
            await r.device.connect(autoConnect: false);
            connectedDevice = r.device;
            await connectionSubscription?.cancel();
            connectionSubscription = r.device.connectionState.listen((state) {
              if (state != BluetoothConnectionState.disconnected || !mounted) return;
              imuSubscription?.cancel();
              imuSubscription = null;
              connectedDevice = null;
              navCharacteristic = null;
              isConnecting = false;
              setState(() => bleStatus = t('disconnected'));
              _scheduleBleReconnect();
            });
            try {
              await r.device.requestMtu(512);
            } catch (_) {}

            List<BluetoothService> services =
                await r.device.discoverServices();
            if (!mounted) return;
            bool foundNavigationCharacteristic = false;
            for (var s in services) {
              if (s.uuid == serviceUuid) {
                for (var c in s.characteristics) {
                  if (c.uuid == charUuid) {
                    foundNavigationCharacteristic = true;
                    navCharacteristic = c;
                    bleReconnectAttempt = 0;
                    bleReconnectTimer?.cancel();
                    try {
                      await c.setNotifyValue(true);
                      await imuSubscription?.cancel();
                      imuSubscription = c.onValueReceived.listen(_handleImuPacket);
                    } catch (_) {}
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
            if (!foundNavigationCharacteristic) {
              throw Exception('GPXMotoNAV BLE service/characteristic not found');
            }
          } catch (_) {
            try { await r.device.disconnect(); } catch (_) {}
            connectedDevice = null;
            navCharacteristic = null;
            await connectionSubscription?.cancel();
            connectionSubscription = null;
          } finally {
            isConnecting = false;
            if (connectedDevice == null) _scheduleBleReconnect();
          }
          break;
        }
      }
    });

    Future.delayed(const Duration(seconds: 8), () {
      if (mounted && connectedDevice == null) {
        setState(() => bleStatus = t('not_found'));
        isConnecting = false;
        _scheduleBleReconnect();
      }
    });
  }
}
