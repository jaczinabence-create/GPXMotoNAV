part of 'main.dart';

extension _BluetoothActions on _MotoNavScreenState {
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
}
