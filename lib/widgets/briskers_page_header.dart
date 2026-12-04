import 'package:flutter/material.dart';

class BriskersLogo extends StatelessWidget {
  const BriskersLogo({
    super.key,
    this.height = 44,
    this.maxWidth = 148,
  });

  final double height;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      width: maxWidth,
      child: Image.asset(
        'assets/briskers_header_logo.png',
        fit: BoxFit.contain,
        alignment: Alignment.centerLeft,
        filterQuality: FilterQuality.high,
      ),
    );
  }
}

class BriskersPageTitle extends StatelessWidget {
  const BriskersPageTitle({
    super.key,
    required this.title,
    this.color,
    this.logoHeight = 44,
    this.logoWidth = 148,
  });

  final String title;
  final Color? color;
  final double logoHeight;
  final double logoWidth;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        BriskersLogo(
          height: logoHeight,
          maxWidth: logoWidth,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              title,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: color,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
