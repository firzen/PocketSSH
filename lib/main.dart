import 'package:flutter/material.dart';
import 'presentation/workspace.dart';

void main() => runApp(const PocketSSH());

class PocketSSH extends StatelessWidget {
  const PocketSSH({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'PocketSSH',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff7588f5), brightness: Brightness.dark),
      scaffoldBackgroundColor: const Color(0xff20232b),
      useMaterial3: true,
      inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder(), isDense: true),
    ),
    home: const Workspace(),
  );
}
