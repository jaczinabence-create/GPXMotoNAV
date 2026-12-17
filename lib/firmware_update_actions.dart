part of 'main.dart';

// Shared offline-map transfer limits for Wi-Fi and native USB.
const int maxMapUploadBytes = 4000000000; // 4 GB decimal; below FAT32's 4 GiB ceiling.
const Duration maxMapTransferDuration = Duration(hours: 4);

class _ProgressMultipartRequest extends http.MultipartRequest {
  _ProgressMultipartRequest(
    super.method,
    super.url, {
    required this.onProgress,
  });

  final void Function(int sentBytes, int totalBytes) onProgress;

  @override
  http.ByteStream finalize() {
    final totalBytes = contentLength;
    var sentBytes = 0;
    final body = super.finalize().transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, sink) {
          sentBytes += chunk.length;
          onProgress(sentBytes, totalBytes);
          sink.add(chunk);
        },
      ),
    );
    return http.ByteStream(body);
  }
}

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
      if (file.size > maxMapUploadBytes) {
        throw Exception(lang == 'hu' ? 'A térképfájl nagyobb 4 GB-nál.' : 'The map file exceeds 4 GB.');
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

      setState(() {
        isMapUploading = true;
        mapUploadProgress = 0.0;
      });
      var lastReportedPercent = -1;
      final request = _ProgressMultipartRequest(
        'POST',
        Uri.parse('http://192.168.4.1/map-upload'),
        onProgress: (sent, total) {
          if (!mounted || total <= 0) return;
          final percent = ((sent * 100) ~/ total).clamp(0, 100);
          if (percent != lastReportedPercent) {
            lastReportedPercent = percent;
            setState(() => mapUploadProgress = percent / 100.0);
          }
        },
      );
      request.files.add(uploadPart);
      final transferDeadline = DateTime.now().add(maxMapTransferDuration);
      final response = await request.send().timeout(transferDeadline.difference(DateTime.now()));
      final body = await response.stream.bytesToString().timeout(transferDeadline.difference(DateTime.now()));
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
      if (mounted) {
        setState(() {
          isFirmwareUploading = false;
          isMapUploading = false;
          mapUploadProgress = 0.0;
        });
      }
    }
  }


  Future<void> _selectAndUploadMapUsb() async {
    if (isUsbMapUploading) return;
    SerialPort? port;
    StreamSubscription<Uint8List>? subscription;
    final incomingLines = ListQueue<String>();
    Completer<void>? lineSignal;
    String pendingText = '';
    final transferDeadline = DateTime.now().add(maxMapTransferDuration);

    Future<String> nextUsbLine(Duration timeout) async {
      while (incomingLines.isEmpty) {
        final signal = Completer<void>();
        lineSignal = signal;
        await signal.future.timeout(timeout);
      }
      return incomingLines.removeFirst();
    }

    Future<String> waitForProtocolLine(
      bool Function(String) matches,
      Duration timeout,
    ) async {
      var deadline = DateTime.now().add(timeout);
      if (transferDeadline.isBefore(deadline)) deadline = transferDeadline;
      while (DateTime.now().isBefore(deadline)) {
        final remaining = deadline.difference(DateTime.now());
        final line = await nextUsbLine(remaining);
        if (line.startsWith('GPM_ERROR:')) throw Exception(line);
        if (matches(line)) return line;
      }
      throw TimeoutException('ESP32 USB response timed out.');
    }

    int crc32(Uint8List bytes, int length) {
      var crc = 0xFFFFFFFF;
      for (var i = 0; i < length; i++) {
        crc ^= bytes[i];
        for (var bit = 0; bit < 8; bit++) {
          crc = (crc >> 1) ^ ((crc & 1) != 0 ? 0xEDB88320 : 0);
        }
      }
      return (~crc) & 0xFFFFFFFF;
    }

    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: false,
        withReadStream: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.single;
      final extension = (file.extension ??
          (file.name.contains('.') ? file.name.split('.').last : '')).toLowerCase();
      if (extension != 'gpm') {
        throw Exception(lang == 'hu'
            ? 'Érvényes, legalább 64 bájtos .gpm fájlt válassz.'
            : 'Select a valid .gpm file of at least 64 bytes.');
      }

      if (file.size > maxMapUploadBytes) {
        throw Exception(lang == 'hu' ? 'A térképfájl nagyobb 4 GB-nál.' : 'The map file exceeds 4 GB.');
      }
      if (file.size < 64) {
        throw Exception(lang == 'hu' ? 'A térképfájl túl kicsi vagy üres.' : 'The map file is too small or empty.');
      }

      final usb = UsbSerial.instance;
      final devices = await usb.listDevices();
      final serialDevices = devices.where((device) => device.isSerial).toList();
      if (serialDevices.isEmpty) {
        throw Exception(lang == 'hu'
            ? 'Nem található USB-s soros eszköz. Csatlakoztasd az ESP32-S3-at USB-C kábellel.'
            : 'No USB serial device found. Connect the ESP32-S3 with a USB-C data cable.');
      }
      final device = serialDevices.first;
      port = await usb.open(
        device,
        config: const SerialConfig(baudRate: 115200, dtr: true),
      );
      subscription = port.input.listen((bytes) {
        pendingText += String.fromCharCodes(bytes);
        while (pendingText.contains('\n')) {
          final newline = pendingText.indexOf('\n');
          final line = pendingText.substring(0, newline).replaceAll('\r', '').trim();
          pendingText = pendingText.substring(newline + 1);
          if (line.isNotEmpty) {
            if (incomingLines.length > 128) incomingLines.removeFirst();
            incomingLines.addLast(line);
            lineSignal?.complete();
            lineSignal = null;
          }
        }
        if (pendingText.length > 2048) pendingText = '';
      }, onError: (Object error) {
        incomingLines.addLast('GPM_ERROR:USB connection lost: $error');
        lineSignal?.complete();
        lineSignal = null;
      });

      setState(() {
        isUsbMapUploading = true;
        usbMapUploadProgress = 0;
      });
      // DTR may reset the S3. Allow its USB CDC interface and sketch to boot.
      await Future.delayed(const Duration(seconds: 2));
      await port.writeText('GPM_BEGIN:${file.size}\n');
      await waitForProtocolLine(
        (line) => line == 'GPM_READY',
        const Duration(seconds: 30),
      );

      Stream<List<int>> source;
      if (file.readStream != null) {
        source = file.readStream!;
      } else if (file.path != null) {
        source = io.File(file.path!).openRead();
      } else {
        throw Exception(lang == 'hu'
            ? 'Az Android nem adott hozzáférést a térképfájlhoz.'
            : 'Android did not provide access to the map file.');
      }

      const chunkSize = 16384;
      final chunk = Uint8List(chunkSize);
      var used = 0;
      var acknowledgedBytes = 0;

      Future<void> sendChunk(int length) async {
        final frame = Uint8List(length + 6);
        frame[0] = length & 0xFF;
        frame[1] = (length >> 8) & 0xFF;
        frame.setRange(2, 2 + length, chunk);
        final crc = crc32(chunk, length);
        frame[length + 2] = crc & 0xFF;
        frame[length + 3] = (crc >> 8) & 0xFF;
        frame[length + 4] = (crc >> 16) & 0xFF;
        frame[length + 5] = (crc >> 24) & 0xFF;
        await port!.write(frame);
        final ack = await waitForProtocolLine(
          (line) => line.startsWith('GPM_ACK:'),
          maxMapTransferDuration,
        );
        acknowledgedBytes = int.tryParse(ack.substring(8)) ?? acknowledgedBytes;
        if (mounted) {
          setState(() => usbMapUploadProgress =
              (acknowledgedBytes / file.size).clamp(0.0, 1.0).toDouble());
        }
      }

      await for (final data in source.timeout(maxMapTransferDuration)) {
        if (DateTime.now().isAfter(transferDeadline)) {
          throw TimeoutException('USB map transfer exceeded the 4-hour limit.');
        }
        var offset = 0;
        while (offset < data.length) {
          final take = (chunkSize - used).clamp(0, data.length - offset).toInt();
          chunk.setRange(used, used + take, data, offset);
          used += take;
          offset += take;
          if (used == chunkSize) {
            await sendChunk(used);
            used = 0;
          }
        }
      }
      if (used > 0) await sendChunk(used);
      if (acknowledgedBytes != file.size) {
        throw Exception('USB transfer size mismatch: $acknowledgedBytes / ${file.size}');
      }

      await port!.write([0, 0]);
      await waitForProtocolLine(
        (line) => line == 'GPM_DONE',
        maxMapTransferDuration,
      );
      if (!mounted) return;
      setState(() => usbMapUploadProgress = 1.0);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 10),
        content: Text(lang == 'hu'
            ? 'A térkép USB-n átment, az ESP32 ellenőrizte és telepítette. A kijelző újraindul.'
            : 'Map transferred over USB, validated and installed. The display is restarting.'),
      ));
    } catch (error) {
      if (port != null) {
        try { await port.writeText('GPM_CANCEL\n'); } catch (_) {}
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(lang == 'hu'
              ? 'USB-s térképfeltöltés nem sikerült: $error'
              : 'USB map upload failed: $error'),
        ));
      }
    } finally {
      await subscription?.cancel();
      await port?.close();
      if (mounted) {
        setState(() {
          isUsbMapUploading = false;
          usbMapUploadProgress = 0;
        });
      }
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
