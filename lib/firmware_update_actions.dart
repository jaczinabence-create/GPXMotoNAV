part of 'main.dart';

extension _FirmwareUpdateActions on _MotoNavScreenState {
  Future<void> _requestOtaMode() async {
    if (navCharacteristic == null || connectedDevice == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu'
            ? 'Előbb csatlakozz a GPXMotoNAV kijelzőhöz Bluetoothon.'
            : 'Connect to the GPXMotoNAV display over Bluetooth first.'),
      ));
      return;
    }
    try {
      await navCharacteristic!.write(utf8.encode('OTA_START'));
      if (!mounted) return;
      setState(() => otaAccessPointRequested = true);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu'
            ? 'A kijelző elindítja a frissítő Wi-Fi hálózatot.'
            : 'The display is starting its firmware-update Wi-Fi network.'),
      ));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu'
            ? 'Nem sikerült elindítani a frissítést: $error'
            : 'Could not start update mode: $error'),
      ));
    }
  }

  Future<void> _selectAndUploadMap() async {
    if (!otaAccessPointRequested) return;
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['gpm'],
      withData: false,
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.single;
    final path = file.path;
    if (path == null || file.size < 64) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu'
            ? 'Nem sikerült megnyitni a térképfájlt.'
            : 'Could not open the map file.'),
      ));
      return;
    }
    setState(() => isFirmwareUploading = true);
    try {
      final request = http.MultipartRequest(
        'POST', Uri.parse('http://192.168.4.1/map-upload'));
      request.files.add(await http.MultipartFile.fromPath(
        'map', path, filename: 'GPXMotoNAV-UK.gpm'));
      final response = await request.send().timeout(const Duration(minutes: 15));
      final body = await response.stream.bytesToString();
      if (response.statusCode != 200) {
        throw Exception(body.isEmpty ? 'HTTP ${response.statusCode}' : body);
      }
      if (!mounted) return;
      setState(() => otaAccessPointRequested = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 8),
        content: Text(lang == 'hu'
            ? 'A térkép feltöltése sikerült. A kijelző újraindul, és az új térképet tölti be.'
            : 'Map uploaded. The display is restarting and will load the new map.'),
      ));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu'
            ? 'A térképfeltöltés nem sikerült: $error'
            : 'Map upload failed: $error'),
      ));
    } finally {
      if (mounted) setState(() => isFirmwareUploading = false);
    }
  }

  Future<void> _selectAndUploadFirmware() async {
    if (!otaAccessPointRequested) return;
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['bin'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.single;
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu'
            ? 'A firmware fájlt nem sikerült beolvasni.'
            : 'Could not read the firmware file.'),
      ));
      return;
    }

    setState(() => isFirmwareUploading = true);
    try {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('http://192.168.4.1/update'),
      );
      request.files.add(http.MultipartFile.fromBytes(
        'firmware',
        bytes,
        filename: file.name,
      ));
      final response = await request.send().timeout(const Duration(minutes: 3));
      final body = await response.stream.bytesToString();
      if (response.statusCode != 200) {
        throw Exception(body.isEmpty ? 'HTTP ${response.statusCode}' : body);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 8),
        content: Text(lang == 'hu'
            ? 'A firmware feltöltése sikerült. A kijelző újraindul; várj kb. 20 másodpercet, majd csatlakozz újra Bluetoothon.'
            : 'Firmware uploaded. The display is restarting; wait about 20 seconds, then reconnect over Bluetooth.'),
      ));
      setState(() => otaAccessPointRequested = false);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu'
            ? 'A frissítés nem sikerült: $error'
            : 'Firmware update failed: $error'),
      ));
    } finally {
      if (mounted) setState(() => isFirmwareUploading = false);
    }
  }
}
