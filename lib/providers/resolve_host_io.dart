import 'dart:io';

/// Look up an IPv4 address of [host] without blocking.
Future<String?> resolveHost(String host) async {
  try {
    final addresses = await InternetAddress.lookup(
      host,
      type: InternetAddressType.IPv4,
    );
    return addresses.firstOrNull?.address;
  } on SocketException {
    return null;
  }
}
