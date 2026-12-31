import 'dart:convert';

/// A Cloudflare Access service token: what lets the app through the Access
/// login in front of a server. Both halves live in secure storage only.
///
/// https://developers.cloudflare.com/cloudflare-one/access-controls/service-credentials/service-tokens/
class AccessServiceToken {
  const AccessServiceToken({
    required this.clientId,
    required this.clientSecret,
  });

  static const String idHeader = 'CF-Access-Client-Id';
  static const String secretHeader = 'CF-Access-Client-Secret';

  final String clientId;
  final String clientSecret;

  Map<String, String> get headers => {
        idHeader: clientId,
        secretHeader: clientSecret,
      };

  /// Cloudflare's dashboard copies the value with its header name in front
  /// ("CF-Access-Client-Id: 1234.access"); keep only the value.
  static String clean(String input) {
    var value = input.trim();
    for (final header in const [idHeader, secretHeader]) {
      if (value.toLowerCase().startsWith('${header.toLowerCase()}:')) {
        value = value.substring(header.length + 1).trim();
      }
    }
    return value;
  }

  /// Printable ASCII without spaces. Anything else can't be sent as a header,
  /// and dart:io would quote the value in its error message.
  static bool isUsable(String value) =>
      RegExp(r'^[\x21-\x7e]+$').hasMatch(value);

  String encode() => jsonEncode({'id': clientId, 'secret': clientSecret});

  static AccessServiceToken? decode(String? stored) {
    if (stored == null || stored.isEmpty) return null;
    try {
      final json = jsonDecode(stored);
      if (json is! Map) return null;
      final id = json['id'];
      final secret = json['secret'];
      if (id is! String || secret is! String) return null;
      if (!isUsable(id) || !isUsable(secret)) return null;
      return AccessServiceToken(clientId: id, clientSecret: secret);
    } catch (_) {
      return null;
    }
  }

  @override
  String toString() => 'AccessServiceToken(***)';
}
