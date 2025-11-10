import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'dart:async';
import 'dart:ui' as ui;
import 'dart:typed_data';
import 'dart:math';

class BusBeeTrackingScreen extends StatefulWidget {
  final Map<String, dynamic> busInfo;

  const BusBeeTrackingScreen({
    Key? key,
    required this.busInfo,
  }) : super(key: key);

  @override
  State<BusBeeTrackingScreen> createState() => _BusBeeTrackingScreenState();
}

class _BusBeeTrackingScreenState extends State<BusBeeTrackingScreen> {
  GoogleMapController? _mapController;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseDatabase _realtimeDb = FirebaseDatabase.instance;
  StreamSubscription? _busLocationSubscription;
  StreamSubscription<Position>? _userLocationSubscription;
  
  LatLng? _currentBusLocation;
  LatLng? _userLocation;
  LatLng? _previousBusLocation;
  double _currentSpeed = 0.0;
  double _busAltitude = 0.0;
  double _busAccuracy = 0.0;
  bool _isFavorite = false;
  bool _isOnline = true;
  String _lastUpdateTime = 'Unknown';
  bool _locationPermissionGranted = false;
  int _lastUpdateTimestamp = 0;
  bool _isDataStale = false;
  
  // Map markers and polylines
  Set<Marker> _markers = {};
  Set<Polyline> _polylines = {};
  BitmapDescriptor? _busIcon;
  BitmapDescriptor? _userIcon;
  List<LatLng> _busTrail = [];
  final int _maxTrailPoints = 20;
  
  @override
  void initState() {
    super.initState();
    _createBusIcon();
    _createUserIcon();
    _requestLocationPermission();
    _initializeBusTracking();
    _checkIfFavorite();
  }

  @override
  void dispose() {
    _busLocationSubscription?.cancel();
    _userLocationSubscription?.cancel();
    _mapController?.dispose();
    super.dispose();
  }

  Future<void> _createUserIcon() async {
    try {
      _userIcon = BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueBlue);
      setState(() {});
    } catch (e) {
      print('Error creating user icon: $e');
    }
  }

  Future<void> _requestLocationPermission() async {
    try {
      LocationPermission permission = await Geolocator.checkPermission();
      
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          print('Location permission denied');
          return;
        }
      }
      
      if (permission == LocationPermission.deniedForever) {
        print('Location permissions are permanently denied');
        return;
      }

      setState(() {
        _locationPermissionGranted = true;
      });
      
      _startUserLocationTracking();
    } catch (e) {
      print('Error requesting location permission: $e');
    }
  }

  void _startUserLocationTracking() {
    const locationSettings = LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 10,
    );

    _userLocationSubscription = Geolocator.getPositionStream(
      locationSettings: locationSettings,
    ).listen((Position position) {
      setState(() {
        _userLocation = LatLng(position.latitude, position.longitude);
        _updateMarkers();
      });
    });

    Geolocator.getCurrentPosition().then((position) {
      setState(() {
        _userLocation = LatLng(position.latitude, position.longitude);
        _updateMarkers();
      });
    });
  }

  Future<void> _createBusIcon() async {
    try {
      final imageData = await rootBundle.load('assets/icons/bus_icon_on_map.png');
      final bytes = imageData.buffer.asUint8List();
      
      final ui.Codec codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 100,
        targetHeight: 100,
      );
      final ui.FrameInfo frameInfo = await codec.getNextFrame();
      final ByteData? resizedData = await frameInfo.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      
      final icon = await _createMarkerWithLabel(
        resizedData!.buffer.asUint8List(),
        widget.busInfo['busNumber'],
      );
      
      setState(() {
        _busIcon = icon;
        if (_currentBusLocation != null) {
          _updateMarkers();
        }
      });
    } catch (e) {
      print('Error loading bus icon: $e');
      setState(() {
        _busIcon = BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueYellow);
      });
    }
  }

  Future<BitmapDescriptor> _createMarkerWithLabel(Uint8List iconBytes, String label) async {
    final ui.PictureRecorder pictureRecorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(pictureRecorder);
    
    final ui.Codec codec = await ui.instantiateImageCodec(iconBytes);
    final ui.FrameInfo frameInfo = await codec.getNextFrame();
    final ui.Image busImage = frameInfo.image;
    
    final int busWidth = busImage.width;
    final int busHeight = busImage.height;
    final int labelHeight = 40;
    final int totalHeight = labelHeight + busHeight;
    
    final Paint bgPaint = Paint()
      ..color = const Color(0xFFFFC107)
      ..style = PaintingStyle.fill;
    
    final RRect labelBackground = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, busWidth.toDouble(), labelHeight.toDouble()),
      const Radius.circular(8),
    );
    canvas.drawRRect(labelBackground, bgPaint);
    
    final Paint borderPaint = Paint()
      ..color = Colors.black87
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRRect(labelBackground, borderPaint);
    
    final textPainter = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: Colors.black87,
          fontSize: 24,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    textPainter.layout();
    
    final double textX = (busWidth - textPainter.width) / 2;
    final double textY = (labelHeight - textPainter.height) / 2;
    textPainter.paint(canvas, Offset(textX, textY));
    
    canvas.drawImage(busImage, Offset(0, labelHeight.toDouble()), Paint());
    
    final ui.Image markerImage = await pictureRecorder.endRecording().toImage(
      busWidth,
      totalHeight,
    );
    
    final ByteData? byteData = await markerImage.toByteData(
      format: ui.ImageByteFormat.png,
    );
    
    return BitmapDescriptor.fromBytes(byteData!.buffer.asUint8List());
  }

  double _getDistance(LatLng from, LatLng to) {
    const double earthRadius = 6371000;
    final double lat1 = from.latitude * pi / 180;
    final double lat2 = to.latitude * pi / 180;
    final double dLat = (to.latitude - from.latitude) * pi / 180;
    final double dLon = (to.longitude - from.longitude) * pi / 180;
    
    final double a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2);
    final double c = 2 * atan2(sqrt(a), sqrt(1 - a));
    
    return earthRadius * c;
  }

  void _initializeBusTracking() {
    if (widget.busInfo['latitude'] != null && widget.busInfo['longitude'] != null) {
      _currentBusLocation = LatLng(
        widget.busInfo['latitude'],
        widget.busInfo['longitude'],
      );
      _busTrail.add(_currentBusLocation!);
      _updateMarkers();
    }

    final busId = widget.busInfo['id'];
    final DatabaseReference busRef = _realtimeDb.ref('buses/$busId');
    
    print('🔗 Listening to: buses/$busId');
    
    _busLocationSubscription = busRef.onValue.listen((DatabaseEvent event) {
      if (event.snapshot.exists) {
        final data = Map<String, dynamic>.from(event.snapshot.value as Map);
        
        print('📡 Firebase data received: $data');
        
        setState(() {
          // Update location
          if (data['latitude'] != null && data['longitude'] != null) {
            _previousBusLocation = _currentBusLocation;
            _currentBusLocation = LatLng(
              (data['latitude'] as num).toDouble(),
              (data['longitude'] as num).toDouble(),
            );
            
            // Add to trail with distance check
            if (_busTrail.isEmpty || 
                _getDistance(_busTrail.last, _currentBusLocation!) > 15) {
              _busTrail.add(_currentBusLocation!);
              if (_busTrail.length > _maxTrailPoints) {
                _busTrail.removeAt(0);
              }
            }
            
            // Animate camera to new location smoothly
            if (_previousBusLocation != null && _previousBusLocation != _currentBusLocation) {
              _animateToLocation(_currentBusLocation!);
            }
            
            _updateMarkers();
            _updatePolylines();
          }
          
          // Update speed, altitude, accuracy
          _currentSpeed = (data['speed'] ?? 0.0).toDouble();
          _busAltitude = (data['altitude'] ?? 0.0).toDouble();
          _busAccuracy = (data['accuracy'] ?? 0.0).toDouble();
          _isOnline = data['isOnline'] ?? false;
          _lastUpdateTimestamp = (data['lastLocationUpdate'] ?? 0) as int;
          
          // Check if data is stale (older than 30 seconds)
          if (_lastUpdateTimestamp > 0) {
            final timeDiff = DateTime.now().millisecondsSinceEpoch - _lastUpdateTimestamp;
            _isDataStale = timeDiff > 30000;
          }
          
          // Format timestamp
          if (_lastUpdateTimestamp > 0) {
            try {
              final dateTime = DateTime.fromMillisecondsSinceEpoch(_lastUpdateTimestamp);
              _lastUpdateTime = '${dateTime.hour.toString().padLeft(2, '0')}:${dateTime.minute.toString().padLeft(2, '0')}:${dateTime.second.toString().padLeft(2, '0')}';
            } catch (e) {
              _lastUpdateTime = 'Error parsing time';
            }
          }
        });
      } else {
        print('❌ No data available for bus');
      }
    }, onError: (error) {
      print('❌ Firebase error: $error');
    });
  }

  void _updatePolylines() {
    if (_busTrail.length > 1) {
      _polylines = {
        Polyline(
          polylineId: PolylineId('bus_trail'),
          points: _busTrail,
          color: const Color(0xFFFFC107),
          width: 4,
          geodesic: true,
        ),
      };
    }
  }

  void _updateMarkers() {
    if (_currentBusLocation == null) return;

    Set<Marker> markers = {
      Marker(
        markerId: MarkerId(widget.busInfo['id']),
        position: _currentBusLocation!,
        icon: _busIcon ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueYellow),
        anchor: const Offset(0.5, 0.85),
        infoWindow: InfoWindow(
          title: 'Bus ${widget.busInfo['busNumber']}',
          snippet: 'Speed: ${_currentSpeed.toStringAsFixed(1)} km/h | Accuracy: ${_busAccuracy.toStringAsFixed(0)}m',
        ),
      ),
    };

    if (_userLocation != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('user_location'),
          position: _userLocation!,
          icon: _userIcon ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueBlue),
          infoWindow: const InfoWindow(title: 'Your Location'),
          anchor: const Offset(0.5, 0.5),
        ),
      );
    }

    setState(() {
      _markers = markers;
    });
  }

  void _animateToLocation(LatLng location) {
    _mapController?.animateCamera(
      CameraUpdate.newLatLng(location),
    );
  }

  void _zoomToFitBoth() {
    if (_currentBusLocation != null && _userLocation != null) {
      final bounds = _getBounds(_currentBusLocation!, _userLocation!);
      _mapController?.animateCamera(
        CameraUpdate.newLatLngBounds(bounds, 100),
      );
    }
  }

  LatLngBounds _getBounds(LatLng p1, LatLng p2) {
    return LatLngBounds(
      southwest: LatLng(
        min(p1.latitude, p2.latitude),
        min(p1.longitude, p2.longitude),
      ),
      northeast: LatLng(
        max(p1.latitude, p2.latitude),
        max(p1.longitude, p2.longitude),
      ),
    );
  }

  Future<void> _checkIfFavorite() async {
    final user = FirebaseAuth.instance.currentUser;
    
    if (user == null) {
      setState(() => _isFavorite = false);
      return;
    }
    
    try {
      final doc = await _firestore
          .collection('users')
          .doc(user.uid)
          .collection('favorites')
          .doc(widget.busInfo['id'])
          .get();
      
      setState(() => _isFavorite = doc.exists);
    } catch (e) {
      print('Error checking favorite: $e');
    }
  }

  Future<void> _toggleFavorite() async {
    final user = FirebaseAuth.instance.currentUser;
    
    if (user == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please login to add favorites')),
        );
      }
      return;
    }
    
    try {
      final favoriteRef = _firestore
          .collection('users')
          .doc(user.uid)
          .collection('favorites')
          .doc(widget.busInfo['id']);
      
      if (_isFavorite) {
        await favoriteRef.delete();
        setState(() => _isFavorite = false);
      } else {
        await favoriteRef.set({
          'busNumber': widget.busInfo['busNumber'],
          'routeName': widget.busInfo['route'],
          'nextStop': widget.busInfo['toStop'],
          'operatorName': widget.busInfo['operatorName'],
          'timestamp': FieldValue.serverTimestamp(),
        });
        setState(() => _isFavorite = true);
      }
    } catch (e) {
      print('Error toggling favorite: $e');
    }
  }

  void _onMapCreated(GoogleMapController controller) {
    _mapController = controller;
    if (_currentBusLocation != null) {
      _animateToLocation(_currentBusLocation!);
    }
  }

  String _getDistanceText() {
    if (_currentBusLocation == null || _userLocation == null) {
      return 'Calculating...';
    }
    final distance = _getDistance(_userLocation!, _currentBusLocation!);
    if (distance < 1000) {
      return '${distance.toStringAsFixed(0)}m';
    } else {
      return '${(distance / 1000).toStringAsFixed(2)}km';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 2,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.black),
          onPressed: () => Navigator.pop(context),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Tracking Bus',
              style: TextStyle(fontSize: 14, color: Colors.grey[600]),
            ),
            Text(
              widget.busInfo['busNumber'],
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.black87,
              ),
            ),
          ],
        ),
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 16),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: _isOnline ? Colors.green[100] : Colors.red[100],
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: _isOnline ? Colors.green : Colors.red,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  _isOnline ? 'Online' : 'Offline',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: _isOnline ? Colors.green[700] : Colors.red[700],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            flex: 5,
            child: Stack(
              children: [
                _currentBusLocation != null
                    ? GoogleMap(
                        onMapCreated: _onMapCreated,
                        initialCameraPosition: CameraPosition(
                          target: _currentBusLocation!,
                          zoom: 15,
                        ),
                        markers: _markers,
                        polylines: _polylines,
                        myLocationEnabled: false,
                        myLocationButtonEnabled: false,
                        zoomControlsEnabled: false,
                        mapToolbarEnabled: false,
                      )
                    : Container(
                        color: Colors.grey[300],
                        child: const Center(
                          child: CircularProgressIndicator(color: Color(0xFFFFC107)),
                        ),
                      ),
                Positioned(
                  right: 16,
                  bottom: 80,
                  child: Column(
                    children: [
                      FloatingActionButton(
                        heroTag: 'centerBus',
                        onPressed: () {
                          if (_currentBusLocation != null) {
                            _animateToLocation(_currentBusLocation!);
                          }
                        },
                        backgroundColor: Colors.white,
                        elevation: 4,
                        child: const Icon(Icons.directions_bus, color: Color(0xFFFFC107)),
                      ),
                      const SizedBox(height: 12),
                      if (_userLocation != null)
                        FloatingActionButton(
                          heroTag: 'centerUser',
                          onPressed: () {
                            if (_userLocation != null) {
                              _animateToLocation(_userLocation!);
                            }
                          },
                          backgroundColor: Colors.white,
                          elevation: 4,
                          child: const Icon(Icons.my_location, color: Colors.blue),
                        ),
                      const SizedBox(height: 12),
                      if (_userLocation != null && _currentBusLocation != null)
                        FloatingActionButton(
                          heroTag: 'fitBoth',
                          onPressed: _zoomToFitBoth,
                          backgroundColor: Colors.white,
                          elevation: 4,
                          child: const Icon(Icons.fit_screen, color: Colors.purple),
                        ),
                    ],
                  ),
                ),
                if (_isDataStale)
                  Positioned(
                    top: 16,
                    left: 16,
                    right: 16,
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.orange[100],
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.orange[700]!, width: 1),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.warning_amber, color: Colors.orange[700], size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Location data is older than 30 seconds',
                              style: TextStyle(
                                color: Colors.orange[700],
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Container(height: 1, color: Colors.grey[300]),
          Expanded(
            flex: 4,
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Bus Information',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'Updated: $_lastUpdateTime',
                          style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _buildInfoCard(Icons.directions_bus, 'Bus Number', widget.busInfo['busNumber'], Colors.blue),
                    const SizedBox(height: 12),
                    _buildInfoCard(Icons.route, 'Route Name', widget.busInfo['route'], Colors.purple),
                    const SizedBox(height: 12),
                    _buildInfoCard(Icons.speed, 'Current Speed', '${_currentSpeed.toStringAsFixed(1)} km/h', Colors.green),
                    const SizedBox(height: 12),
                    _buildInfoCard(Icons.my_location, 'GPS Accuracy', '${_busAccuracy.toStringAsFixed(0)}m', Colors.teal),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: () => Navigator.popUntil(context, (route) => route.isFirst),
                            icon: const Icon(Icons.search, size: 20),
                            label: const Text('Route Search', style: TextStyle(fontWeight: FontWeight.bold)),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFFFC107),
                              foregroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: _toggleFavorite,
                            icon: Icon(_isFavorite ? Icons.favorite : Icons.favorite_border, size: 20),
                            label: Text(
                              _isFavorite ? 'Favorited' : 'Add Favorite',
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _isFavorite ? Colors.red : Colors.white,
                              foregroundColor: _isFavorite ? Colors.white : Colors.red,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                                side: BorderSide(color: Colors.red, width: _isFavorite ? 0 : 2),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoCard(IconData icon, String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withOpacity(0.2),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: 11, color: Colors.grey[600])),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}