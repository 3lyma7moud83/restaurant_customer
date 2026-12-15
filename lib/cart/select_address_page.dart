import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ui/app_motion.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../core/config/env.dart';
import '../core/location/delivery_gps_service.dart';
import '../core/location/location_service.dart';
import '../core/theme/app_theme.dart';
import '../core/ui/app_snackbar.dart';
import '../core/ui/input_focus_guard.dart';

class SelectAddressPage extends StatefulWidget {
  const SelectAddressPage({
    super.key,
    this.initialLat,
    this.initialLng,
    this.initialAddress,
    this.initialHouseNumber,
    this.initialCustomerName,
    this.initialCustomerPhone,
    this.gpsService,
    this.addressLookup,
    this.tileProvider,
  });

  final double? initialLat;
  final double? initialLng;
  final String? initialAddress;
  final String? initialHouseNumber;
  final String? initialCustomerName;
  final String? initialCustomerPhone;
  final DeliveryGpsService? gpsService;
  final Future<LocationAddressDetails?> Function(LatLng point)? addressLookup;
  final TileProvider? tileProvider;

  @override
  State<SelectAddressPage> createState() => _SelectAddressPageState();
}

class _SelectAddressPageState extends State<SelectAddressPage> {
  static const Duration _mapIdleDebounce = Duration(milliseconds: 700);
  static const LatLng _fallbackCenter = LatLng(30.0444, 31.2357);

  final MapController _controller = MapController();
  final TextEditingController _addressController = TextEditingController();
  final TextEditingController _houseNumberController = TextEditingController();
  final FocusNode _addressFocusNode = FocusNode();
  final FocusNode _houseNumberFocusNode = FocusNode();
  final ValueNotifier<LatLng> _centerNotifier =
      ValueNotifier<LatLng>(_fallbackCenter);

  Timer? _mapIdleTimer;

  String _statusMessage = 'جارٍ تحديد موقعك بدقة عالية...';
  bool loadingAddress = false;
  bool locatingUser = false;
  bool _satelliteMode = false;
  bool _mapIsMoving = false;
  int _addressRequestId = 0;
  int _locationSelectionNonce = 0;

  LatLng? _selectedPoint;
  LatLng? _currentLocationPoint;
  double? _gpsAccuracyMeters;
  DeliveryGpsFailure? _gpsFailure;

  String? get _mapboxToken {
    try {
      final value = AppEnv.mapboxToken.trim();
      return value.isEmpty ? null : value;
    } catch (_) {
      return null;
    }
  }

  String get _tileUrlTemplate {
    final token = _mapboxToken;
    if (token == null) {
      return 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
    }

    return _satelliteMode
        ? 'https://api.mapbox.com/styles/v1/mapbox/satellite-streets-v12/tiles/256/{z}/{x}/{y}@2x?access_token=$token'
        : 'https://api.mapbox.com/styles/v1/mapbox/streets-v12/tiles/256/{z}/{x}/{y}@2x?access_token=$token';
  }

  String get _accuracyStatus {
    if (_gpsFailure == DeliveryGpsFailure.inaccurate) return 'مرفوضة';
    final accuracy = _gpsAccuracyMeters;
    if (accuracy == null) {
      return 'غير متاحة';
    }
    if (accuracy <= 10) {
      return 'ممتازة';
    }
    if (accuracy <= 30) {
      return 'جيدة';
    }
    return 'ضعيفة';
  }

  Color get _accuracyColor {
    if (_gpsFailure == DeliveryGpsFailure.inaccurate) {
      return AppTheme.colorsOf(context).danger;
    }
    final accuracy = _gpsAccuracyMeters;
    if (accuracy == null) {
      return AppTheme.colorsOf(context).textSecondary;
    }
    if (accuracy <= 10) {
      return AppTheme.colorsOf(context).success;
    }
    if (accuracy <= 30) {
      return AppTheme.colorsOf(context).warning;
    }
    return AppTheme.colorsOf(context).danger;
  }

  bool get _canConfirm =>
      _selectedPoint != null &&
      !loadingAddress &&
      !locatingUser &&
      !_mapIsMoving &&
      _addressController.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    if (widget.initialLat != null && widget.initialLng != null) {
      _selectedPoint = LatLng(widget.initialLat!, widget.initialLng!);
      _centerNotifier.value = _selectedPoint!;
    }

    _addressController.text = widget.initialAddress?.trim() ?? '';
    _houseNumberController.text = widget.initialHouseNumber?.trim() ?? '';

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }

      final initialPoint = _selectedPoint;
      if (initialPoint != null) {
        _controller.move(initialPoint, 18);
        setState(() =>
            _statusMessage = 'راجع موقع التسليم على الخريطة أو عدّله ثم أكد.');
      } else {
        unawaited(_centerOnUserLocation());
      }
    });
  }

  @override
  void dispose() {
    _mapIdleTimer?.cancel();
    _controller.dispose();
    _addressController.dispose();
    _houseNumberController.dispose();
    _addressFocusNode.dispose();
    _houseNumberFocusNode.dispose();
    _centerNotifier.dispose();
    super.dispose();
  }

  Future<void> _centerOnUserLocation() async {
    if (locatingUser) return;
    final selectionNonce = ++_locationSelectionNonce;
    setState(() {
      locatingUser = true;
      _gpsFailure = null;
      _statusMessage = 'جارٍ تحديد موقع GPS؛ يمكنك تحريك الدبوس يدوياً.';
    });
    final result = await (widget.gpsService ?? DeliveryGpsService()).acquire();
    if (!mounted) return;
    if (selectionNonce != _locationSelectionNonce) {
      setState(() => locatingUser = false);
      return;
    }
    final position = result.position;
    if (position == null) {
      setState(() {
        locatingUser = false;
        _gpsFailure = result.failure;
        _gpsAccuracyMeters = result.rejectedAccuracy;
        _statusMessage = switch (result.failure) {
          DeliveryGpsFailure.serviceDisabled =>
            'خدمة الموقع مغلقة. فعّلها أو حدد الموقع يدوياً.',
          DeliveryGpsFailure.denied =>
            'لم تُمنح صلاحية الموقع. أعد المحاولة أو حدد الموقع يدوياً.',
          DeliveryGpsFailure.deniedForever =>
            'صلاحية الموقع مرفوضة دائماً. افتح إعدادات التطبيق أو حدد الموقع يدوياً.',
          DeliveryGpsFailure.timeout =>
            'انتهت مهلة تحديد الموقع. أعد المحاولة أو حدد الموقع يدوياً.',
          DeliveryGpsFailure.inaccurate =>
            'قراءة GPS قديمة أو دقتها ضعيفة. أعد المحاولة أو حدد الموقع يدوياً.',
          _ => 'تعذر تحديد الموقع. أعد المحاولة أو حدد الموقع يدوياً.',
        };
      });
      return;
    }
    final point = LatLng(position.latitude, position.longitude);
    setState(() {
      locatingUser = false;
      _currentLocationPoint = point;
      _gpsAccuracyMeters = position.accuracy;
    });
    await _selectCenter(point,
        animate: true,
        statusMessage: 'راجع الدبوس وحدد مدخل المبنى ثم أكد الموقع.');
  }

  Future<void> _selectCenter(
    LatLng point, {
    bool animate = false,
    String statusMessage = 'جارٍ تحديد العنوان...',
  }) async {
    final timer = Stopwatch()..start();
    _mapIdleTimer?.cancel();
    _centerNotifier.value = point;

    setState(() {
      _selectedPoint = point;
      loadingAddress = true;
      _mapIsMoving = false;
      _statusMessage = statusMessage;
    });

    if (animate) {
      _controller.move(point, 18);
    }
    await _resolveAddress(point);
    _logLocationPhase(
      'select_center.finished',
      stopwatch: timer,
    );
  }

  Future<void> _resolveAddress(LatLng point) async {
    final token = _mapboxToken;
    if (token == null && widget.addressLookup == null) {
      if (!mounted) {
        return;
      }
      setState(() {
        loadingAddress = false;
        _statusMessage =
            'تعذر تحميل عنوان تلقائيًا بسبب إعدادات الخرائط. اكتب العنوان يدويًا ثم أكد.';
      });
      return;
    }

    final requestId = ++_addressRequestId;
    final timer = Stopwatch()..start();
    _logLocationPhase('resolve_address.started');
    final originalAddress = _addressController.text;
    final originalHouseNumber = _houseNumberController.text;
    final details = widget.addressLookup != null
        ? await widget.addressLookup!(point)
        : await LocationService.getAddressDetails(
            lat: point.latitude,
            lng: point.longitude,
            token: token!,
          );

    if (!mounted || requestId != _addressRequestId) {
      return;
    }

    if (details == null) {
      setState(() {
        loadingAddress = false;
        _statusMessage =
            'تعذر تحديد العنوان تلقائيًا. يمكنك كتابة العنوان يدويًا بعد ثبات الموقع.';
      });
      _logLocationPhase(
        'resolve_address.empty_result',
        stopwatch: timer,
      );
      return;
    }

    if (_addressController.text == originalAddress) {
      _setControllerValue(
        _addressController,
        details.address,
        focusNode: _addressFocusNode,
        skipIfFocused: true,
      );
    }
    if (_houseNumberController.text == originalHouseNumber &&
        (details.houseNumber ?? '').trim().isNotEmpty) {
      _setControllerValue(
        _houseNumberController,
        details.houseNumber!.trim(),
        focusNode: _houseNumberFocusNode,
        skipIfFocused: true,
      );
    }

    setState(() {
      loadingAddress = false;
      _statusMessage = 'راجع الدبوس والعنوان وحدد مدخل المبنى ثم أكد الموقع.';
    });
    _logLocationPhase(
      'resolve_address.finished',
      stopwatch: timer,
    );
  }

  void _handlePositionChanged(MapCamera camera, bool hasGesture) {
    final center = camera.center;
    _centerNotifier.value = center;

    if (!hasGesture) {
      return;
    }

    _mapIdleTimer?.cancel();
    ++_locationSelectionNonce;
    ++_addressRequestId;
    _selectedPoint = center;
    if (!_mapIsMoving && mounted) {
      setState(() {
        _mapIsMoving = true;
        loadingAddress = false;
        _statusMessage = 'حرّك الخريطة حتى يصبح الدبوس فوق موقع التسليم.';
      });
    }

    _mapIdleTimer = Timer(_mapIdleDebounce, () {
      if (!mounted) {
        return;
      }
      unawaited(_selectCenter(
        _centerNotifier.value,
        statusMessage: 'جارٍ تحميل عنوان الموقع المحدد...',
      ));
    });
  }

  Future<void> _confirm() async {
    if (!mounted) {
      return;
    }
    if (_selectedPoint == null || loadingAddress || _mapIsMoving) {
      return;
    }

    final address = _addressController.text.trim();
    if (address.isEmpty) {
      _showSnack('اكتب عنوان التوصيل قبل المتابعة.');
      return;
    }

    final houseNumber = _houseNumberController.text.trim();

    await InputFocusGuard.prepareForUiTransition(context: context);
    if (!mounted) {
      return;
    }
    Navigator.pop(context, {
      'address': address,
      'formatted_address': address,
      'lat': _selectedPoint!.latitude,
      'lng': _selectedPoint!.longitude,
      'latitude': _selectedPoint!.latitude,
      'longitude': _selectedPoint!.longitude,
      'accuracy': _gpsAccuracyMeters,
      'house_number': houseNumber,
      // Backward-compatible keys for existing consumers.
      'fullAddress': address,
      'houseNumber': houseNumber,
    });
  }

  void _toggleSatelliteMode() {
    setState(() => _satelliteMode = !_satelliteMode);
  }

  void _setControllerValue(
    TextEditingController controller,
    String value, {
    FocusNode? focusNode,
    bool skipIfFocused = false,
  }) {
    if (controller.text == value) {
      return;
    }
    if (skipIfFocused && focusNode?.hasFocus == true) {
      return;
    }

    controller.value = controller.value.copyWith(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
      composing: TextRange.empty,
    );
  }

  void _showSnack(String message) {
    AppSnackBar.show(context, message: message);
  }

  void _logLocationPhase(
    String phase, {
    Stopwatch? stopwatch,
  }) {
    final elapsed =
        stopwatch == null ? '' : ' elapsed_ms=${stopwatch.elapsedMilliseconds}';
    debugPrint('[SelectAddressPage] phase=$phase$elapsed');
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final initialCenter = _selectedPoint ?? _fallbackCenter;

    return Scaffold(
      appBar: AppBar(title: const Text('عنوان التوصيل')),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _controller,
            options: MapOptions(
              initialCenter: initialCenter,
              initialZoom: _selectedPoint == null ? 13 : 18,
              maxZoom: 20,
              onPositionChanged: _handlePositionChanged,
            ),
            children: [
              TileLayer(
                urlTemplate: _tileUrlTemplate,
                tileProvider: widget.tileProvider,
              ),
              if (_currentLocationPoint != null)
                MarkerLayer(
                  markers: [
                    Marker(
                      point: _currentLocationPoint!,
                      width: 28,
                      height: 28,
                      child: const _CurrentLocationMarker(),
                    ),
                  ],
                ),
            ],
          ),
          const IgnorePointer(
            child: Center(
              child: Padding(
                padding: EdgeInsets.only(bottom: 42),
                child: _DeliveryLocationMarker(),
              ),
            ),
          ),
          PositionedDirectional(
            top: 16,
            end: 16,
            child: Column(
              children: [
                _MapControlButton(
                  onPressed: locatingUser ? null : _centerOnUserLocation,
                  icon: locatingUser
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.my_location_rounded),
                ),
                const SizedBox(height: 10),
                _MapControlButton(
                  onPressed: _toggleSatelliteMode,
                  icon: Icon(
                    _satelliteMode
                        ? Icons.layers_clear_rounded
                        : Icons.satellite_alt_outlined,
                  ),
                ),
              ],
            ),
          ),
          PositionedDirectional(
            top: 16,
            start: 16,
            child: ValueListenableBuilder<LatLng>(
              valueListenable: _centerNotifier,
              builder: (context, center, _) {
                return _CoordinatePill(point: center);
              },
            ),
          ),
          PositionedDirectional(
            start: 16,
            end: 16,
            bottom: 20,
            child: AnimatedPadding(
              duration: AppMotion.duration(context, AppMotion.contentDuration),
              curve: Curves.easeOutCubic,
              padding: EdgeInsets.only(bottom: bottomInset),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [
                        BoxShadow(
                          color: AppTheme.colorsOf(context).shadow,
                          blurRadius: 18,
                          offset: Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Row(
                          children: [
                            if (loadingAddress || locatingUser)
                              const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                            const Spacer(),
                            Text(
                              'حدد موقعك',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.onSurface,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _statusMessage,
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            color: AppTheme.colorsOf(context).textSecondary,
                            height: 1.45,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (_gpsFailure == DeliveryGpsFailure.deniedForever ||
                            _gpsFailure == DeliveryGpsFailure.serviceDisabled)
                          TextButton(
                            onPressed: () =>
                                _gpsFailure == DeliveryGpsFailure.deniedForever
                                    ? Geolocator.openAppSettings()
                                    : Geolocator.openLocationSettings(),
                            child: const Text('فتح الإعدادات'),
                          ),
                        _AccuracySummary(
                          accuracyMeters: _gpsAccuracyMeters,
                          status: _accuracyStatus,
                          color: _accuracyColor,
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _addressController,
                          focusNode: _addressFocusNode,
                          onTapOutside: (_) => InputFocusGuard.dismiss(),
                          textAlign: TextAlign.right,
                          minLines: 2,
                          maxLines: 3,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            labelText: 'العنوان الحالي',
                            hintText:
                                'اكتب العنوان إذا لم يتم التقاطه تلقائيًا',
                            prefixIcon: Icon(Icons.location_on_outlined),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _houseNumberController,
                          focusNode: _houseNumberFocusNode,
                          onTapOutside: (_) => InputFocusGuard.dismiss(),
                          textAlign: TextAlign.right,
                          decoration: const InputDecoration(
                            labelText: 'رقم العمارة',
                            hintText: 'مثال: 12',
                            prefixIcon: Icon(Icons.home_outlined),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Column(
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed:
                              locatingUser ? null : _centerOnUserLocation,
                          icon: const Icon(Icons.my_location_rounded),
                          label: const Text('استخدام موقعي الحالي'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: _canConfirm ? _confirm : null,
                          icon: const Icon(Icons.done_rounded),
                          label: const Text('تأكيد الموقع'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CoordinatePill extends StatelessWidget {
  const _CoordinatePill({required this.point});

  final LatLng point;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: AppTheme.colorsOf(context).shadow,
            blurRadius: 14,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Text(
          '${point.latitude.toStringAsFixed(6)}, ${point.longitude.toStringAsFixed(6)}',
          textDirection: TextDirection.ltr,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface,
            fontSize: 12,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}

class _AccuracySummary extends StatelessWidget {
  const _AccuracySummary({
    required this.accuracyMeters,
    required this.status,
    required this.color,
  });

  final double? accuracyMeters;
  final String status;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final accuracyText = accuracyMeters == null
        ? 'دقة GPS غير متاحة'
        : 'دقة GPS التقريبية ${accuracyMeters!.round()} متر';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.24)),
      ),
      child: Row(
        children: [
          Icon(Icons.gps_fixed_rounded, color: color, size: 20),
          const SizedBox(width: 8),
          Text(
            status,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w900,
            ),
          ),
          const Spacer(),
          Text(
            accuracyText,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _MapControlButton extends StatelessWidget {
  const _MapControlButton({
    required this.onPressed,
    required this.icon,
  });

  final VoidCallback? onPressed;
  final Widget icon;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(16),
      elevation: 3,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: IconTheme(
              data: IconThemeData(
                color: Theme.of(context).colorScheme.onSurface,
                size: 22,
              ),
              child: icon,
            ),
          ),
        ),
      ),
    );
  }
}

class _CurrentLocationMarker extends StatelessWidget {
  const _CurrentLocationMarker();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppTheme.secondary.withValues(alpha: 0.22),
      ),
      padding: const EdgeInsets.all(5),
      child: Container(
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: AppTheme.secondary,
          border: Border.fromBorderSide(
            BorderSide(color: Colors.white, width: 2),
          ),
        ),
      ),
    );
  }
}

class _DeliveryLocationMarker extends StatelessWidget {
  const _DeliveryLocationMarker();

  @override
  Widget build(BuildContext context) {
    return Icon(
      Icons.location_pin,
      size: 52,
      color: Theme.of(context).colorScheme.primary,
      shadows: [
        Shadow(
          color: AppTheme.colorsOf(context).shadow,
          blurRadius: 10,
          offset: Offset(0, 4),
        ),
      ],
    );
  }
}
