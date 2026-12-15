import 'package:flutter/material.dart';
import 'src/app.dart';
import 'src/state/app_state.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final AppState state = AppState();
  runApp(ForgeAIApp(state: state));
}
