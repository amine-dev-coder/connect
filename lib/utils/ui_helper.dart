import 'package:flutter/material.dart';

class AppInsets {
  static const double xs = 4.0;
  static const double s = 8.0;
  static const double m = 16.0;
  static const double l = 24.0;
  static const double xl = 32.0;

  static const EdgeInsets screenPadding = EdgeInsets.all(m);
  static const EdgeInsets cardPadding = EdgeInsets.all(m);
}

class AppSpacing {
  static const SizedBox verticalXS = SizedBox(height: AppInsets.xs);
  static const SizedBox verticalS = SizedBox(height: AppInsets.s);
  static const SizedBox verticalM = SizedBox(height: AppInsets.m);
  static const SizedBox verticalL = SizedBox(height: AppInsets.l);

  static const SizedBox horizontalXS = SizedBox(width: AppInsets.xs);
  static const SizedBox horizontalS = SizedBox(width: AppInsets.s);
  static const SizedBox horizontalM = SizedBox(width: AppInsets.m);
  static const SizedBox horizontalL = SizedBox(width: AppInsets.l);
}

class UIHelper {
  static Widget buildPriceRow(
    String label,
    String value, {
    bool isBold = false,
    Color? color,
    double fontSize = 16,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
              color: Colors.grey[700],
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: fontSize + 2,
            fontWeight: FontWeight.w900,
            color: color ?? Colors.black,
          ),
        ),
      ],
    );
  }

  static Widget buildInfoRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppInsets.s),
      child: Row(
        children: [
          Icon(icon, size: 20, color: Colors.blue[700]),
          AppSpacing.horizontalM,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                ),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
