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

  Future<void> _routeToDestination(LatLng destLatLng, String label) async {
    FocusScope.of(context).unfocus();
    setState(() {
      suggestions = [];
      isSearchFocused = false;
      destinationPos = destLatLng;
      destinationName = label;
      searchController.text = label;
    });

    final dirUrl = Uri.parse(
        "https://api.mapbox.com/directions/v5/mapbox/driving/${currentPos.longitude},${currentPos.latitude};${destLatLng.longitude},${destLatLng.latitude}?geometries=geojson&overview=full&steps=true&language=$lang&access_token=$mapboxToken");
    final dirRes = await http.get(dirUrl);
    if (dirRes.statusCode != 200) return;

    final dirData = jsonDecode(dirRes.body);
    final routes = dirData['routes'] as List;
    if (routes.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t('addr_not_found'))),
        );
      }
      return;
    }

    final route = routes[0];
    final coords = route['geometry']['coordinates'] as List;
    final legs = route['legs'] as List;

    setState(() {
      routePoints = coords.map((c) => LatLng(c[1], c[0])).toList();
      routeSteps = legs[0]['steps'] as List;
      totalRemainingKm = (route['distance'] as num) / 1000.0;
      totalEtaMin = max(1, ((route['duration'] as num) / 60.0).round());
      simIndex = 0;
    });

    final bounds =
        LatLngBounds.fromPoints([currentPos, destLatLng, ...routePoints]);
    mapController.fitCamera(
      CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(55)),
    );

    lastWaysFetchPos = null;
    await _fetchNearbyRoadsIfNeeded(currentPos);
    _updateNavigationAndSend();
  }

  void _clearRouteAndSearch() {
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
      'fuel' => 'node(around:5000,${currentPos.latitude},${currentPos.longitude})["amenity"="fuel"];way(around:5000,${currentPos.latitude},${currentPos.longitude})["amenity"="fuel"];',
      'food' => 'node(around:5000,${currentPos.latitude},${currentPos.longitude})["amenity"~"restaurant|cafe|fast_food"];way(around:5000,${currentPos.latitude},${currentPos.longitude})["amenity"~"restaurant|cafe|fast_food"];',
      'shop' => 'node(around:5000,${currentPos.latitude},${currentPos.longitude})["shop"~"supermarket|convenience|mall"];way(around:5000,${currentPos.latitude},${currentPos.longitude})["shop"~"supermarket|convenience|mall"];',
      'parking' => 'node(around:5000,${currentPos.latitude},${currentPos.longitude})["amenity"="parking"];way(around:5000,${currentPos.latitude},${currentPos.longitude})["amenity"="parking"];',
      _ => '',
    };
    if (tagFilter.isEmpty) return;
    setState(() {
      isSearchingPlaces = true;
      suggestions = [];
      isSearchFocused = true;
    });
    final query = '[out:json][timeout:15];($tagFilter);out center tags;';
    final endpoints = [
      'https://overpass-api.de/api/interpreter',
      'https://overpass.kumi.systems/api/interpreter',
    ];
    try {
      http.Response? response;
      for (final endpoint in endpoints) {
        try {
          final result = await http.post(Uri.parse(endpoint),
              headers: {'Content-Type': 'application/x-www-form-urlencoded'},
              body: {'data': query}).timeout(const Duration(seconds: 18));
          if (result.statusCode == 200) {
            response = result;
            break;
          }
        } catch (_) {}
      }
      if (response == null) throw Exception('POI service unavailable');
      final data = jsonDecode(response.body);
      final elements = data['elements'] as List? ?? [];
      const Distance distance = Distance();
      final found = <SearchSuggestion>[];
      for (final raw in elements) {
        final el = Map<String, dynamic>.from(raw as Map);
        final tags = Map<String, dynamic>.from(el['tags'] ?? {});
        final center = el['center'] as Map?;
        final lat = el['lat'] ?? center?['lat'];
        final lon = el['lon'] ?? center?['lon'];
        if (lat == null || lon == null) continue;
        final point = LatLng((lat as num).toDouble(), (lon as num).toDouble());
        final name = (tags['name'] ?? tags['brand'] ?? tags['operator'] ??
            (lang == 'hu' ? 'Névtelen hely' : 'Unnamed place')).toString();
        final type = (tags['amenity'] ?? tags['shop'] ?? category).toString().replaceAll('_', ' ');
        final km = distance.as(LengthUnit.Meter, currentPos, point) / 1000.0;
        found.add(SearchSuggestion(
          title: name,
          subtitle: '${type[0].toUpperCase()}${type.substring(1)} • ${km < 1 ? (km * 1000).round().toString() + ' m' : km.toStringAsFixed(1) + ' km'}',
          location: point,
          distanceKm: km,
        ));
      }
      found.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
      if (!mounted) return;
      setState(() {
        suggestions = found.take(30).toList();
        isSearchingPlaces = false;
      });
      if (found.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(lang == 'hu' ? 'Nem találtam közeli helyet.' : 'No nearby places found.')));
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => isSearchingPlaces = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(lang == 'hu' ? 'A közeli helyek keresése most nem sikerült.' : 'Nearby search failed. Please try again.')));
    }
  }
}
