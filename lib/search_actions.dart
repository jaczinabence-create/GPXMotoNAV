part of 'main.dart';

extension _SearchActions on _MotoNavScreenState {
  void _onSearchChanged(String value) {
    searchDebounce?.cancel();
    setState(() {});
    if (value.trim().length < 2) {
      setState(() {
        suggestions = [];
        isSearchingPlaces = false;
      });
      return;
    }

    setState(() => isSearchingPlaces = true);
    searchDebounce = Timer(const Duration(milliseconds: 250), () async {
      await _fetchNearbyAutocomplete(value.trim());
    });
  }

  Future<void> _fetchNearbyAutocomplete(String query) async {
    const Distance distCalc = Distance();
    List<SearchSuggestion> combined = [];

    final photonUrl = Uri.parse(
        "https://photon.komoot.io/api/?q=${Uri.encodeComponent(query)}&lat=${currentPos.latitude}&lon=${currentPos.longitude}&limit=8");
    final mapboxUrl = Uri.parse(
        "https://api.mapbox.com/geocoding/v5/mapbox.places/${Uri.encodeComponent(query)}.json?autocomplete=true&limit=6&language=$lang&proximity=${currentPos.longitude},${currentPos.latitude}&access_token=$mapboxToken");

    try {
      final responses = await Future.wait([
        http
            .get(photonUrl)
            .timeout(const Duration(seconds: 4))
            .catchError((_) => http.Response('', 500)),
        http
            .get(mapboxUrl)
            .timeout(const Duration(seconds: 4))
            .catchError((_) => http.Response('', 500)),
      ]);

      if (responses[0].statusCode == 200 && responses[0].body.isNotEmpty) {
        final pData = jsonDecode(responses[0].body);
        final features = pData['features'] as List? ?? [];
        for (var f in features) {
          final coords = f['geometry']['coordinates'] as List;
          final props = f['properties'] as Map<String, dynamic>? ?? {};
          final loc = LatLng(
              (coords[1] as num).toDouble(), (coords[0] as num).toDouble());

          final name =
              (props['name'] ?? props['street'] ?? props['city'] ?? "").toString();
          if (name.isEmpty) continue;

          List<String> subParts = [];
          if (props['street'] != null && props['street'] != name) {
            String st = props['street'].toString();
            if (props['housenumber'] != null) st += " ${props['housenumber']}";
            subParts.add(st);
          }
          if (props['postcode'] != null) {
            subParts.add(props['postcode'].toString());
          }
          if (props['city'] != null && props['city'] != name) {
            subParts.add(props['city'].toString());
          } else if (props['town'] != null && props['town'] != name) {
            subParts.add(props['town'].toString());
          } else if (props['village'] != null && props['village'] != name) {
            subParts.add(props['village'].toString());
          }

          final distKm = distCalc.as(LengthUnit.Meter, currentPos, loc) / 1000.0;
          combined.add(SearchSuggestion(
            title: name,
            subtitle: subParts.isNotEmpty
                ? subParts.join(", ")
                : (props['country'] ?? "").toString(),
            location: loc,
            distanceKm: distKm,
          ));
        }
      }

      if (responses[1].statusCode == 200 && responses[1].body.isNotEmpty) {
        final mData = jsonDecode(responses[1].body);
        final features = mData['features'] as List? ?? [];
        for (var f in features) {
          final coords = f['center'] as List;
          final loc = LatLng(
              (coords[1] as num).toDouble(), (coords[0] as num).toDouble());
          final fullName = (f['place_name'] ?? f['text'] ?? "").toString();
          final title = (f['text'] ?? fullName).toString();
          String subtitle = fullName;
          if (subtitle.startsWith("$title, ")) {
            subtitle = subtitle.substring(title.length + 2);
          }

          final distKm = distCalc.as(LengthUnit.Meter, currentPos, loc) / 1000.0;
          bool alreadyExists = combined.any((existing) =>
              distCalc.as(LengthUnit.Meter, existing.location, loc) < 120 &&
              existing.title.toLowerCase() == title.toLowerCase());

          if (!alreadyExists) {
            combined.add(SearchSuggestion(
              title: title,
              subtitle: subtitle,
              location: loc,
              distanceKm: distKm,
            ));
          }
        }
      }

      combined.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));

      if (mounted) {
        setState(() {
          suggestions = combined.take(8).toList();
          isSearchingPlaces = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => isSearchingPlaces = false);
    }
  }

  List<LatLng> _decodeValhallaPolyline6(String encoded) {
    final points = <LatLng>[];
    var index = 0, lat = 0, lon = 0;
    while (index < encoded.length) {
      final delta = <int>[];
      for (var coordinate = 0; coordinate < 2; coordinate++) {
        var result = 0, shift = 0, byte = 0;
        do {
          if (index >= encoded.length) throw const FormatException('Invalid Valhalla shape');
          byte = encoded.codeUnitAt(index++) - 63;
          result |= (byte & 0x1f) << shift;
          shift += 5;
        } while (byte >= 0x20);
        delta.add((result & 1) != 0 ? ~(result >> 1) : (result >> 1));
      }
      lat += delta[0];
      lon += delta[1];
      points.add(LatLng(lat / 1e6, lon / 1e6));
    }
    return points;
  }

  Future<Map<String, dynamic>> _fetchValhallaMotorcycleRoute(
    LatLng origin,
    LatLng destination,
  ) async {
    final start = <String, dynamic>{
      'lat': origin.latitude,
      'lon': origin.longitude,
    };
    if (hasValidGpsHeading && currentSpeedKmh > 5) {
      start['heading'] = currentHeading.round();
      start['heading_tolerance'] = 45;
      start['radius'] = 50;
    }
    final request = {
      'locations': [
        start,
        {'lat': destination.latitude, 'lon': destination.longitude},
      ],
      'costing': 'motorcycle',
      'costing_options': {
        'motorcycle': {
          // Valhalla preferences are continuous: 0 strongly avoids a feature,
          // while 1 strongly favours it. Keep the modes independent from the
          // motorway-avoidance switch.
          'use_highways': avoidMotorways ? 0.0 :
              (routePlanningMode == 'fast' ? 0.85 :
               routePlanningMode == 'twisty' ? 0.10 : 0.35),
          'use_trails': 0.0,
          'use_ferry': 0.2,
          'use_curvature': routePlanningMode == 'fast' ? 0.10 :
              (routePlanningMode == 'twisty' ? 0.95 : 0.65),
        },
      },
      'directions_options': {
        'units': 'kilometers',
        'language': lang == 'hu' ? 'hu-HU' : 'en-US',
      },
    };
    final uri = Uri.https('valhalla1.openstreetmap.de', '/route', {
      'json': jsonEncode(request),
    });
    final response = await http.get(uri, headers: {
      'User-Agent': 'GPXMotoNAV/1.5.0 (https://github.com/jaczinabence-create/GPXMotoNAV)',
      'X-Client-Id': 'GPXMotoNAV',
    }).timeout(const Duration(seconds: 25));
    if (response.statusCode != 200) {
      throw Exception('Valhalla HTTP ${response.statusCode}');
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final trip = data['trip'] as Map<String, dynamic>?;
    if (trip == null || (trip['status'] is num && trip['status'] != 0)) {
      throw Exception((trip?['status_message'] ?? 'No motorcycle route').toString());
    }
    final legs = trip['legs'] as List? ?? const [];
    if (legs.isEmpty) throw Exception('Valhalla returned no route legs');
    final leg = Map<String, dynamic>.from(legs.first as Map);
    final shape = leg['shape']?.toString() ?? '';
    final points = _decodeValhallaPolyline6(shape);
    if (points.length < 2) throw Exception('Valhalla route geometry is empty');

    final steps = <dynamic>[];
    final maneuvers = leg['maneuvers'] as List? ?? const [];
    for (final raw in maneuvers) {
      if (raw is! Map) continue;
      final maneuver = Map<String, dynamic>.from(raw);
      final shapeIndex = (maneuver['begin_shape_index'] as num?)?.toInt() ?? 0;
      final point = points[shapeIndex.clamp(0, points.length - 1).toInt()];
      final type = (maneuver['type'] as num?)?.toInt() ?? 17;
      final modifier = switch (type) {
        9 || 18 || 20 || 23 || 37 => 'slight right',
        10 => 'right',
        11 => 'sharp right',
        12 || 13 => 'uturn',
        14 => 'sharp left',
        15 => 'left',
        16 || 19 || 21 || 24 || 38 => 'slight left',
        4 || 5 || 6 => 'straight',
        _ => 'straight',
      };
      steps.add({
        'maneuver': {
          'location': [point.longitude, point.latitude],
          'modifier': modifier,
          'type': (type == 4 || type == 5 || type == 6) ? 'arrive' : 'turn',
        },
      });
    }
    if (steps.isEmpty ||
        ((steps.last as Map)['maneuver'] as Map)['type'] != 'arrive') {
      final last = points.last;
      steps.add({
        'maneuver': {
          'location': [last.longitude, last.latitude],
          'modifier': 'straight',
          'type': 'arrive',
        },
      });
    }
    final summary = leg['summary'] as Map? ?? const {};
    return {
      'points': points,
      'steps': steps,
      'distanceKm': ((summary['length'] as num?)?.toDouble() ?? 0.0),
      'durationMin': max(1, (((summary['time'] as num?)?.toDouble() ?? 60.0) / 60).round()),
      'engine': 'Valhalla motorcycle',
    };
  }

  Future<Map<String, dynamic>> _fetchMapboxFallbackRoute(
    LatLng origin,
    LatLng destination,
  ) async {
    final fallbackParams = <String, String>{
      'geometries': 'geojson',
      'overview': 'full',
      'steps': 'true',
      'language': lang,
      'access_token': mapboxToken,
      if (avoidMotorways) 'exclude': 'motorway',
    };
    final dirUrl = Uri.https(
      'api.mapbox.com',
      '/directions/v5/mapbox/driving/${origin.longitude},${origin.latitude};${destination.longitude},${destination.latitude}',
      fallbackParams,
    );
    final dirRes = await http.get(dirUrl).timeout(const Duration(seconds: 20));
    if (dirRes.statusCode != 200) throw Exception('Mapbox HTTP ${dirRes.statusCode}');
    final dirData = jsonDecode(dirRes.body);
    final routes = dirData['routes'] as List? ?? const [];
    if (routes.isEmpty) throw Exception('No fallback route');
    final route = routes[0];
    final coords = route['geometry']['coordinates'] as List;
    final legs = route['legs'] as List;
    return {
      'points': coords.map((c) => LatLng(
        (c[1] as num).toDouble(), (c[0] as num).toDouble())).toList(),
      'steps': legs[0]['steps'] as List,
      'distanceKm': (route['distance'] as num).toDouble() / 1000.0,
      'durationMin': max(1, ((route['duration'] as num) / 60.0).round()),
      'engine': 'Mapbox road fallback',
    };
  }

  Future<void> _routeToDestination(
    LatLng destLatLng,
    String label, {
    bool isReroute = false,
  }) async {
    FocusScope.of(context).unfocus();
    if (!isReroute) {
      setState(() {
        suggestions = [];
        isSearchFocused = false;
        destinationPos = destLatLng;
        destinationName = label;
        searchController.text = label;
      });
    }

    Map<String, dynamic> route;
    try {
      route = await _fetchValhallaMotorcycleRoute(currentPos, destLatLng);
    } catch (error) {
      debugPrint('GPXMotoNAV: Valhalla motorcycle routing unavailable: $error; using Mapbox fallback');
      try {
        route = await _fetchMapboxFallbackRoute(currentPos, destLatLng);
      } catch (fallbackError) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(lang == 'hu'
                ? 'Az útvonaltervezés nem sikerült: $fallbackError'
                : 'Route planning failed: $fallbackError'),
          ));
        }
        return;
      }
    }

    if (!mounted) return;
    setState(() {
      routePoints = List<LatLng>.from(route['points'] as List);
      routeSteps = List<dynamic>.from(route['steps'] as List);
      totalRemainingKm = (route['distanceKm'] as num).toDouble();
      totalEtaMin = (route['durationMin'] as num).toInt();
      simIndex = 0;
    });
    _resetRouteTracker();

    if (!isReroute) await _startTripRecording();

    if (!isReroute) {
      final bounds =
          LatLngBounds.fromPoints([currentPos, destLatLng, ...routePoints]);
      mapController.fitCamera(
        CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(55)),
      );
    }

    lastWaysFetchPos = null;
    await _fetchNearbyRoadsIfNeeded(currentPos);
    _updateNavigationAndSend();
    debugPrint('GPXMotoNAV: route engine = ${route['engine']}');
  }

  void _clearRouteAndSearch() {
    _finishTripRecording();
    simTimer?.cancel();
    setState(() {
      isSimulating = false;
      searchController.clear();
      suggestions = [];
      routePoints = [];
      routeSteps = [];
      destinationPos = null;
      destinationName = null;
      totalRemainingKm = 0.0;
      totalEtaMin = 0;
    });
    mapController.move(currentPos, 15.0);
    _resetRouteTracker();
    _updateNavigationAndSend();
  }

  void _triggerQuickPoiSearch(String category) {
    final labels = {
      'fuel': t('poi_fuel'),
      'food': t('poi_food'),
      'shop': t('poi_shop'),
      'parking': t('poi_parking'),
    };
    final label = labels[category] ?? category;
    searchController.text = label;
    searchController.selection = TextSelection.fromPosition(
      TextPosition(offset: label.length),
    );
    FocusScope.of(context).unfocus();
    _fetchNearbyPoi(category);
  }

  Future<void> _fetchNearbyPoi(String category) async {
    final tagFilter = switch (category) {
      'fuel' => '["amenity"="fuel"]',
      'food' => '["amenity"~"restaurant|cafe|fast_food|pub"]',
      'shop' => '["shop"~"supermarket|convenience|mall"]',
      'parking' => '["amenity"="parking"]',
      _ => '',
    };
    if (tagFilter.isEmpty) return;

    setState(() {
      isSearchingPlaces = true;
      suggestions = [];
      isSearchFocused = true;
    });

    final query = '[out:json][timeout:20];'
        'nwr(around:5000,${currentPos.latitude},${currentPos.longitude})'
        '$tagFilter;out center tags;';
    final endpoints = [
      'https://overpass-api.de/api/interpreter',
      'https://overpass.kumi.systems/api/interpreter',
      'https://overpass.nchc.org.tw/api/interpreter',
    ];

    try {
      http.Response? response;
      String lastFailure = 'network';
      for (final endpoint in endpoints) {
        // Prefer POST; retry the same mirror with GET if POST is rejected.
        try {
          final result = await http.post(
            Uri.parse(endpoint),
            headers: {'Content-Type': 'application/x-www-form-urlencoded'},
            body: {'data': query},
          ).timeout(const Duration(seconds: 22));
          if (result.statusCode == 200) {
            try {
              final candidate = jsonDecode(result.body);
              if (candidate is Map && candidate['elements'] is List) {
                response = result;
                break;
              }
              lastFailure = 'invalid JSON response';
            } catch (_) {
              // Some Overpass mirrors return an HTML error page with HTTP 200.
              lastFailure = 'invalid JSON response';
            }
          } else {
            lastFailure = 'HTTP ${result.statusCode}';
          }
        } catch (e) {
          lastFailure = e is TimeoutException ? 'timeout' : 'network';
        }

        try {
          final getUri = Uri.parse(endpoint).replace(
            queryParameters: {'data': query},
          );
          final result = await http.get(getUri)
              .timeout(const Duration(seconds: 18));
          if (result.statusCode == 200) {
            try {
              final candidate = jsonDecode(result.body);
              if (candidate is Map && candidate['elements'] is List) {
                response = result;
                break;
              }
              lastFailure = 'invalid JSON response';
            } catch (_) {
              // Some Overpass mirrors return an HTML error page with HTTP 200.
              lastFailure = 'invalid JSON response';
            }
          } else {
            lastFailure = 'HTTP ${result.statusCode}';
          }
        } catch (e) {
          lastFailure = e is TimeoutException ? 'timeout' : 'network';
        }
      }

      if (response == null) {
        final fallback = await _fetchPhotonPoiFallback(category);
        if (fallback.isNotEmpty) {
          if (!mounted) return;
          setState(() {
            suggestions = fallback;
            isSearchingPlaces = false;
          });
          return;
        }
        throw Exception(lastFailure);
      }
      final decoded = jsonDecode(response.body) as Map;
      final elements = decoded['elements'] as List;
      const Distance distance = Distance();
      final found = <SearchSuggestion>[];
      for (final raw in elements) {
        if (raw is! Map) continue;
        final el = Map<String, dynamic>.from(raw);
        final tags = Map<String, dynamic>.from(el['tags'] ?? {});
        final center = el['center'] as Map?;
        final lat = el['lat'] ?? center?['lat'];
        final lon = el['lon'] ?? center?['lon'];
        if (lat is! num || lon is! num) continue;

        final point = LatLng(lat.toDouble(), lon.toDouble());
        final name = (tags['name'] ?? tags['brand'] ?? tags['operator'] ??
            (lang == 'hu' ? 'Névtelen hely' : 'Unnamed place')).toString();
        final type = (tags['amenity'] ?? tags['shop'] ?? category)
            .toString().replaceAll('_', ' ');
        final km = distance.as(LengthUnit.Meter, currentPos, point) / 1000.0;
        found.add(SearchSuggestion(
          title: name,
          subtitle: type.isEmpty ? category : type,
          location: point,
          distanceKm: km,
        ));
      }

      found.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
      if (found.isEmpty) {
        found.addAll(await _fetchPhotonPoiFallback(category));
        found.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
      }
      if (!mounted) return;
      setState(() {
        suggestions = found.take(30).toList();
        isSearchingPlaces = false;
      });
      if (found.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(lang == 'hu'
              ? 'Nem találtam közeli helyet 5 km-en belül.'
              : 'No matching places found within 5 km.'),
        ));
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => isSearchingPlaces = false);
      final detail = error is Exception
          ? error.toString().replaceFirst('Exception: ', '')
          : 'unknown';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu'
            ? 'A közeli keresés nem sikerült ($detail). Próbáld újra.'
            : 'Nearby search failed ($detail). Please try again.'),
      ));
    }
  }
  Future<List<SearchSuggestion>> _fetchPhotonPoiFallback(String category) async {
    final config = switch (category) {
      'fuel' => ('fuel station', <String>['amenity:fuel']),
      'food' => ('restaurant', <String>['amenity:restaurant', 'amenity:cafe', 'amenity:fast_food', 'amenity:pub']),
      'shop' => ('supermarket', <String>['shop:supermarket', 'shop:convenience', 'shop:mall']),
      'parking' => ('parking', <String>['amenity:parking']),
      _ => ('', <String>[]),
    };
    if (config.$1.isEmpty) return [];
    try {
      // Photon forward search accepts a text query; coordinates bias results
      // toward the rider. Filter results to the same 5 km search radius.
      final uri = Uri.https('photon.komoot.io', '/api/', {
        'q': config.$1,
        'lat': currentPos.latitude.toString(),
        'lon': currentPos.longitude.toString(),
        'limit': '50',
        'osm_tag': config.$2,
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) return [];
      final data = jsonDecode(response.body);
      final features = data is Map ? data['features'] as List? ?? [] : [];
      const Distance distance = Distance();
      final found = <SearchSuggestion>[];
      for (final feature in features) {
        if (feature is! Map) continue;
        final geometry = feature['geometry'] as Map?;
        final coordinates = geometry?['coordinates'] as List?;
        if (coordinates == null || coordinates.length < 2) continue;
        final props = Map<String, dynamic>.from(feature['properties'] ?? {});
        final point = LatLng(
          (coordinates[1] as num).toDouble(),
          (coordinates[0] as num).toDouble(),
        );
        final km = distance.as(LengthUnit.Meter, currentPos, point) / 1000.0;
        if (km > 5.0) continue;
        final name = (props['name'] ?? props['street'] ??
            (lang == 'hu' ? 'Névtelen hely' : 'Unnamed place')).toString();
        final city = (props['city'] ?? props['district'] ?? '').toString();
        found.add(SearchSuggestion(
          title: name,
          subtitle: city.isEmpty ? category : '$category • $city',
          location: point,
          distanceKm: km,
        ));
      }
      found.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
      return found.take(30).toList();
    } catch (_) {
      return [];
    }
  }

}
