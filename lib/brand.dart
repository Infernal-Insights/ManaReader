import 'package:flutter/material.dart';

const manaServerName = 'Mana Server';

const night = Color(0xff04192f);
const ocean = Color(0xff163955);
const ink = Color(0xff0c263c);
const muted = Color(0xff3c5263);
const mint = Color(0xff79f1d4);
const teal = Color(0xff006d62);
const ice = Color(0xffe9f6f5);
const rule = Color(0xffcfdfdf);
const canvas = Color(0xfff6fafb);
const paper = Colors.white;

const actionStyle = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
  padding: WidgetStatePropertyAll(
    EdgeInsets.symmetric(horizontal: 20, vertical: 10),
  ),
  textStyle: WidgetStatePropertyAll(
    TextStyle(fontFamily: 'DM Sans', fontWeight: FontWeight.w700, fontSize: 14),
  ),
  visualDensity: VisualDensity.standard,
);

const mintAction = ButtonStyle(
  backgroundColor: WidgetStatePropertyAll(mint),
  foregroundColor: WidgetStatePropertyAll(night),
);

const headline = TextStyle(
  fontFamily: 'Fraunces',
  fontFamilyFallback: ['serif'],
  fontWeight: FontWeight.w600,
  letterSpacing: -.6,
  color: ink,
  fontSize: 32,
);

final readerTheme = ThemeData(
  fontFamily: 'DM Sans',
  colorScheme: ColorScheme.fromSeed(
    seedColor: teal,
    primary: teal,
    onPrimary: paper,
    primaryContainer: mint,
    onPrimaryContainer: night,
    secondary: ocean,
    onSecondary: paper,
    secondaryContainer: ice,
    onSecondaryContainer: teal,
    surface: paper,
    onSurface: ink,
    onSurfaceVariant: muted,
    surfaceContainerLowest: paper,
    surfaceContainerLow: canvas,
    surfaceContainer: canvas,
    surfaceContainerHigh: ice,
    surfaceContainerHighest: rule,
    outline: const Color(0xff738996),
    outlineVariant: rule,
    inverseSurface: night,
    onInverseSurface: paper,
    inversePrimary: mint,
    surfaceTint: Colors.transparent,
  ),
  scaffoldBackgroundColor: canvas,
  appBarTheme: AppBarTheme(
    backgroundColor: night,
    foregroundColor: paper,
    surfaceTintColor: Colors.transparent,
    titleTextStyle: headline.copyWith(fontSize: 22, color: paper),
    centerTitle: false,
  ),
  dialogTheme: DialogThemeData(
    titleTextStyle: headline.copyWith(fontSize: 23),
    backgroundColor: paper,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
  ),
  dividerColor: rule,
  dividerTheme: const DividerThemeData(color: rule),
  filledButtonTheme: const FilledButtonThemeData(style: actionStyle),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: actionStyle.copyWith(
      side: const WidgetStatePropertyAll(BorderSide(color: Color(0xffa2babc))),
    ),
  ),
  inputDecorationTheme: const InputDecorationTheme(
    filled: true,
    fillColor: paper,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(13)),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(13)),
      borderSide: BorderSide(color: Color(0xffa2babc)),
    ),
  ),
  chipTheme: const ChipThemeData(
    shape: StadiumBorder(),
    selectedColor: ice,
    side: BorderSide(color: rule),
    checkmarkColor: teal,
  ),
  segmentedButtonTheme: SegmentedButtonThemeData(
    style: SegmentedButton.styleFrom(
      selectedBackgroundColor: night,
      selectedForegroundColor: paper,
      foregroundColor: muted,
      backgroundColor: paper,
      side: const BorderSide(color: rule),
    ),
  ),
  popupMenuTheme: PopupMenuThemeData(
    color: paper,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
  ),
);

AppBar shelfAppBar(String title) => AppBar(
  title: Row(
    children: [
      const BrandMark('manaserver', 30),
      const SizedBox(width: 10),
      Flexible(child: Text(title)),
    ],
  ),
);

class BrandMark extends StatelessWidget {
  const BrandMark(this.asset, this.size, {super.key});
  final String asset;
  final double size;
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * .22),
        image: DecorationImage(image: AssetImage('assets/$asset.png')),
      ),
    ),
  );
}
