import 'dart:io';

class GlobalHttpOverrides extends HttpOverrides {
  final int timeoutSeconds;

  GlobalHttpOverrides({this.timeoutSeconds = 15});

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..connectionTimeout = Duration(seconds: timeoutSeconds);
  }
}
