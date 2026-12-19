import 'package:intl/intl.dart';

String formatCurrency(num amount) {
  final format = NumberFormat.currency(
    locale: 'fr_FR',
    symbol: 'DA',
    decimalDigits: 2,
  );
  // Ensure the decimal separator is a comma and thousands separator is a space
  return format.format(amount).replaceAll('\u00A0', ' ');
}

String formatWhatsAppUrl(String phone) {
  // Clean phone number (remove spaces, etc.)
  var cleanPhone = phone.replaceAll(RegExp(r'\D'), '');

  // If it starts with 0 and is 10 digits, it's an Algerian local number, prepend 213
  if (cleanPhone.startsWith('0') && cleanPhone.length == 10) {
    cleanPhone = '213${cleanPhone.substring(1)}';
  } else if (cleanPhone.length == 9) {
    // If it's 9 digits, assume it's missing the leading 0 or 213, prepend 213
    cleanPhone = '213$cleanPhone';
  }

  return "https://wa.me/$cleanPhone";
}
