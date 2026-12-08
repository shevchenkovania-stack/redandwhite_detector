import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'src/app/home_page.dart';

void main() {
  // SharedPreferences и sqflite нужны до создания сессии.
  WidgetsFlutterBinding.ensureInitialized();
  // Шаг 1: жёстко ландшафт, верх устройства влево (landscapeLeft). Причина —
  // ROI хранятся в координатах превью и пока не проецируются заново при
  // повороте (это шаг 2): повёрнул телефон — картинка повёрнулась под рамками,
  // а рамки остались на прежнем месте экрана и перестали покрывать лампы.
  // С одной зафиксированной ориентацией соответствие превью <-> кадра
  // (`previewToFrameTurns`) стабильно на всю сессию, и физический переворот
  // телефона ничего не ломает: экран просто оказывается вверх ногами, пока
  // оператор не вернёт устройство. `landscapeLeft` — верх устройства смотрит
  // влево (кнопка питания сверху экрана); именно в этой позе проверены
  // стенды 08.12: Mi A2 Lite (deviceTurns=1, sensorTurns=1) и Pixel 8 Pro
  // дают turns=0, extra=0. (В Flutter 3.41.4 нужен enum
  // `DeviceOrientation` из `flutter/services.dart`; прежнего
  // `SystemUiOrientation` в API больше нет.)
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
  ]);
  runApp(const LampDetectionApp());
}

class LampDetectionApp extends StatelessWidget {
  const LampDetectionApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'lamp_detection demo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: Colors.blueGrey,
        brightness: Brightness.dark,
      ),
      home: const HomePage(),
    );
  }
}
