import 'package:supabase_flutter/supabase_flutter.dart';

Future<void> main() async {
  const url = 'https://rtztyxmxmmpwqqsiqxkc.supabase.co';
  const key = 'sb_publishable_TVtBva-tMB0oeUl2WDVR5g_KuKaUKZk';

  print('Initializing Supabase...');
  print('URL: $url');
  print('Key: $key');

  try {
    await Supabase.initialize(
      url: url,
      anonKey: key,
    );
    print('Supabase initialized.');

    print('Attempting to fetch categories...');
    final data =
        await Supabase.instance.client.from('categories').select().limit(1);

    print('Success! Data found:');
    print(data);
  } catch (e) {
    print('CONNECTION FAILED:');
    print(e);
  }
}
