import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cross_file/cross_file.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../features/production_workplace/production_workplace_diagnostics_repository.dart';

const _diagnosticAppVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '1.1.2+5',
);
const _diagnosticCommit = String.fromEnvironment(
  'APP_GIT_COMMIT',
  defaultValue: 'not_embedded',
);

/// First diagnostic-mode prototype: user selects a screen region and shares
/// a compact, privacy-conscious report plus a cropped screenshot.
class DiagnosticModeOverlay extends StatefulWidget {
  const DiagnosticModeOverlay({super.key, required this.child});

  final Widget child;

  @override
  State<DiagnosticModeOverlay> createState() => _DiagnosticModeOverlayState();
}

class _DiagnosticModeOverlayState extends State<DiagnosticModeOverlay> {
  final GlobalKey _captureKey = GlobalKey();
  final ProductionWorkplaceDiagnosticsRepository _diagnostics =
      ProductionWorkplaceDiagnosticsRepository();

  bool _selecting = false;
  bool _capturing = false;
  Offset? _selectionStart;
  Offset? _selectionCurrent;

  Rect? get _selection {
    final start = _selectionStart;
    final current = _selectionCurrent;
    if (start == null || current == null) return null;
    return Rect.fromPoints(start, current);
  }

  void _startSelection() {
    setState(() {
      _selecting = true;
      _selectionStart = null;
      _selectionCurrent = null;
    });
  }

  void _onPanStart(DragStartDetails details) {
    setState(() {
      _selectionStart = details.localPosition;
      _selectionCurrent = details.localPosition;
    });
  }

  void _onPanUpdate(DragUpdateDetails details) {
    setState(() => _selectionCurrent = details.localPosition);
  }

  Future<void> _onPanEnd(DragEndDetails details) async {
    final selected = _selection;
    if (selected == null || selected.width < 18 || selected.height < 18) {
      setState(() {
        _selecting = false;
        _selectionStart = null;
        _selectionCurrent = null;
      });
      _showMessage('Выдели область побольше, чтобы собрать диагностику.');
      return;
    }

    final overlayBox = context.findRenderObject() as RenderBox?;
    final globalRect = overlayBox == null
        ? selected
        : Rect.fromPoints(
            overlayBox.localToGlobal(selected.topLeft),
            overlayBox.localToGlobal(selected.bottomRight),
          );
    setState(() {
      _selecting = false;
      _capturing = true;
      _selectionStart = null;
      _selectionCurrent = null;
    });
    await WidgetsBinding.instance.endOfFrame;
    await _createPackage(globalRect);
  }

  Future<void> _createPackage(Rect selectedGlobalRect) async {
    ui.Image? fullImage;
    ui.Image? croppedImage;
    try {
      final boundary =
          _captureKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null || !boundary.attached) {
        throw StateError('Не удалось получить изображение экрана.');
      }
      final pixelRatio = MediaQuery.devicePixelRatioOf(context);
      final capturedFullImage = await boundary.toImage(pixelRatio: pixelRatio);
      fullImage = capturedFullImage;

      final boundaryOrigin = boundary.localToGlobal(Offset.zero);
      final localRect = selectedGlobalRect.shift(-boundaryOrigin);
      final sourceRect = Rect.fromLTWH(
        localRect.left * pixelRatio,
        localRect.top * pixelRatio,
        localRect.width * pixelRatio,
        localRect.height * pixelRatio,
      ).intersect(
        Rect.fromLTWH(
          0,
          0,
          capturedFullImage.width.toDouble(),
          capturedFullImage.height.toDouble(),
        ),
      );
      if (sourceRect.width < 1 || sourceRect.height < 1) {
        throw StateError('Выделенная область не попала в изображение экрана.');
      }

      final outputWidth = sourceRect.width.round().clamp(1, 4096).toInt();
      final outputHeight = sourceRect.height.round().clamp(1, 4096).toInt();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        capturedFullImage,
        sourceRect,
        Rect.fromLTWH(0, 0, outputWidth.toDouble(), outputHeight.toDouble()),
        Paint(),
      );
      final capturedCroppedImage = await recorder.endRecording().toImage(
        outputWidth,
        outputHeight,
      );
      croppedImage = capturedCroppedImage;
      final pngData = await capturedCroppedImage.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (pngData == null) throw StateError('Не удалось закодировать скриншот.');
      final screenshotBytes = pngData.buffer.asUint8List();

      final widgets = _collectIntersectingWidgets(selectedGlobalRect);
      final counts = await _diagnostics.getStatusCounts();
      final journals = await _diagnostics.getPendingRemoteOperationJournals();
      final issues = await _diagnostics.getSyncIssues(limit: 100);
      final route = ModalRoute.of(context);
      final report = <String, dynamic>{
        'format': 'confectioner_diagnostic_v1',
        'created_at_utc': DateTime.now().toUtc().toIso8601String(),
        'app': {
          'name': 'Confectioner',
          'version': _diagnosticAppVersion,
          'git_commit': _diagnosticCommit,
          'platform': defaultTargetPlatform.name,
          'screen_route_type': route?.runtimeType.toString(),
          'screen_route_name': route?.settings.name,
        },
        'selection': {
          'left': _round(selectedGlobalRect.left),
          'top': _round(selectedGlobalRect.top),
          'width': _round(selectedGlobalRect.width),
          'height': _round(selectedGlobalRect.height),
          'device_pixel_ratio': pixelRatio,
          'screenshot_width_px': capturedCroppedImage.width,
          'screenshot_height_px': capturedCroppedImage.height,
        },
        'ui_tree': widgets,
        'application_state': {
          'pending_sync_items': counts['pending_sync'] ?? 0,
          'pending_reports': counts['pending_reports'] ?? 0,
          'remote_operation_journals': journals.length,
          'sync_issues': issues.length,
          'sync_issue_status_counts': _countBy(issues, 'sync_status'),
          'sync_issue_type_counts': _countBy(issues, 'item_type'),
        },
        'privacy': {
          'credentials_included': false,
          'raw_database_included': false,
          'raw_logs_included': false,
          'widget_state_values_included': false,
          'screenshot_scope': 'user_selected_region',
        },
        'limitations': [
          'Source file and line mapping is not yet available in this prototype.',
          'Runtime state values and raw logs are intentionally excluded.',
          'Git commit is available only when APP_GIT_COMMIT is embedded at build time.',
        ],
      };

      final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
      final jsonBytes = Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(report)),
      );
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              jsonBytes,
              name: 'confectioner_diagnostic_$stamp.json',
              mimeType: 'application/json',
            ),
            XFile.fromData(
              screenshotBytes,
              name: 'confectioner_diagnostic_$stamp.png',
              mimeType: 'image/png',
            ),
          ],
          subject: 'Диагностика Confectioner',
          text: 'Диагностический пакет выбранной области экрана. '
              'JSON содержит технический контекст, PNG — только выделенную область.',
        ),
      );
    } catch (error) {
      _showMessage('Не удалось создать диагностический пакет: $error');
    } finally {
      fullImage?.dispose();
      croppedImage?.dispose();
      if (mounted) setState(() => _capturing = false);
    }
  }

  List<Map<String, dynamic>> _collectIntersectingWidgets(Rect selected) {
    final rootContext = _captureKey.currentContext;
    if (rootContext == null) return const [];
    final found = <Map<String, dynamic>>[];

    void visit(Element element, int depth) {
      if (found.length >= 80) return;
      final renderObject = element.findRenderObject();
      if (renderObject is RenderBox && renderObject.attached && renderObject.hasSize) {
        final topLeft = renderObject.localToGlobal(Offset.zero);
        final bottomRight = renderObject.localToGlobal(
          renderObject.size.bottomRight(Offset.zero),
        );
        final bounds = Rect.fromPoints(topLeft, bottomRight);
        if (bounds.overlaps(selected)) {
          final widget = element.widget;
          found.add({
            'widget_type': widget.runtimeType.toString(),
            'depth': depth,
            'bounds': {
              'left': _round(bounds.left),
              'top': _round(bounds.top),
              'width': _round(bounds.width),
              'height': _round(bounds.height),
            },
            'key_type': widget.key?.runtimeType.toString(),
          });
        }
      }
      if (found.length >= 80) return;
      element.visitChildElements((child) => visit(child, depth + 1));
    }

    rootContext.visitChildElements((child) => visit(child, 0));
    return found;
  }

  Map<String, int> _countBy(
    List<Map<String, dynamic>> rows,
    String field,
  ) {
    final result = <String, int>{};
    for (final row in rows) {
      final key = row[field]?.toString() ?? 'unknown';
      result[key] = (result[key] ?? 0) + 1;
    }
    return result;
  }

  double _round(double value) => (value * 10).roundToDouble() / 10;

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(key: _captureKey, child: widget.child),
        if (_selecting)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: _onPanStart,
                onPanUpdate: _onPanUpdate,
                onPanEnd: _onPanEnd,
                child: CustomPaint(
                  painter: _DiagnosticSelectionPainter(_selection),
                  child: SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Material(
                          color: Theme.of(context).colorScheme.inverseSurface,
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            child: Text(
                              'Обведи пальцем проблемную область экрана',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.onInverseSurface,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (!_selecting && !_capturing)
            Positioned(
              right: 12,
              bottom: 12,
              child: SafeArea(
                child: FloatingActionButton.small(
                  heroTag: 'confectioner_diagnostic_mode',
                  tooltip: 'Режим диагностики',
                  onPressed: _startSelection,
                  child: const Icon(Icons.bug_report_outlined),
                ),
              ),
            ),
          if (_capturing)
            const Positioned.fill(
              child: ColoredBox(
                color: Color(0x33000000),
                child: Center(child: CircularProgressIndicator()),
              ),
            ),
      ],
    );
  }
}

class _DiagnosticSelectionPainter extends CustomPainter {
  const _DiagnosticSelectionPainter(this.selection);

  final Rect? selection;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = selection;
    final dim = Paint()..color = const Color(0x55000000);
    if (rect == null) {
      canvas.drawRect(Offset.zero & size, dim);
      return;
    }
    final outsideSelection = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(rect);
    canvas.drawPath(outsideSelection, dim);
    final border = Paint()
      ..color = const Color(0xFF42A5F5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(rect, border);
  }

  @override
  bool shouldRepaint(covariant _DiagnosticSelectionPainter oldDelegate) =>
      oldDelegate.selection != selection;
}
