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
    if (!otaAccessPointRequested) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu'
            ? 'Előbb indítsd el a kijelző Wi-Fi frissítő módját.'
            : 'Start the display Wi-Fi update mode first.'),
      ));
      return;
    }

    // .gpm has no reliably recognised Android MIME type. Ask Android for any
    // file, then validate the extension ourselves instead of filtering the
    // Storage Access Framework picker by an unknown MIME type.
    setState(() => isFirmwareUploading = true);
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: false,
        withReadStream: true,
      );
      if (picked == null || picked.files.isEmpty) return;

      final file = picked.files.single;
      final extension = (file.extension ??
              (file.name.contains('.') ? file.name.split('.').last : ''))
          .toLowerCase();
      if (extension != 'gpm') {
        throw Exception(lang == 'hu'
            ? 'Nem .gpm térképfájlt választottál ki.'
            : 'The selected file is not a .gpm map.');
      }
      if (file.size < 64) {
        throw Exception(lang == 'hu'
            ? 'A térképfájl túl kicsi vagy üres.'
            : 'The map file is too small or empty.');
      }

      final http.MultipartFile uploadPart;
      if (file.readStream != null) {
        // Stream the map: the full UK map can be large, so do not load it all
        // into the phone's memory just to upload it.
        uploadPart = http.MultipartFile(
          'map',
          file.readStream!,
          file.size,
          filename: 'GPXMotoNAV-UK.gpm',
        );
      } else if (file.path != null) {
        // Fallback for providers that return a filesystem path but no stream.
        uploadPart = await http.MultipartFile.fromPath(
          'map',
          file.path!,
          filename: 'GPXMotoNAV-UK.gpm',
        );
      } else {
        throw Exception(lang == 'hu'
            ? 'Az Android nem adott hozzáférést a fájl tartalmához. Válaszd ki újra a térképet.'
            : 'Android did not provide access to the file contents. Please select the map again.');
      }

      final request = http.MultipartRequest(
        'POST', Uri.parse('http://192.168.4.1/map-upload'));
      request.files.add(uploadPart);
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
