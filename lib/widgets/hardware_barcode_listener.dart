import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:async';

/// Wraps a screen to listen globally to physical HID barcode scanner input.
/// When rapid keystrokes ending in an Enter key (\n) are detected, it triggers `onBarcodeScanned`.
class HardwareBarcodeListener extends StatefulWidget {
  final Widget child;
  final Function(String barcode) onBarcodeScanned;
  final Duration debounceDuration;

  const HardwareBarcodeListener({
    super.key,
    required this.child,
    required this.onBarcodeScanned,
    this.debounceDuration = const Duration(milliseconds: 100),
  });

  @override
  State<HardwareBarcodeListener> createState() => _HardwareBarcodeListenerState();
}

class _HardwareBarcodeListenerState extends State<HardwareBarcodeListener> {
  final FocusNode _focusNode = FocusNode();
  String _barcodeBuffer = '';
  Timer? _debounceTimer;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _focusNode.dispose();
    _debounceTimer?.cancel();
    super.dispose();
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent) {
      if (event.logicalKey == LogicalKeyboardKey.enter) {
        if (_barcodeBuffer.isNotEmpty) {
          final scannedBarcode = _barcodeBuffer;
          _barcodeBuffer = '';
          widget.onBarcodeScanned(scannedBarcode);
          return true;
        }
      } else if (event.character != null && event.character!.isNotEmpty) {
        // Only accept printable characters
        _barcodeBuffer += event.character!;
        
        // Reset the buffer if it takes too long between keystrokes
        // Physical scanners type very fast (usually under 50ms per char)
        _debounceTimer?.cancel();
        _debounceTimer = Timer(widget.debounceDuration, () {
          _barcodeBuffer = '';
        });
        return false; // Don't consume it completely just in case it's a real keyboard input
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // We wrap it in Focus so we can optionally request focus, though HardwareKeyboard handles global events
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      canRequestFocus: true,
      child: widget.child,
    );
  }
}
