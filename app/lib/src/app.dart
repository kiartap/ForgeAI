import 'package:material_ui/material_ui.dart';
import 'state/app_state.dart';
import 'theme.dart';
import 'views/main_screen.dart';

class ForgeAIApp extends StatelessWidget {
  final AppState state;
  const ForgeAIApp({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ForgeAI',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: MainScreen(state: state),
    );
  }
}
