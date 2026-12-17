part of 'moysklad_api_client.dart';

mixin MoySkladApiClientAccessMixin {
  MoySkladApiClient get _apiClient => this as MoySkladApiClient;

  Future<Map<String, dynamic>> _request(
    String path, {
    String method = 'GET',
    dynamic requestBody,
  }) => _apiClient._request(path, method: method, requestBody: requestBody);

  Future<List<Map<String, dynamic>>> _getRows(
    String path, {
    int pageSize = 100,
  }) => _apiClient._getRows(path, pageSize: pageSize);

  Future<Map<String, dynamic>> _requireDefaultOrganizationMeta() =>
      _apiClient._requireDefaultOrganizationMeta();
}
