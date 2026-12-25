//! Cover art sizing tiers, BT.601 luminance adaptation, 4-bit quantized primary color,
//! color-distance deduplicated 3-dominant palette, and two-tier WebP disk cache
//! for WindChime (铃音) (doc/05 §3.2).
//!
//! Zero Base64 images cross the FFI bridge: covers are deduplicated by BLAKE3 hash
//! into `{cache_dir}/thumb/{hash}.webp` (128x128) and `{cache_dir}/medium/{hash}.webp` (720x720).

use std::path::{Path, PathBuf};

use image::imageops::FilterType;
use image::{DynamicImage, GenericImageView, ImageFormat};

/// Signature WindChime Sakura Pink accent (`#F4C6CE`).
pub const SAKURA_PINK_RGB: RgbColor = RgbColor::new(0xF4, 0xC6, 0xCE);

/// Luminance threshold above which a cover is treated as light (switching foreground
/// text to dark readable `rgba(0,0,0,0.55)`).
pub const COVER_LIGHT_LUMA_THRESHOLD: u8 = 128;

/// Squared Euclidean RGB color distance threshold (`32^2 = 1024`, doc/05 §3.2).
pub const DOMINANT_COLOR_MIN_DIST_SQ: i32 = 32 * 32;

/// Disk cache resolution tier for album covers.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoverTier {
    /// `128x128` WebP thumbnail for virtualized track & group lists.
    Thumb128,
    /// `720x720` WebP artwork for the full-screen player & blurred ambient backdrop.
    Medium720,
}

impl CoverTier {
    pub const fn max_edge_px(&self) -> u32 {
        match self {
            Self::Thumb128 => 128,
            Self::Medium720 => 720,
        }
    }

    pub const fn subdir_name(&self) -> &'static str {
        match self {
            Self::Thumb128 => "thumb",
            Self::Medium720 => "medium",
        }
    }
}

/// 8-bit sRGB color triplet.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RgbColor {
    pub r: u8,
    pub g: u8,
    pub b: u8,
}

impl RgbColor {
    pub const fn new(r: u8, g: u8, b: u8) -> Self {
        Self { r, g, b }
    }

    /// Computes BT.601 perceived luminance (`0..=255`).
    pub fn bt601_luma(&self) -> u8 {
        let luma =
            (0.299 * f64::from(self.r) + 0.587 * f64::from(self.g) + 0.114 * f64::from(self.b))
                .floor();
        luma.clamp(0.0, 255.0) as u8
    }

    pub const fn to_argb_u32(&self, alpha: u8) -> u32 {
        ((alpha as u32) << 24) | ((self.r as u32) << 16) | ((self.g as u32) << 8) | (self.b as u32)
    }

    pub const fn dist_sq(&self, other: &Self) -> i32 {
        let dr = self.r as i32 - other.r as i32;
        let dg = self.g as i32 - other.g as i32;
        let db = self.b as i32 - other.b as i32;
        dr * dr + dg * dg + db * db
    }
}

/// Extracted ambient visual attributes of a cover image (WCAG 2.1 + regional luminance, D17).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CoverPalette {
    pub avg_luma: u8,
    pub is_light: bool,
    pub is_high_contrast: bool,
    pub luma_std: f32,
    pub top_luma: u8,
    pub bottom_luma: u8,
    pub primary_color: RgbColor,
    pub dominant_colors: [RgbColor; 3],
}

impl CoverPalette {
    pub const fn from_luma_and_colors(avg_luma: u8, dominant_colors: [RgbColor; 3]) -> Self {
        Self {
            avg_luma,
            is_light: avg_luma > COVER_LIGHT_LUMA_THRESHOLD,
            is_high_contrast: false,
            luma_std: 0.0,
            top_luma: avg_luma,
            bottom_luma: avg_luma,
            primary_color: dominant_colors[0],
            dominant_colors,
        }
    }
}

/// Result of hashing, analyzing, and persisting a two-tier WebP cover into disk cache.
#[derive(Debug, Clone, PartialEq)]
pub struct ProcessedCover {
    pub cover_hash: String,
    pub thumb_path: PathBuf,
    pub medium_path: PathBuf,
    pub palette: CoverPalette,
}

#[derive(Debug)]
pub enum VisualError {
    Io(std::io::Error),
    Decode(image::ImageError),
    EmptyImage,
}

impl std::fmt::Display for VisualError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(e) => write!(f, "visual cache I/O error: {e}"),
            Self::Decode(e) => write!(f, "cover image decode/encode error: {e}"),
            Self::EmptyImage => write!(f, "cover image has zero pixels"),
        }
    }
}

impl std::error::Error for VisualError {}

impl From<std::io::Error> for VisualError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value)
    }
}

impl From<image::ImageError> for VisualError {
    fn from(value: image::ImageError) -> Self {
        Self::Decode(value)
    }
}

/// Computes the BLAKE3 hex hash of raw cover image bytes for global deduplication.
pub fn hash_cover_bytes(raw_bytes: &[u8]) -> String {
    blake3::hash(raw_bytes).to_hex().to_string()
}

/// Computes target disk cache paths for a given `cover_hash` without performing I/O.
pub fn cover_cache_paths(cache_dir: &Path, cover_hash: &str) -> (PathBuf, PathBuf) {
    let thumb = cache_dir
        .join(CoverTier::Thumb128.subdir_name())
        .join(format!("{cover_hash}.webp"));
    let medium = cache_dir
        .join(CoverTier::Medium720.subdir_name())
        .join(format!("{cover_hash}.webp"));
    (thumb, medium)
}

fn srgb_channel_to_linear(c: u8) -> f64 {
    let s = f64::from(c) / 255.0;
    if s <= 0.04045 {
        s / 12.92
    } else {
        ((s + 0.055) / 1.055).powf(2.4)
    }
}

fn linear_y_to_srgb_luma_u8(y: f64) -> u8 {
    let clamped = y.clamp(0.0, 1.0);
    let approx = clamped.powf(1.0 / 2.2) * 255.0;
    approx.round().clamp(0.0, 255.0) as u8
}

/// Analyzes an existing cached cover image file on disk (used to lazily backfill pre-W36 covers).
pub fn analyze_cover_file(path: &Path) -> Result<CoverPalette, VisualError> {
    let img = image::open(path)?;
    let rgba = img.to_rgba8();
    let (w, h) = rgba.dimensions();
    analyze_rgba_image(rgba.as_raw(), w, h)
}

/// Runs the WindChime WCAG 2.1 + regional luminance + dominant color analysis (doc/05 §3.2 + D17).
pub fn analyze_rgba_pixels(rgba: &[u8]) -> Result<CoverPalette, VisualError> {
    let pixel_count = (rgba.len() / 4) as u32;
    analyze_rgba_image(rgba, pixel_count, 1)
}

/// Runs the WindChime WCAG 2.1 + top/mid/bottom regional luminance + `luma_std` + dominant color
/// analysis on RGBA8 image pixel data of dimensions `width × height` (D17).
pub fn analyze_rgba_image(
    rgba: &[u8],
    width: u32,
    height: u32,
) -> Result<CoverPalette, VisualError> {
    let pixel_count = rgba.len() / 4;
    if pixel_count == 0 {
        return Err(VisualError::EmptyImage);
    }

    let w = width.max(1) as usize;
    let h = height.max(1) as usize;
    let top_end = ((h as f64) * 0.30).ceil() as usize;
    let mid_end = ((h as f64) * 0.65).ceil() as usize;

    let mut total_r: u64 = 0;
    let mut total_g: u64 = 0;
    let mut total_b: u64 = 0;
    let mut bt601_sum: f64 = 0.0;
    let mut bt601_sq_sum: f64 = 0.0;

    let mut top_y_sum: f64 = 0.0;
    let mut top_count: u64 = 0;
    let mut mid_y_sum: f64 = 0.0;
    let mut mid_count: u64 = 0;
    let mut bottom_y_sum: f64 = 0.0;
    let mut bottom_count: u64 = 0;
    let mut total_y_sum: f64 = 0.0;

    // 4-bit quantized histogram: 16 * 16 * 16 = 4096 buckets
    let mut bucket_count = vec![0u32; 4096];
    let mut bucket_r_sum = vec![0u64; 4096];
    let mut bucket_g_sum = vec![0u64; 4096];
    let mut bucket_b_sum = vec![0u64; 4096];

    for (i, &[r, g, b, a]) in rgba.as_chunks::<4>().0.iter().enumerate() {
        total_r += u64::from(r);
        total_g += u64::from(g);
        total_b += u64::from(b);

        let l_bt = 0.299 * f64::from(r) + 0.587 * f64::from(g) + 0.114 * f64::from(b);
        bt601_sum += l_bt;
        bt601_sq_sum += l_bt * l_bt;

        let y_lin = 0.2126 * srgb_channel_to_linear(r)
            + 0.7152 * srgb_channel_to_linear(g)
            + 0.0722 * srgb_channel_to_linear(b);
        total_y_sum += y_lin;

        if h > 1 {
            let row = (i / w).min(h - 1);
            if row < top_end {
                top_y_sum += y_lin;
                top_count += 1;
            } else if row < mid_end {
                mid_y_sum += y_lin;
                mid_count += 1;
            } else {
                bottom_y_sum += y_lin;
                bottom_count += 1;
            }
        }

        if a < 128 || (u16::from(r) + u16::from(g) + u16::from(b)) < 45 {
            continue;
        }
        let idx = (((r as usize) >> 4) << 8) | (((g as usize) >> 4) << 4) | ((b as usize) >> 4);
        bucket_count[idx] = bucket_count[idx].saturating_add(1);
        bucket_r_sum[idx] += u64::from(r);
        bucket_g_sum[idx] += u64::from(g);
        bucket_b_sum[idx] += u64::from(b);
    }

    let n = pixel_count as f64;
    let mean_r = (total_r as f64) / n;
    let mean_g = (total_g as f64) / n;
    let mean_b = (total_b as f64) / n;
    let avg_luma = (0.299 * mean_r + 0.587 * mean_g + 0.114 * mean_b)
        .floor()
        .clamp(0.0, 255.0) as u8;

    let mean_bt601 = bt601_sum / n;
    let variance = (bt601_sq_sum / n - mean_bt601 * mean_bt601).max(0.0);
    let luma_std = variance.sqrt() as f32;

    let mean_y = total_y_sum / n;
    let top_y = if top_count > 0 {
        top_y_sum / (top_count as f64)
    } else {
        mean_y
    };
    let mid_y = if mid_count > 0 {
        mid_y_sum / (mid_count as f64)
    } else {
        mean_y
    };
    let bottom_y = if bottom_count > 0 {
        bottom_y_sum / (bottom_count as f64)
    } else {
        mean_y
    };

    let top_luma = linear_y_to_srgb_luma_u8(top_y);
    let bottom_luma = linear_y_to_srgb_luma_u8(bottom_y);
    let effective_y = 0.25 * top_y + 0.30 * mid_y + 0.45 * bottom_y;
    let contrast_dark = (effective_y + 0.05) / 0.05;
    let contrast_light = 1.05 / (effective_y + 0.05);
    let is_light = contrast_dark > contrast_light;
    let is_high_contrast = luma_std >= 52.0 || top_luma.abs_diff(bottom_luma) >= 75;

    let mut ranked: Vec<(u32, RgbColor)> = Vec::new();
    for idx in 0..4096 {
        let count = bucket_count[idx];
        if count == 0 {
            continue;
        }
        let c = u64::from(count);
        let color = RgbColor::new(
            (bucket_r_sum[idx] / c) as u8,
            (bucket_g_sum[idx] / c) as u8,
            (bucket_b_sum[idx] / c) as u8,
        );
        ranked.push((count, color));
    }

    ranked.sort_by_key(|a| std::cmp::Reverse(a.0));

    let primary = ranked
        .first()
        .map(|(_, c)| *c)
        .unwrap_or_else(|| RgbColor::new(mean_r as u8, mean_g as u8, mean_b as u8));

    let mut dominant: Vec<RgbColor> = Vec::with_capacity(3);
    for (_, candidate) in &ranked {
        if dominant
            .iter()
            .all(|picked| picked.dist_sq(candidate) >= DOMINANT_COLOR_MIN_DIST_SQ)
        {
            dominant.push(*candidate);
            if dominant.len() == 3 {
                break;
            }
        }
    }

    while dominant.len() < 3 {
        let fallback = if dominant.is_empty() {
            primary
        } else {
            SAKURA_PINK_RGB
        };
        dominant.push(fallback);
    }

    Ok(CoverPalette {
        avg_luma,
        is_light,
        is_high_contrast,
        luma_std,
        top_luma,
        bottom_luma,
        primary_color: primary,
        dominant_colors: [dominant[0], dominant[1], dominant[2]],
    })
}

/// Decodes raw cover bytes, generates 128px & 720px WebP files on disk (deduplicated by
/// BLAKE3 hash), and computes the ambient [`CoverPalette`].
pub fn process_and_cache_cover(
    raw_bytes: &[u8],
    cache_dir: &Path,
) -> Result<ProcessedCover, VisualError> {
    let cover_hash = hash_cover_bytes(raw_bytes);
    let (thumb_path, medium_path) = cover_cache_paths(cache_dir, &cover_hash);

    if let Some(parent) = thumb_path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if let Some(parent) = medium_path.parent() {
        std::fs::create_dir_all(parent)?;
    }

    let decoded = image::load_from_memory(raw_bytes)?;
    let (w, h) = decoded.dimensions();
    if w == 0 || h == 0 {
        return Err(VisualError::EmptyImage);
    }

    let thumb_img = resize_to_max_edge(&decoded, CoverTier::Thumb128.max_edge_px());
    let rgba_buf = thumb_img.to_rgba8();
    let palette = analyze_rgba_image(rgba_buf.as_raw(), thumb_img.width(), thumb_img.height())?;

    if !thumb_path.exists() {
        save_webp_atomic(&thumb_img, &thumb_path)?;
    }

    if !medium_path.exists() {
        let medium_img = resize_to_max_edge(&decoded, CoverTier::Medium720.max_edge_px());
        save_webp_atomic(&medium_img, &medium_path)?;
    }

    Ok(ProcessedCover {
        cover_hash,
        thumb_path,
        medium_path,
        palette,
    })
}

fn resize_to_max_edge(img: &DynamicImage, max_edge: u32) -> DynamicImage {
    let (w, h) = img.dimensions();
    if w <= max_edge && h <= max_edge {
        img.clone()
    } else {
        img.resize(max_edge, max_edge, FilterType::Triangle)
    }
}

fn save_webp_atomic(img: &DynamicImage, dest: &Path) -> Result<(), VisualError> {
    let tmp = dest.with_extension(format!("webp.tmp.{}", std::process::id()));
    let rgba = img.to_rgba8();
    rgba.save_with_format(&tmp, ImageFormat::WebP)?;
    if let Err(err) = std::fs::rename(&tmp, dest) {
        if dest.exists() {
            let _ = std::fs::remove_file(&tmp);
            return Ok(());
        }
        let _ = std::fs::remove_file(&tmp);
        return Err(VisualError::Io(err));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use image::{ImageBuffer, Rgba};

    use super::*;

    #[test]
    fn bt601_luma_and_light_threshold_match_spec() {
        assert_eq!(RgbColor::new(0, 0, 0).bt601_luma(), 0);
        assert_eq!(RgbColor::new(255, 255, 255).bt601_luma(), 255);
        assert_eq!(SAKURA_PINK_RGB.to_argb_u32(0xFF), 0xFFF4_C6CE);

        let dark = CoverPalette::from_luma_and_colors(128, [SAKURA_PINK_RGB; 3]);
        assert!(!dark.is_light);

        let light = CoverPalette::from_luma_and_colors(129, [SAKURA_PINK_RGB; 3]);
        assert!(light.is_light);
    }

    #[test]
    fn three_dominant_colors_respect_color_distance_and_two_tier_webp_cache_works() {
        // Synthesize a 30x30 PNG with 3 distinct color blocks (pink, teal, warm gold)
        let img = ImageBuffer::from_fn(30, 30, |x, _| {
            if x < 14 {
                Rgba([244, 198, 206, 255]) // Sakura Pink (most frequent)
            } else if x < 24 {
                Rgba([32, 160, 180, 255]) // Teal
            } else {
                Rgba([220, 180, 40, 255]) // Gold
            }
        });

        let mut png_bytes = std::io::Cursor::new(Vec::new());
        DynamicImage::ImageRgba8(img)
            .write_to(&mut png_bytes, ImageFormat::Png)
            .unwrap();
        let raw = png_bytes.into_inner();

        let cache_dir =
            std::env::temp_dir().join(format!("windchime_visual_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&cache_dir);

        let processed = process_and_cache_cover(&raw, &cache_dir).expect("cover should process");
        assert!(processed.thumb_path.exists());
        assert!(processed.medium_path.exists());
        assert!(processed.palette.is_light);
        assert_eq!(processed.palette.dominant_colors[0], SAKURA_PINK_RGB);
        assert!(
            processed.palette.dominant_colors[0].dist_sq(&processed.palette.dominant_colors[1])
                >= DOMINANT_COLOR_MIN_DIST_SQ
        );
        assert!(
            processed.palette.dominant_colors[1].dist_sq(&processed.palette.dominant_colors[2])
                >= DOMINANT_COLOR_MIN_DIST_SQ
        );

        let _ = std::fs::remove_dir_all(&cache_dir);
    }

    #[test]
    fn cover_tiers_expose_expected_dimensions() {
        assert_eq!(CoverTier::Thumb128.max_edge_px(), 128);
        assert_eq!(CoverTier::Medium720.max_edge_px(), 720);
    }

    #[test]
    fn wcag_regional_luminance_detects_high_contrast_and_biases_bottom_zone() {
        // 10x10 split cover: top half pure black, bottom half pure white
        let split = ImageBuffer::from_fn(10, 10, |_, y| {
            if y < 5 {
                Rgba([0, 0, 0, 255])
            } else {
                Rgba([255, 255, 255, 255])
            }
        });
        let pal_split = analyze_rgba_image(split.as_raw(), 10, 10).unwrap();
        assert!(pal_split.is_high_contrast);
        assert!(pal_split.luma_std > 100.0);
        assert!(pal_split.top_luma.abs_diff(pal_split.bottom_luma) > 200);
        // Bottom-heavy weighting (0.45) favors the bright bottom zone -> light cover!
        assert!(pal_split.is_light);

        // Uniform mid-pastel cover: low std, not high contrast
        let uniform = ImageBuffer::from_fn(10, 10, |_, _| Rgba([244, 198, 206, 255]));
        let pal_uniform = analyze_rgba_image(uniform.as_raw(), 10, 10).unwrap();
        assert!(!pal_uniform.is_high_contrast);
        assert!(pal_uniform.luma_std < 5.0);
        assert!(pal_uniform.is_light);

        // Pure black & pure white sanity
        let black = ImageBuffer::from_fn(4, 4, |_, _| Rgba([0, 0, 0, 255]));
        assert!(!analyze_rgba_image(black.as_raw(), 4, 4).unwrap().is_light);
        let white = ImageBuffer::from_fn(4, 4, |_, _| Rgba([255, 255, 255, 255]));
        assert!(analyze_rgba_image(white.as_raw(), 4, 4).unwrap().is_light);
    }
}
