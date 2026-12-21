/// Accepts a raw access token or an Authorization header copied from an API
/// example, and returns only the token value for the request header.
String normalizePaddleOcrToken(String value) {
  final trimmed = value.trim();
  final prefix = RegExp(
    r'^(?:authorization\s*:\s*)?bearer\s+',
    caseSensitive: false,
  ).firstMatch(trimmed);
  return (prefix == null ? trimmed : trimmed.substring(prefix.end)).trim();
}
