import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../features/production_workplace/production_workplace_diagnostics_repository.dart';

const _diagnosticAppVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '1.1.2+5',
);
const _diagnosticCommit = String.fromEnvironment(
  'APP_GIT_COMMIT',
  defaultValue: 'not_embedded',
);

/// Collects a privacy-conscious diagnostic report for a user-selected region
/// and copies the report as plain text to the system clipboard.
class DiagnosticModeOverlay extends StatefulWidget {
  const DiagnosticModeOverlay({
    super.key,
    required this.child,
    this.diagnosticsRepository,
  });

  final Widget child;
  final ProductionWorkplaceDiagnosticsRepository? diagnosticsRepository;

  @override
  State<DiagnosticModeOverlay> createState() => _DiagnosticModeOverlayState();
}

class _DiagnosticModeOverlayState extends State<DiagnosticModeOverlay> {
  late final ProductionWorkplaceDiagnosticsRepository _diagnostics =
      widget.diagnosticsRepository ??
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
    await _copyDiagnosticPackage(globalRect);
  }

  Future<void> _copyDiagnosticPackage(Rect selectedGlobalRect) async {
    try {
      final widgets = _collectIntersectingWidgets(selectedGlobalRect);
      final counts = await _diagnostics.getStatusCounts();
      final journals = await _diagnostics.getPendingRemoteOperationJournals();
      final issues = await _diagnostics.getSyncIssues(limit: 100);
      if (!mounted) return;

      final now = DateTime.now().toUtc();
      final route = ModalRoute.of(context);
      final reportId = _createReportId(now);
      final report = <String, dynamic>{
        'format': 'confectioner_diagnostic_v2',
        'diagnostic_id': reportId,
        'created_at_utc': now.toIso8601String(),
        'app': {
          'name': 'Confectioner',
          'version': _diagnosticAppVersion,
          'git_commit': _diagnosticCommit,
          'platform': defaultTargetPlatform.name,
          'screen_route_type': route?.runtimeType.toString(),
          'screen_route_name': route?.settings.name,
        },
        'selection': {
          'left_logical_px': _round(selectedGlobalRect.left),
          'top_logical_px': _round(selectedGlobalRect.top),
          'width_logical_px': _round(selectedGlobalRect.width),
          'height_logical_px': _round(selectedGlobalRect.height),
          'device_pixel_ratio': MediaQuery.devicePixelRatioOf(context),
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
          'screenshot_included': false,
          'clipboard_payload': 'plain_text_json',
        },
        'limitations': [
          'Source file and line mapping is not yet available.',
          'Runtime state values and raw logs are intentionally excluded.',
          'Git commit is available only when APP_GIT_COMMIT is embedded at build time.',
          'No screenshot or image data is included in this text-only report.',
        ],
      };

      final text = const JsonEncoder.withIndent('  ').convert(report);
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      _showMessage('Диагностика скопирована. Отправь текст из буфера обмена.');
    } catch (error) {
      _showMessage('Не удалось скопировать диагностику: $error');
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  String _createReportId(DateTime timestamp) {
    final randomPart = math.Random.secure().nextInt(0x1000000);
    return 'diag-${timestamp.microsecondsSinceEpoch}-${randomPart.toRadixString(16).padLeft(6, '0')}';
  }

  List<Map<String, dynamic>> _collectIntersectingWidgets(Rect selected) {
    final found = <Map<String, dynamic>>[];

    void visit(Element element, int depth) {
      if (found.length >= 80) return;
      final renderObject = element.findRenderObject();
      if (renderObject is RenderBox &&
          renderObject.attached &&
          renderObject.hasSize) {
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

    visit(context as Element, 0);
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
    return Overlay(
      initialEntries: [
        OverlayEntry(
          builder: (context) => Stack(
            fit: StackFit.expand,
            children: [
        widget.child,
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
