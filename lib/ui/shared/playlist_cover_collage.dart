import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// 2×2 four-tile album cover collage used for playlist icons across Fluid, Native, and Agile UIs.
///
/// - `>= 2` distinct covers: renders a crisp 2×2 four-tile grid (filling `[0,1,1,0]` for 2 covers,
///   `[0,1,2,0]` for 3 covers, and `[0,1,2,3]` for 4 covers).
/// - `1` cover: renders that cover filling the rounded tile cleanly.
/// - `0` covers: renders [fallback].
class WindChimePlaylistCoverCollage extends StatelessWidget {
  const WindChimePlaylistCoverCollage({
    super.key,
    required this.coverPaths,
    required this.size,
    required this.borderRadius,
    required this.fallback,
    this.dividerColor = const Color(0x28000000),
    this.tileGap = 1.0,
  });

  final List<String> coverPaths;
  final double size;
  final double borderRadius;
  final Widget fallback;
  final Color dividerColor;
  final double tileGap;

  @override
  Widget build(BuildContext context) {
    final valid = coverPaths
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .take(4)
        .toList(growable: false);

    if (valid.isEmpty) {
      return SizedBox(
        width: size,
        height: size,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(borderRadius),
          child: fallback,
        ),
      );
    }

    if (valid.length == 1) {
      return SizedBox(
        width: size,
        height: size,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(borderRadius),
          child: _buildTile(valid.first, size),
        ),
      );
    }

    final List<String> slots = switch (valid.length) {
      2 => <String>[valid[0], valid[1], valid[1], valid[0]],
      3 => <String>[valid[0], valid[1], valid[2], valid[0]],
      _ => <String>[valid[0], valid[1], valid[2], valid[3]],
    };
    final double cellSize = ((size - tileGap) / 2.0).clamp(8.0, size);

    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: ColoredBox(
          color: dividerColor,
          child: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Expanded(child: _buildTile(slots[0], cellSize)),
                    SizedBox(width: tileGap),
                    Expanded(child: _buildTile(slots[1], cellSize)),
                  ],
                ),
              ),
              SizedBox(height: tileGap),
              Expanded(
                child: Row(
                  children: [
                    Expanded(child: _buildTile(slots[2], cellSize)),
                    SizedBox(width: tileGap),
                    Expanded(child: _buildTile(slots[3], cellSize)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTile(String path, double tileExtent) {
    final decodePx = (tileExtent * 2.5).round().clamp(48, 256);
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      cacheWidth: decodePx,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, _, _) => Image.asset(
        'assets/images/CD.png',
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
      ),
    );
  }
}
