import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Multi-cover playlist emblem shared across Fluid, Native, and Agile UIs:
///
/// - When [circularThreeTile] is `true` (Fluid UI — W50): renders a crisp circle (`ClipOval`)
///   with up to **3 album covers** arranged as `(left half, top-right, bottom-right)`
///   (2 covers split left/right; 1 cover fills full circle; 0 covers shows [fallback]).
/// - When [circularThreeTile] is `false`: renders a rounded-square 2×2 four-tile grid.
class WindChimePlaylistCoverCollage extends StatelessWidget {
  const WindChimePlaylistCoverCollage({
    super.key,
    required this.coverPaths,
    required this.size,
    required this.borderRadius,
    required this.fallback,
    this.circularThreeTile = false,
    this.dividerColor = const Color(0x28000000),
    this.tileGap = 1.0,
  });

  final List<String> coverPaths;
  final double size;
  final double borderRadius;
  final Widget fallback;
  final bool circularThreeTile;
  final Color dividerColor;
  final double tileGap;

  Widget _clip(Widget child) {
    return SizedBox(
      width: size,
      height: size,
      child: circularThreeTile
          ? ClipOval(child: child)
          : ClipRRect(
              borderRadius: BorderRadius.circular(borderRadius),
              child: child,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final limit = circularThreeTile ? 3 : 4;
    final valid = coverPaths
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .take(limit)
        .toList(growable: false);

    if (valid.isEmpty) {
      return _clip(fallback);
    }

    if (valid.length == 1) {
      return _clip(_buildTile(valid.first, size));
    }

    final double cellSize = ((size - tileGap) / 2.0).clamp(8.0, size);

    if (circularThreeTile) {
      if (valid.length == 2) {
        return _clip(
          ColoredBox(
            color: dividerColor,
            child: Row(
              children: [
                Expanded(child: _buildTile(valid[0], size)),
                SizedBox(width: tileGap),
                Expanded(child: _buildTile(valid[1], size)),
              ],
            ),
          ),
        );
      }
      // Exact 3-tile circular collage: Left (full height) + Top-Right + Bottom-Right!
      return _clip(
        ColoredBox(
          color: dividerColor,
          child: Row(
            children: [
              Expanded(child: _buildTile(valid[0], size)),
              SizedBox(width: tileGap),
              Expanded(
                child: Column(
                  children: [
                    Expanded(child: _buildTile(valid[1], cellSize)),
                    SizedBox(height: tileGap),
                    Expanded(child: _buildTile(valid[2], cellSize)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    final List<String> slots = switch (valid.length) {
      2 => <String>[valid[0], valid[1], valid[1], valid[0]],
      3 => <String>[valid[0], valid[1], valid[2], valid[0]],
      _ => <String>[valid[0], valid[1], valid[2], valid[3]],
    };

    return _clip(
      ColoredBox(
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
