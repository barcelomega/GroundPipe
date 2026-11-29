import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppPalette {
  orange('Orange', Color(0xFFFDA238)),
  purple('Purple', Colors.deepPurple),
  blue('Blue', Colors.blue),
  teal('Teal', Colors.teal),
  green('Green', Colors.green),
  pink('Pink', Colors.pink);

  const AppPalette(this.label, this.seed);

  static const defaultPalette = orange;

  final String label;
  final Color seed;

  ColorScheme colorSchemeFor(Brightness brightness, {bool amoled = false}) {
    final darkOrange = this == orange && brightness == Brightness.dark;
    const whiteText = Color(0xFFF5F5F5);
    final colors = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      primary: darkOrange ? seed : null,
      surface: darkOrange ? const Color(0xFF100D0D) : null,
      onSurface: darkOrange ? whiteText : null,
      onSurfaceVariant: darkOrange ? const Color(0xFFCDCDCD) : null,
      onPrimaryContainer: darkOrange ? whiteText : null,
    );
    if (brightness != Brightness.dark) return colors;
    if (amoled) return colors.copyWith(surface: Colors.black);
    if (darkOrange) return colors;
    return colors.copyWith(
      surface: Color.alphaBlend(const Color(0x40000000), colors.surface),
    );
  }
}

class AppThemeController extends ChangeNotifier {
  AppThemeController(this._preferences) {
    reloadSettings();
  }

  static const _paletteKey = 'theme_palette';
  static const _amoledKey = 'theme_amoled';
  final SharedPreferences _preferences;
  AppPalette _palette = AppPalette.defaultPalette;
  bool _amoled = false;

  AppPalette get palette => _palette;
  bool get amoled => _amoled;

  void reloadSettings() {
    final name = _preferences.get(_paletteKey);
    final palette = AppPalette.values.firstWhere(
      (palette) => palette.name == name,
      orElse: () => AppPalette.defaultPalette,
    );
    final amoled = _preferences.get(_amoledKey) == true;
    if (palette == _palette && amoled == _amoled) return;
    _palette = palette;
    _amoled = amoled;
    notifyListeners();
  }

  Future<void> setPalette(AppPalette palette) async {
    if (!await _preferences.setString(_paletteKey, palette.name)) {
      throw StateError('Could not save color theme');
    }
    reloadSettings();
  }

  Future<void> setAmoled(bool enabled) async {
    if (!await _preferences.setBool(_amoledKey, enabled)) {
      throw StateError('Could not save AMOLED mode');
    }
    reloadSettings();
  }
}

/// All screens, including the player and modal routes, inherit this scheme.
ThemeData buildAppTheme(
  Brightness brightness, {
  AppPalette palette = AppPalette.defaultPalette,
  bool amoled = false,
}) {
  final colorScheme = palette.colorSchemeFor(brightness, amoled: amoled);
  return ThemeData(
    useMaterial3: true,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: colorScheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: colorScheme.surface,
      scrolledUnderElevation: 0,
    ),
    navigationBarTheme: amoled && brightness == Brightness.dark
        ? const NavigationBarThemeData(
            backgroundColor: Colors.black,
            surfaceTintColor: Colors.transparent,
          )
        : null,
  );
}
