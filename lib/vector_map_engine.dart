import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vector_tile/vector_tile.dart';

/// A road feature decoded from an OpenFreeMap / OpenMapTiles vector tile.
/// style: 0 local/service, 1 secondary/tertiary, 2 primary, 3 trunk/motorway.
class VectorRoadFeature {
  final List<LatLng> points;
  final int style;
  final String id;

  const VectorRoadFeature({
    required this.points,
    required this.style,
    required this.id,
  });
}

class _CachedRoadTile {
  final DateTime storedAt;
  final List<VectorRoadFeature> roads;

  const _CachedRoadTile(this.storedAt, this.roads);
}

/// Fetches and decodes OpenFreeMap / OpenMapTiles MVT road geometry on Android.
/// A 12-hour disk cache and an in-memory LRU avoid repeated tile downloads.
class VectorRoadTileEngine {
  VectorRoadTileEngine();

  static const int zoom = 14;
  static const Duration tileTtl = Duration(hours: 12);
  static const int maxCachedTiles = 36;
  static const int maxDiskCacheBytes = 32 * 1024 * 1024;
  Directory? _diskCacheDirectory;
  final LinkedHashMap<String, _CachedRoadTile> _cache =
      LinkedHashMap<String, _CachedRoadTile>();

  Future<List<VectorRoadFeature>> loadAround(
    LatLng center, {
    int tileRadius = 1,
  }) async {
    final centerTile = _tileFor(center, zoom);
    final requested = <({int x, int y})>[];
    final maxTile = 1 << zoom;
    for (var dy = -tileRadius; dy <= tileRadius; dy++) {
      for (var dx = -tileRadius; dx <= tileRadius; dx++) {
        final x = centerTile.x + dx;
        final y = centerTile.y + dy;
        if (x >= 0 && x < maxTile && y >= 0 && y < maxTile) {
          requested.add((x: x, y: y));
        }
      }
    }

    final now = DateTime.now();
    final pending = <({int x, int y})>[];
    for (final tile in requested) {
      final key = '$zoom/${tile.x}/${tile.y}';
      final cached = _cache[key];
      if (cached == null || now.difference(cached.storedAt) > tileTtl) {
        pending.add(tile);
      } else {
        // LRU: move the tile to the newest position.
        _cache.remove(key);
        _cache[key] = cached;
      }
    }

    // Fetch missing tiles concurrently. A failed tile does not discard the
    // valid neighbours already in cache.
    await Future.wait(pending.map(_fetchTile));
    if (pending.isNotEmpty) {
      try { await _pruneDiskCache(await _getDiskCacheDirectory()); } catch (_) {}
    }
    final roads = <VectorRoadFeature>[];
    for (final tile in requested) {
      roads.addAll(_cache['$zoom/${tile.x}/${tile.y}']?.roads ?? const []);
    }
    final connectedRoads = _stitchRoadFeatures(roads);
    debugPrint('GPXMotoNAV vector map: ${requested.length} tiles, '
        '${roads.length} tile fragments, ${connectedRoads.length} connected roads');
    return connectedRoads;
  }

  /// Joins clipped pieces of the same OpenMapTiles feature at vector-tile
  /// boundaries. A tile edge is not a real road junction or road endpoint.
  static List<VectorRoadFeature> _stitchRoadFeatures(
    List<VectorRoadFeature> roads,
  ) {
    final grouped = <String, List<List<LatLng>>>{};
    final styles = <String, int>{};
    for (final road in roads) {
      final key = '${road.style}:${road.id}';
      grouped.putIfAbsent(key, () => <List<LatLng>>[]).add(road.points);
      styles[key] = road.style;
    }

    bool near(LatLng a, LatLng b) {
      const metresPerDegree = 111320.0;
      final meanLat = (a.latitude + b.latitude) * 0.5 * pi / 180.0;
      final dx = (a.longitude - b.longitude) * metresPerDegree * cos(meanLat);
      final dy = (a.latitude - b.latitude) * metresPerDegree;
      return dx * dx + dy * dy <= 25.0;
    }

    final result = <VectorRoadFeature>[];
    for (final entry in grouped.entries) {
      final pending = entry.value
          .where((line) => line.length >= 2)
          .map((line) => List<LatLng>.of(line))
          .toList();
      while (pending.isNotEmpty) {
        final chain = pending.removeAt(0);
        var joined = true;
        while (joined) {
          joined = false;
          for (var i = 0; i < pending.length; i++) {
            final next = pending[i];
            if (near(chain.last, next.first)) {
              chain.addAll(next.skip(1));
            } else if (near(chain.last, next.last)) {
              chain.addAll(next.reversed.skip(1));
            } else if (near(chain.first, next.last)) {
              chain.insertAll(0, next.take(next.length - 1));
            } else if (near(chain.first, next.first)) {
              chain.insertAll(0, next.reversed.take(next.length - 1));
            } else {
              continue;
            }
            pending.removeAt(i);
            joined = true;
            break;
          }
        }
        result.add(VectorRoadFeature(
          points: chain,
          style: styles[entry.key]!,
          id: entry.key,
        ));
      }
    }
    return result;
  }

  Future<Directory> _getDiskCacheDirectory() async {
    return _diskCacheDirectory ??=
        Directory('${(await getTemporaryDirectory()).path}/gpxmotonav_vector_tiles');
  }

  Future<void> _rememberTile(String key, int x, int y, Uint8List bytes, {DateTime? storedAt}) async {
    final roads = await _decodeRoadTile(bytes, x, y, zoom);
    _cache.remove(key);
    _cache[key] = _CachedRoadTile(storedAt ?? DateTime.now(), roads);
    while (_cache.length > maxCachedTiles) {
      _cache.remove(_cache.keys.first);
    }
  }

  Future<void> _fetchTile(({int x, int y}) tile) async {
    final key = '$zoom/${tile.x}/${tile.y}';
    try {
      final directory = await _getDiskCacheDirectory();
      await directory.create(recursive: true);
      final file = File('${directory.path}/${zoom}_${tile.x}_${tile.y}.mvt');
      if (await file.exists()) {
        final modified = await file.lastModified();
        if (DateTime.now().difference(modified) <= tileTtl) {
          final bytes = await file.readAsBytes();
          if (bytes.isNotEmpty) {
            await _rememberTile(key, tile.x, tile.y, bytes, storedAt: modified);
            return;
          }
        }
      }
      final uri = Uri.https(
        'tiles.openfreemap.org',
        '/planet/$zoom/${tile.x}/${tile.y}.pbf',
      );
      final response = await http.get(uri, headers: {
        'User-Agent': 'GPXMotoNAV/1.0 (Android vector map client)',
      }).timeout(const Duration(seconds: 12));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        debugPrint('GPXMotoNAV vector tile HTTP ${response.statusCode} for $key');
        return;
      }
      await file.writeAsBytes(response.bodyBytes, flush: false);
      await _rememberTile(key, tile.x, tile.y, response.bodyBytes);
    } catch (error) {
      debugPrint('GPXMotoNAV vector tile failed for $key: $error');
      // Keep the previous cached copy, if any, and retry on a later refresh.
    }
  }

  Future<void> _pruneDiskCache(Directory directory) async {
    try {
      final files = <({File file, int size, DateTime modified})>[];
      var total = 0;
      await for (final entity in directory.list()) {
        if (entity is! File || !entity.path.endsWith('.mvt')) continue;
        final stat = await entity.stat();
        total += stat.size;
        files.add((file: entity, size: stat.size, modified: stat.modified));
      }
      if (total <= maxDiskCacheBytes) return;
      files.sort((a, b) => a.modified.compareTo(b.modified));
      for (final item in files) {
        if (total <= maxDiskCacheBytes) break;
        await item.file.delete();
        total -= item.size;
      }
    } catch (_) {}
  }

  static ({int x, int y}) _tileFor(LatLng point, int z) {
    final n = 1 << z;
    final lat = point.latitude.clamp(-85.05112878, 85.05112878) * pi / 180;
    final x = ((point.longitude + 180) / 360 * n).floor();
    final y = ((1 - log(tan(lat) + 1 / cos(lat)) / pi) / 2 * n).floor();
    return (x: x.clamp(0, n - 1).toInt(), y: y.clamp(0, n - 1).toInt());
  }

  static Future<List<VectorRoadFeature>> _decodeRoadTile(
    Uint8List bytes,
    int tileX,
    int tileY,
    int z,
  ) async {
    final tile = await VectorTile.fromBytes(bytes: bytes);
    final output = <VectorRoadFeature>[];
    final worldTiles = 1 << z;
    var transportationFeatures = 0;
    final layerNames = tile.layers.map((layer) => layer.name).join(',');

    for (final layer in tile.layers) {
      if (layer.name != 'transportation') continue;
      final extent = layer.extent > 0 ? layer.extent : 4096;
      for (final feature in layer.features) {
        // vector_tile exposes the normalized geometry enum here; the raw protobuf
        // type name is not a stable API for filtering decoded line features.
        if (feature.geometryType != GeometryType.LineString) continue;
        transportationFeatures++;
        final properties = feature.decodeProperties();
        final roadClass = properties['class']?.stringValue ?? 'street';
        final style = _styleForClass(roadClass);
        if (style < 0) continue;

        final lines = feature.decodeLineString();
        for (final line in lines) {
          final points = <LatLng>[];
          for (final point in line) {
            if (point.length < 2) continue;
            final worldX = tileX + point[0] / extent;
            final worldY = tileY + point[1] / extent;
            final longitude = worldX / worldTiles * 360 - 180;
            final mercator = pi * (1 - 2 * worldY / worldTiles);
            final sinhMercator = (exp(mercator) - exp(-mercator)) / 2;
            final latitude = atan(sinhMercator) * 180 / pi;
            points.add(LatLng(latitude, longitude));
          }
          final simplified = _simplifyLine(points, 1.5);
          if (simplified.length >= 2) {
            output.add(VectorRoadFeature(
              points: simplified,
              style: style,
              id: '${feature.id}',
            ));
          }
        }
      }
    }
    debugPrint('GPXMotoNAV tile $tileX/$tileY layers=[$layerNames], '
        'transportation line features=$transportationFeatures, '
        'decoded roads=${output.length}');
    return output;
  }

  /// Douglas-Peucker simplification in local metres. The display is roughly
  /// one metre per pixel, so sub-pixel geometry detail only wastes BLE bytes.
  static List<LatLng> _simplifyLine(List<LatLng> points, double toleranceM) {
    if (points.length <= 2) return points;
    final origin = points.first;
    final cosLat = cos(origin.latitude * pi / 180);
    final xy = points.map((point) => (
      x: (point.longitude - origin.longitude) * 111320.0 * cosLat,
      y: (point.latitude - origin.latitude) * 111320.0,
    )).toList();
    final keep = List<bool>.filled(points.length, false);
    keep[0] = true;
    keep[points.length - 1] = true;
    final stack = <(int, int)>[(0, points.length - 1)];
    final toleranceSquared = toleranceM * toleranceM;
    while (stack.isNotEmpty) {
      final range = stack.removeLast();
      final start = range.$1, end = range.$2;
      final a = xy[start], b = xy[end];
      final dx = b.x - a.x, dy = b.y - a.y;
      final lengthSquared = dx * dx + dy * dy;
      var maximum = toleranceSquared;
      var index = -1;
      for (var i = start + 1; i < end; i++) {
        final point = xy[i];
        final t = lengthSquared == 0
            ? 0.0
            : (((point.x - a.x) * dx + (point.y - a.y) * dy) /
                lengthSquared).clamp(0.0, 1.0).toDouble();
        final px = a.x + t * dx, py = a.y + t * dy;
        final ex = point.x - px, ey = point.y - py;
        final distanceSquared = ex * ex + ey * ey;
        if (distanceSquared > maximum) {
          maximum = distanceSquared;
          index = i;
        }
      }
      if (index >= 0) {
        keep[index] = true;
        stack.add((start, index));
        stack.add((index, end));
      }
    }
    return [
      for (var i = 0; i < points.length; i++)
        if (keep[i]) points[i],
    ];
  }

  static int _styleForClass(String roadClass) {
    if (roadClass == 'motorway' || roadClass == 'motorway_link' ||
        roadClass == 'trunk' || roadClass == 'trunk_link') return 3;
    if (roadClass == 'primary' || roadClass == 'primary_link') return 2;
    if (roadClass == 'secondary' || roadClass == 'secondary_link' ||
        roadClass == 'tertiary' || roadClass == 'tertiary_link' ||
        roadClass == 'minor') return 1;
    // OpenFreeMap uses separate classes for the residential and local
    // streets that make up most neighbourhood roads. Keep these too.
    if (roadClass == 'service' || roadClass == 'track' ||
        roadClass == 'residential' || roadClass == 'unclassified' ||
        roadClass == 'living_street' || roadClass == 'road' ||
        roadClass == 'street' || roadClass == 'pedestrian' ||
        roadClass == 'path' || roadClass == 'cycleway') return 0;
    return -1;
  }

  void clearMemoryCache() => _cache.clear();
}
