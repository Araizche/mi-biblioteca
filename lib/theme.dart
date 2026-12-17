import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

// Celular o tableta (Android y iPhone)
bool get isMobile => Platform.isAndroid || Platform.isIOS;

// Paleta "Algodón de azúcar" (estilo Mi Librería)
const kBg = Color(0xFFFFF9FB);        // fondo general (casi blanco con un toque rosa)
const kText = Color(0xFF4A3442);      // texto
const kText2 = Color(0xFF7A5F6F);     // texto secundario e íconos
const kMute = Color(0xFF86697A);      // texto tenue (autor, conteos)
const kAccent = Color(0xFFA2466F);    // botones y lo seleccionado
const kPink = Color(0xFFF4B6CC);      // rosa
const kPinkLight = Color(0xFFFBE3EC); // rosa claro
const kLine = Color(0xFFF3DCE6);      // líneas

// Pasteles para portadas sin imagen: rosa, lavanda, celeste, durazno, menta y mantequilla
const kCoverPastels = [Color(0xFFF4B6CC), Color(0xFFCDBDF2), Color(0xFFB7DDF0), Color(0xFFF9CDB4), Color(0xFFBFE6D3), Color(0xFFF6E3A6)];

Color coverPastel(String s) => kCoverPastels[s.codeUnits.fold<int>(0, (a, c) => (a * 31 + c) & 0x7fffffff) % kCoverPastels.length];

// Títulos: Literata seminegrita. Menús y botones: Nunito.
TextStyle serif(double size, {Color color = kText, FontWeight weight = FontWeight.w600, double? height, double? spacing}) =>
    GoogleFonts.literata(fontSize: size, color: color, fontWeight: weight, height: height, letterSpacing: spacing);
TextStyle sans(double size, {Color color = kText, FontWeight weight = FontWeight.w500, double? height, double? spacing}) =>
    GoogleFonts.nunito(fontSize: size, color: color, fontWeight: weight, height: height, letterSpacing: spacing);

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: kAccent, brightness: Brightness.light).copyWith(
    primary: kPink,              // botones, interruptores y barras en rosa pastel
    onPrimary: kAccent,          // texto e íconos sobre lo rosa
    primaryContainer: kPinkLight,
    onPrimaryContainer: kAccent,
    secondary: kPink,
    secondaryContainer: kPinkLight,
    onSecondaryContainer: kAccent,
    surface: Colors.white,
    onSurface: kText,
    outline: kLine,
  );
  final base = GoogleFonts.nunitoTextTheme().apply(bodyColor: kText, displayColor: kText);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: kBg,
    textTheme: base,
    iconTheme: const IconThemeData(color: kText2),
    dividerColor: kLine,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      iconTheme: const IconThemeData(color: kText2),
      titleTextStyle: serif(24),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
      TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
      TargetPlatform.iOS: FadeUpwardsPageTransitionsBuilder(),
      TargetPlatform.macOS: FadeUpwardsPageTransitionsBuilder(),
      TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
    }),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    ),
    popupMenuTheme: PopupMenuThemeData(color: Colors.white, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
    snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, backgroundColor: kText, contentTextStyle: sans(13, color: Colors.white), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
    // Botón principal relleno en el color de acento; el secundario, solo con texto
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(backgroundColor: kPink, foregroundColor: kAccent, shape: const StadiumBorder(), textStyle: sans(14, weight: FontWeight.w700))),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: kAccent, textStyle: sans(14, weight: FontWeight.w700))),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(foregroundColor: kAccent, side: const BorderSide(color: kLine), shape: const StadiumBorder(), textStyle: sans(14, weight: FontWeight.w700))),
    inputDecorationTheme: const InputDecorationTheme(
      focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: kAccent, width: 1.6)),
      enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: kLine)),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: kPink, linearTrackColor: kPinkLight),
    sliderTheme: const SliderThemeData(activeTrackColor: kPink, thumbColor: Color(0xFFE79BB8), inactiveTrackColor: kPinkLight),
    chipTheme: ChipThemeData(selectedColor: kPinkLight, backgroundColor: Colors.white, side: const BorderSide(color: kLine), labelStyle: sans(13, color: kText)),
    listTileTheme: ListTileThemeData(iconColor: kText2, textColor: kText, titleTextStyle: sans(15, color: kText)),
  );
}
