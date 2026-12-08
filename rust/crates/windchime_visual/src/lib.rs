//! Cover art sizing tiers, BT.601 luminance adaptation, and dominant color palette
//! contracts for WindChime (铃音).
//!
//! Zero Base64 images cross the FFI bridge: covers are cached on disk by BLAKE3 hash
//! in two WebP tiers (`128x128` list thumb + `720x720` player medium).

/// Signature WindChime Sakura Pink accent (`#F4C6CE`).
pub const SAKURA_PINK_RGB: RgbColor = RgbColor::new(0xF4, 0xC6, 0xCE);

/// Luminance threshold above which a cover is treated as light (switching foreground
/// text to dark readable `rgba(0,0,0,0.55)`).
pub const COVER_LIGHT_LUMA_THRESHOLD: u8 = 128;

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
                .round();
        luma.clamp(0.0, 255.0) as u8
    }

    pub const fn to_argb_u32(&self, alpha: u8) -> u32 {
        ((alpha as u32) << 24) | ((self.r as u32) << 16) | ((self.g as u32) << 8) | (self.b as u32)
    }
}

/// Extracted ambient visual attributes of a cover image.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CoverPalette {
    pub avg_luma: u8,
    pub is_light: bool,
    pub dominant_colors: [RgbColor; 3],
}

impl CoverPalette {
    pub const fn from_luma_and_colors(avg_luma: u8, dominant_colors: [RgbColor; 3]) -> Self {
        Self {
            avg_luma,
            is_light: avg_luma > COVER_LIGHT_LUMA_THRESHOLD,
            dominant_colors,
        }
    }
}

#[cfg(test)]
mod tests {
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
    fn cover_tiers_expose_expected_dimensions() {
        assert_eq!(CoverTier::Thumb128.max_edge_px(), 128);
        assert_eq!(CoverTier::Medium720.max_edge_px(), 720);
    }
}
