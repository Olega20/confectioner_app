import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'production_workplace_repository.dart';

typedef ProductionReportUriLauncher = Future<bool> Function(Uri uri);
typedef ProductionReportShare = Future<void> Function(String message);

class ProductionReportReference {
  const ProductionReportReference({
    required this.reportId,
    required this.recordId,
  });

  final int reportId;
  final int recordId;
}

/// Persists report handoffs and launches the configured external channel.
/// It deliberately records handoff_requested, not confirmed_sent: the app
/// cannot know whether the user pressed Send in the target application.
class ProductionReportHandoffService {
  ProductionReportHandoffService({
    ProductionWorkplaceRepository? repository,
    ProductionReportUriLauncher? launchExternal,
    ProductionReportShare? shareMessage,
  })  : _repository = repository ?? ProductionWorkplaceRepository(),
        _launchExternal = launchExternal ?? _launchUri,
        _shareMessage = shareMessage ?? _share;

  final ProductionWorkplaceRepository _repository;
  final ProductionReportUriLauncher _launchExternal;
  final ProductionReportShare _shareMessage;

  static Future<bool> _launchUri(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  static Future<void> _share(String message) async {
    await SharePlus.instance.share(ShareParams(text: message));
  }

  Future<List<ProductionReportReference>> handoff({
    required List<int> recordIds,
    required String message,
  }) async {
    if (recordIds.isEmpty) return const [];
    final settings = await _repository.loadSettings(const [
      'production_workplace_report_phone',
      'production_workplace_report_channel',
    ]);
    final phone =
        (settings['production_workplace_report_phone'] ?? '').trim();
    final channel =
        (settings['production_workplace_report_channel'] ?? 'share').trim();

    final references = <ProductionReportReference>[];
    for (final recordId in recordIds) {
      final reportId = await _repository.saveReport(
        recordId: recordId,
        channel: channel,
        recipient: phone,
        messageText: message,
      );
      references.add(ProductionReportReference(
        reportId: reportId,
        recordId: recordId,
      ));
    }

    var opened = false;
    try {
      if (channel == 'sms' && phone.isNotEmpty) {
        opened = await _launchExternal(Uri(
          scheme: 'sms',
          path: phone,
          queryParameters: {'body': message},
        ));
      } else if (channel == 'telegram' && phone.isNotEmpty) {
        final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
        opened = await _launchExternal(Uri.parse(
          'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
          '&text=${Uri.encodeQueryComponent(message)}',
        ));
        if (!opened) {
          opened = await _launchExternal(
            Uri.https('t.me', '/share/url', {'text': message}),
          );
        }
      }
    } catch (_) {
      opened = false;
    }

    if (!opened) await _shareMessage(message);

    for (final reference in references) {
      await _repository.updateReportStatus(
        reportId: reference.reportId,
        recordId: reference.recordId,
        status: 'handoff_requested',
        handedOff: true,
      );
    }
    return references;
  }

  Future<void> markConfirmedSent(
    Iterable<ProductionReportReference> references,
  ) async {
    for (final reference in references) {
      await _repository.updateReportStatus(
        reportId: reference.reportId,
        recordId: reference.recordId,
        status: 'confirmed_sent',
        confirmedSent: true,
      );
    }
  }
}
