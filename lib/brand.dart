import 'package:flutter/material.dart';

const ink = Color(0xff30273c),
    plum = Color(0xff5531ad),
    cream = Color(0xfffffaf2),
    peach = Color(0xffe6dffd);
const headline = TextStyle(
  fontFamily: 'Georgia',
  fontFamilyFallback: ['serif'],
  fontWeight: FontWeight.bold,
  color: ink,
  fontSize: 32,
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
