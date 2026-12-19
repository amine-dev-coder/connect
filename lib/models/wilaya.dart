class Wilaya {
  final int id;
  final String nameLatin;
  final String nameArabic;

  Wilaya({
    required this.id,
    required this.nameLatin,
    required this.nameArabic,
  });

  factory Wilaya.fromJson(Map<String, dynamic> json) {
    return Wilaya(
      id: int.tryParse(json['wilaya_id'].toString()) ?? 0,
      nameLatin: json['wilaya_name_latin']?.toString() ?? '',
      nameArabic: json['wilaya_name_arabic']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'wilaya_id': id,
      'wilaya_name_latin': nameLatin,
      'wilaya_name_arabic': nameArabic,
    };
  }
}
