class Commune {
  final int id;
  final String nameLatin;
  final String nameArabic;
  final int wilayaId;

  Commune({
    required this.id,
    required this.nameLatin,
    required this.nameArabic,
    required this.wilayaId,
  });

  factory Commune.fromJson(Map<String, dynamic> json) {
    return Commune(
      id: int.tryParse(json['commune_id'].toString()) ?? 0,
      nameLatin: json['commune_name_latin']?.toString() ?? '',
      nameArabic: json['commune_name_arabic']?.toString() ?? '',
      wilayaId: int.tryParse(json['wilaya_id'].toString()) ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'commune_id': id,
      'commune_name_latin': nameLatin,
      'commune_name_arabic': nameArabic,
      'wilaya_id': wilayaId,
    };
  }
}
