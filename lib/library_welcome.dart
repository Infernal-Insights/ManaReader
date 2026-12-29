import 'package:flutter/material.dart';
import 'brand.dart';

class LibraryWelcome extends StatelessWidget {
  const LibraryWelcome({
    super.key,
    required this.addBooks,
    required this.addFolder,
    required this.transfer,
    required this.openShelf,
    required this.hasManaServer,
    this.paired = false,
  });

  final VoidCallback addBooks;
  final VoidCallback addFolder;
  final VoidCallback transfer;
  final VoidCallback openShelf;
  final bool hasManaServer, paired;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      final scaled = MediaQuery.textScalerOf(context).scale(16);
      final wide =
          size.maxWidth >= 760 &&
          size.maxWidth >= size.maxHeight &&
          scaled <= 21;
      final inset = (size.maxWidth * .055).clamp(20.0, 84.0);
      final shelf = _Shortcut(
        icon: const BrandMark('manaserver', 40),
        title: hasManaServer
            ? 'Open Mana Server'
            : 'Get Mana Server for Windows',
        description: hasManaServer
            ? 'Organize your library, connect services and send books to a tablet.'
            : 'Optional. Organize books on your PC and send them here.',
        onTap: openShelf,
      );
      final tools = [
        if (hasManaServer) shelf,
        _Shortcut(
          icon: paired
              ? const BrandMark('manaserver', 40)
              : const Icon(Icons.wifi_rounded),
          title: paired ? manaServerName : 'Receive over Wi-Fi',
          description: paired
              ? 'Browse shared books and download them to read offline.'
              : hasManaServer
              ? 'Get books from another device on your network.'
              : 'Connect to Mana Server or receive a one-time transfer.',
          onTap: transfer,
        ),
        if (!hasManaServer && !paired) shelf,
      ];
      return SingleChildScrollView(
        child: Column(
          children: [
            _WelcomeBanner(
              wide: wide,
              inset: inset,
              size: size.biggest,
              addBooks: addBooks,
              addFolder: addFolder,
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1480),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: wide ? 30 : 16,
                  vertical: wide ? 26 : 12,
                ),
                child: Column(
                  children: [
                    if (wide)
                      Row(
                        children: [
                          for (final tool in tools) Expanded(child: tool),
                        ],
                      )
                    else
                      for (final (index, tool) in tools.indexed) ...[
                        if (index > 0) const Divider(height: 1, indent: 68),
                        tool,
                      ],
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 16,
                      runSpacing: 6,
                      children: [
                        for (final format in const [
                          'PDF',
                          'EPUB',
                          'CBZ / ZIP',
                          'CBR',
                          'CB7',
                          'CBT',
                          'TXT',
                        ])
                          Text(
                            format,
                            style: const TextStyle(
                              color: muted,
                              fontWeight: FontWeight.w600,
                              fontSize: 12,
                              letterSpacing: .45,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _WelcomeBanner extends StatelessWidget {
  const _WelcomeBanner({
    required this.wide,
    required this.inset,
    required this.size,
    required this.addBooks,
    required this.addFolder,
  });

  final bool wide;
  final double inset;
  final Size size;
  final VoidCallback addBooks;
  final VoidCallback addFolder;

  @override
  Widget build(BuildContext context) {
    final titleSize = wide
        ? (size.width * .055).clamp(42.0, 76.0)
        : (size.width * .102).clamp(32.0, 52.0);
    final compactPadding = size.width < 350
        ? const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          )
        : null;
    final scene = Image.asset(
      'site/assets/night-reader.webp',
      fit: BoxFit.cover,
      alignment: wide ? const Alignment(.35, -.55) : const Alignment(.92, 0),
      excludeFromSemantics: true,
    );
    final intro = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: inset,
        vertical: wide ? 36 : 22,
      ),
      child: SizedBox(
        width: wide ? size.width * .44 : double.infinity,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: wide
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Text.rich(
              const TextSpan(
                text: 'Start your ',
                children: [
                  TextSpan(
                    text: 'library',
                    style: TextStyle(color: mint, fontStyle: FontStyle.italic),
                  ),
                ],
              ),
              textAlign: wide ? TextAlign.left : TextAlign.center,
              style: headline.copyWith(
                fontSize: titleSize,
                color: paper,
                height: 1.06,
                letterSpacing: -titleSize * .04,
              ),
            ),
            const SizedBox(height: 15),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 425),
              child: Text(
                'Open a favorite book or add a whole folder of manga, comics and ebooks.',
                textAlign: wide ? TextAlign.left : TextAlign.center,
                style: TextStyle(
                  color: ice,
                  fontSize: wide ? 18 : 16,
                  height: 1.45,
                ),
              ),
            ),
            SizedBox(height: wide ? 26 : 20),
            Wrap(
              alignment: wide ? WrapAlignment.start : WrapAlignment.center,
              spacing: 12,
              runSpacing: 10,
              children: [
                FilledButton.icon(
                  style: mintAction.copyWith(padding: compactPadding),
                  onPressed: addBooks,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add books'),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: paper,
                    side: const BorderSide(color: Color(0xff9ab6c8)),
                  ).copyWith(padding: compactPadding),
                  onPressed: addFolder,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: const Text('Add a folder'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    return ColoredBox(
      color: night,
      child: wide
          ? Stack(
              alignment: Alignment.centerLeft,
              children: [
                Positioned.fill(child: scene),
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [night, Color(0xdc04192f), Color(0x0004192f)],
                        stops: [0, .34, .65],
                      ),
                    ),
                  ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: size.width,
                    minHeight: (size.height - 200).clamp(
                      300.0,
                      size.width * .44,
                    ),
                  ),
                  child: Align(alignment: Alignment.centerLeft, child: intro),
                ),
              ],
            )
          : Column(
              children: [
                SizedBox(
                  height: (size.height * (size.width >= 600 ? .4 : .29)).clamp(
                    145.0,
                    470.0,
                  ),
                  width: double.infinity,
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x0004192f), night],
                        stops: [.67, 1],
                      ),
                    ),
                    child: scene,
                  ),
                ),
                intro,
              ],
            ),
    );
  }
}

class _Shortcut extends StatelessWidget {
  const _Shortcut({
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final Widget icon;
  final String title;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(16),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: ice,
              borderRadius: BorderRadius.circular(11),
            ),
            child: IconTheme(
              data: const IconThemeData(color: teal, size: 23),
              child: icon,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  description,
                  style: const TextStyle(height: 1.4, color: muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          const Icon(Icons.chevron_right_rounded, color: teal, size: 20),
        ],
      ),
    ),
  );
}
