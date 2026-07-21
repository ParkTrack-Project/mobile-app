import '../localization/app_localizations.dart';

class ApiException implements Exception {
  final int? statusCode;
  final String message;

  const ApiException(this.message, {this.statusCode});

  factory ApiException.fromStatusCode(int code) {
    return switch (code) {
      401 => ApiException('Unauthorized', statusCode: 401),
      403 => ApiException('Forbidden', statusCode: 403),
      404 => ApiException('Not Found', statusCode: 404),
      409 => ApiException('Conflict', statusCode: 409),
      422 => ApiException('Invalid Data', statusCode: 422),
      500 => ApiException('Server Error', statusCode: 500),
      503 => ApiException('Service Unavailable', statusCode: 503),
      _ => ApiException('Request Error ($code)', statusCode: code),
    };
  }

  factory ApiException.fromDioException(Object e) {
    if (e is! Exception) return ApiException(e.toString());
    
    // Check if it's a network/connectivity error
    final errorStr = e.toString().toLowerCase();
    if (errorStr.contains('socketexception') || 
        errorStr.contains('handshakeexception') ||
        errorStr.contains('connection failed')) {
      return const ApiException('Network Failure', statusCode: -1);
    }

    if (errorStr.contains('timeout')) {
      return const ApiException('Timeout', statusCode: -2);
    }

    return ApiException(e.toString());
  }

  String getLocalizedMessage(AppStrings s) {
    return switch (statusCode) {
      401 => s.unauthorized,
      403 => s.forbidden,
      404 => s.notFound,
      409 => s.emailAlreadyExists,
      422 => s.invalidData,
      500 => s.serverError,
      503 => s.serverError, // Temporary unavailability is also server error for user
      -1 => s.requestError, // Network failure
      -2 => s.searchTimeout, // Timeout
      _ => '${s.requestError}${statusCode != null ? ' ($statusCode)' : ''}',
    };
  }

  @override
  String toString() => 'ApiException($statusCode): $message';
}
