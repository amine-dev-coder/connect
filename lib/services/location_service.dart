import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;
import '../models/wilaya.dart';
import '../models/commune.dart';

class LocationService {
  static final LocationService _instance = LocationService._internal();

  factory LocationService() {
    return _instance;
  }

  LocationService._internal();

  List<Wilaya> _wilayas = [];
  List<Commune> _communes = [];
  bool _isInitialized = false;

  Future<void> initializeCache() async {
    if (_isInitialized) return;

    final String jsonString = await rootBundle.loadString('assets/algeria_cities.json');
    final Map<String, dynamic> jsonData = json.decode(jsonString);

    final List<dynamic> wilayasJson = jsonData['wilayas'];
    _wilayas = wilayasJson.map((json) => Wilaya.fromJson(json)).toList();

    final List<dynamic> communesJson = jsonData['communes'];
    _communes = communesJson.map((json) => Commune.fromJson(json)).toList();

    _isInitialized = true;
  }

  Future<List<Wilaya>> getWilayas() async {
    await initializeCache();
    return _wilayas;
  }

  Future<List<Commune>> getCommunes(int wilayaId) async {
    await initializeCache();
    return _communes.where((c) => c.wilayaId == wilayaId).toList();
  }
}
