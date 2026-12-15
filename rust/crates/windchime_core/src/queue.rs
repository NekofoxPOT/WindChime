//! 4-mode playback queue navigator with genuine Fisher-Yates shuffle (doc/04 §6.1).
//!
//! In `PlayMode::Shuffle`:
//! - Anchors the currently playing queue index at position `0` of the shuffle order.
//! - Generates a deterministic permutation of the remaining indices so one full cycle
//!   never repeats a track AND pressing `prev` returns to the exact track just heard!

use crate::{PlayMode, ToastCode};

/// Outcome of advancing or rewinding the queue.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NavigationOutcome {
    /// Jump to `queue_index`, optionally emitting a WindChime kaomoji toast.
    Select {
        queue_index: usize,
        toast: Option<ToastCode>,
    },
    /// Stop playback at end of list (Sequential mode natural end).
    StopPlayback { toast: Option<ToastCode> },
    /// Queue is empty; nothing to play.
    Empty,
}

/// Queue order controller managing normal order + Fisher-Yates shuffle permutation.
#[derive(Debug, Clone)]
pub struct QueueNavigator {
    len: usize,
    current_index: Option<usize>,
    mode: PlayMode,
    /// Permutation of `0..len` used when `mode == PlayMode::Shuffle`.
    shuffle_order: Vec<usize>,
    /// Position inside `shuffle_order` corresponding to `current_index`.
    shuffle_pos: usize,
    rng_state: u64,
}

impl QueueNavigator {
    pub fn new(seed: u64) -> Self {
        Self {
            len: 0,
            current_index: None,
            mode: PlayMode::ListLoop,
            shuffle_order: Vec::new(),
            shuffle_pos: 0,
            rng_state: if seed == 0 {
                0x9E37_79B9_7F4A_7C15
            } else {
                seed
            },
        }
    }

    pub fn mode(&self) -> PlayMode {
        self.mode
    }

    pub fn current_index(&self) -> Option<usize> {
        self.current_index
    }

    pub fn len(&self) -> usize {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    pub fn set_queue(&mut self, len: usize, start_index: Option<usize>) {
        self.len = len;
        self.current_index = if len == 0 {
            None
        } else {
            Some(start_index.unwrap_or(0).min(len - 1))
        };
        if self.mode == PlayMode::Shuffle {
            self.rebuild_shuffle_anchoring_current();
        } else {
            self.shuffle_order.clear();
            self.shuffle_pos = 0;
        }
    }

    pub fn set_mode(&mut self, mode: PlayMode) {
        self.mode = mode;
        if mode == PlayMode::Shuffle {
            self.rebuild_shuffle_anchoring_current();
        } else {
            self.shuffle_order.clear();
            self.shuffle_pos = 0;
        }
    }

    pub fn select_index(&mut self, index: usize) -> Option<usize> {
        if index >= self.len {
            return None;
        }
        self.current_index = Some(index);
        if self.mode == PlayMode::Shuffle {
            if let Some(pos) = self.shuffle_order.iter().position(|&i| i == index) {
                self.shuffle_pos = pos;
            } else {
                self.rebuild_shuffle_anchoring_current();
            }
        }
        Some(index)
    }

    pub fn on_item_removed(&mut self, removed_idx: usize) {
        if removed_idx >= self.len {
            return;
        }
        self.len -= 1;
        self.current_index = match self.current_index {
            None => None,
            Some(_) if self.len == 0 => None,
            Some(cur) if removed_idx < cur => Some(cur - 1),
            Some(cur) if removed_idx == cur => Some(cur.min(self.len - 1)),
            Some(cur) => Some(cur),
        };
        if self.mode == PlayMode::Shuffle {
            self.rebuild_shuffle_anchoring_current();
        }
    }

    pub fn on_item_reordered(&mut self, from: usize, to: usize) {
        if from >= self.len || to >= self.len || from == to {
            return;
        }
        self.current_index = self.current_index.map(|cur| {
            if cur == from {
                to
            } else if from < cur && cur <= to {
                cur - 1
            } else if to <= cur && cur < from {
                cur + 1
            } else {
                cur
            }
        });
        if self.mode == PlayMode::Shuffle {
            self.rebuild_shuffle_anchoring_current();
        }
    }

    /// Peeks the next queue index for Gapless preloading without mutating cursor state.
    pub fn peek_auto_next(&self) -> Option<usize> {
        let cur = self.current_index?;
        if self.len == 0 {
            return None;
        }
        match self.mode {
            PlayMode::SingleLoop => Some(cur),
            PlayMode::Sequential => (cur + 1 < self.len).then_some(cur + 1),
            PlayMode::ListLoop => Some((cur + 1) % self.len),
            PlayMode::Shuffle => {
                if self.shuffle_order.is_empty() {
                    return Some((cur + 1) % self.len);
                }
                let next_pos = (self.shuffle_pos + 1) % self.shuffle_order.len();
                self.shuffle_order.get(next_pos).copied()
            }
        }
    }

    /// Peeks the manual Next track index (for Mini-Bar swipe preview) without mutating state.
    pub fn peek_manual_next(&self) -> Option<usize> {
        let cur = self.current_index?;
        if self.len == 0 {
            return None;
        }
        match self.mode {
            PlayMode::Shuffle => {
                if self.shuffle_order.len() == self.len && self.shuffle_pos + 1 < self.len {
                    return self.shuffle_order.get(self.shuffle_pos + 1).copied();
                }
                Some((cur + 1) % self.len)
            }
            PlayMode::SingleLoop | PlayMode::ListLoop | PlayMode::Sequential => {
                Some((cur + 1) % self.len)
            }
        }
    }

    /// Peeks the manual Previous track index (for Mini-Bar swipe preview) without mutating state.
    pub fn peek_prev(&self) -> Option<usize> {
        let cur = self.current_index?;
        if self.len == 0 {
            return None;
        }
        match self.mode {
            PlayMode::Shuffle => {
                if self.shuffle_order.len() == self.len {
                    let prev_pos = if self.shuffle_pos > 0 {
                        self.shuffle_pos - 1
                    } else {
                        self.len - 1
                    };
                    return self.shuffle_order.get(prev_pos).copied();
                }
                Some(if cur > 0 { cur - 1 } else { self.len - 1 })
            }
            PlayMode::SingleLoop | PlayMode::ListLoop | PlayMode::Sequential => {
                Some(if cur > 0 { cur - 1 } else { self.len - 1 })
            }
        }
    }

    /// Advances to next track (`manual = true` when user taps Next; `manual = false` on natural EOF).
    pub fn next(&mut self, manual: bool) -> NavigationOutcome {
        if self.len == 0 {
            return NavigationOutcome::Empty;
        }
        let Some(cur) = self.current_index else {
            self.current_index = Some(0);
            return NavigationOutcome::Select {
                queue_index: 0,
                toast: None,
            };
        };

        match self.mode {
            PlayMode::SingleLoop if !manual => NavigationOutcome::Select {
                queue_index: cur,
                toast: None,
            },
            PlayMode::SingleLoop | PlayMode::ListLoop => {
                if cur + 1 < self.len {
                    self.current_index = Some(cur + 1);
                    NavigationOutcome::Select {
                        queue_index: cur + 1,
                        toast: None,
                    }
                } else {
                    self.current_index = Some(0);
                    NavigationOutcome::Select {
                        queue_index: 0,
                        toast: Some(ToastCode::WrappedToStart),
                    }
                }
            }
            PlayMode::Sequential => {
                if cur + 1 < self.len {
                    self.current_index = Some(cur + 1);
                    NavigationOutcome::Select {
                        queue_index: cur + 1,
                        toast: None,
                    }
                } else if manual {
                    // Exact HarmonyOS ArkTS `class_audio_player.ets:688-694` & Android `AudioPlayer.kt:398-401`:
                    // Manual Next at the last track wraps to index 0 with WrappedToStart toast even in Sequential mode!
                    self.current_index = Some(0);
                    NavigationOutcome::Select {
                        queue_index: 0,
                        toast: Some(ToastCode::WrappedToStart),
                    }
                } else {
                    NavigationOutcome::StopPlayback {
                        toast: Some(ToastCode::ListPlaybackFinished),
                    }
                }
            }
            PlayMode::Shuffle => {
                if self.shuffle_order.len() != self.len {
                    self.rebuild_shuffle_anchoring_current();
                }
                if self.shuffle_pos + 1 < self.shuffle_order.len() {
                    self.shuffle_pos += 1;
                    let idx = self.shuffle_order[self.shuffle_pos];
                    self.current_index = Some(idx);
                    NavigationOutcome::Select {
                        queue_index: idx,
                        toast: None,
                    }
                } else {
                    // Start a fresh shuffle cycle avoiding immediate repeat when len > 1
                    let last_idx = self.shuffle_order[self.shuffle_pos];
                    self.rebuild_shuffle_avoiding_first(last_idx);
                    self.shuffle_pos = 0;
                    let idx = self.shuffle_order[0];
                    self.current_index = Some(idx);
                    NavigationOutcome::Select {
                        queue_index: idx,
                        toast: Some(ToastCode::WrappedToStart),
                    }
                }
            }
        }
    }

    /// Rewinds to previous track (supports returning to the exact prior song in Shuffle mode!).
    pub fn prev(&mut self) -> NavigationOutcome {
        if self.len == 0 {
            return NavigationOutcome::Empty;
        }
        let Some(cur) = self.current_index else {
            self.current_index = Some(0);
            return NavigationOutcome::Select {
                queue_index: 0,
                toast: None,
            };
        };

        match self.mode {
            PlayMode::Shuffle => {
                if self.shuffle_order.len() != self.len {
                    self.rebuild_shuffle_anchoring_current();
                }
                if self.shuffle_pos > 0 {
                    self.shuffle_pos -= 1;
                    let idx = self.shuffle_order[self.shuffle_pos];
                    self.current_index = Some(idx);
                    NavigationOutcome::Select {
                        queue_index: idx,
                        toast: None,
                    }
                } else {
                    self.shuffle_pos = self.shuffle_order.len() - 1;
                    let idx = self.shuffle_order[self.shuffle_pos];
                    self.current_index = Some(idx);
                    NavigationOutcome::Select {
                        queue_index: idx,
                        toast: Some(ToastCode::WrappedToEnd),
                    }
                }
            }
            PlayMode::SingleLoop | PlayMode::ListLoop | PlayMode::Sequential => {
                if cur > 0 {
                    self.current_index = Some(cur - 1);
                    NavigationOutcome::Select {
                        queue_index: cur - 1,
                        toast: None,
                    }
                } else {
                    let last = self.len - 1;
                    self.current_index = Some(last);
                    NavigationOutcome::Select {
                        queue_index: last,
                        toast: Some(ToastCode::WrappedToEnd),
                    }
                }
            }
        }
    }

    fn next_rand(&mut self) -> u64 {
        // xorshift64*
        let mut x = self.rng_state;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.rng_state = x;
        x.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    fn rebuild_shuffle_anchoring_current(&mut self) {
        self.shuffle_order = (0..self.len).collect();
        self.shuffle_pos = 0;
        if self.len <= 1 {
            return;
        }
        let anchor = self.current_index.unwrap_or(0).min(self.len - 1);
        self.shuffle_order.swap(0, anchor);
        // Fisher-Yates shuffle over indices `1..self.len` keeping anchor fixed at position 0
        for i in (2..self.len).rev() {
            let j = 1 + (self.next_rand() as usize % i);
            self.shuffle_order.swap(i, j);
        }
    }

    fn rebuild_shuffle_avoiding_first(&mut self, avoid: usize) {
        self.shuffle_order = (0..self.len).collect();
        for i in (1..self.len).rev() {
            let j = self.next_rand() as usize % (i + 1);
            self.shuffle_order.swap(i, j);
        }
        if self.len > 1 && self.shuffle_order[0] == avoid {
            self.shuffle_order.swap(0, 1);
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use super::*;

    #[test]
    fn shuffle_anchors_current_track_never_repeats_and_prev_retraces_history() {
        let mut nav = QueueNavigator::new(42);
        nav.set_queue(10, Some(3));
        nav.set_mode(PlayMode::Shuffle);

        let mut visited = vec![3usize];
        for _ in 0..9 {
            match nav.next(true) {
                NavigationOutcome::Select { queue_index, toast } => {
                    assert_eq!(toast, None);
                    visited.push(queue_index);
                }
                other => panic!("unexpected outcome: {other:?}"),
            }
        }
        // Full 10-track cycle covers every track exactly once with zero duplicates
        let unique: HashSet<usize> = visited.iter().copied().collect();
        assert_eq!(unique.len(), 10);

        // Pressing prev retraces exact shuffle history backwards!
        for &expected in visited.iter().rev().skip(1) {
            assert_eq!(
                nav.prev(),
                NavigationOutcome::Select {
                    queue_index: expected,
                    toast: None
                }
            );
        }
    }

    #[test]
    fn sequential_and_list_loop_emit_expected_toast_codes() {
        let mut nav = QueueNavigator::new(7);
        nav.set_queue(2, Some(1));
        nav.set_mode(PlayMode::Sequential);
        // Natural track EOF at last item stops playback with ListPlaybackFinished toast
        assert_eq!(
            nav.next(false),
            NavigationOutcome::StopPlayback {
                toast: Some(ToastCode::ListPlaybackFinished)
            }
        );
        // Manual Next at last item in Sequential mode wraps back to index 0 (ArkTS 1:1)
        assert_eq!(
            nav.next(true),
            NavigationOutcome::Select {
                queue_index: 0,
                toast: Some(ToastCode::WrappedToStart)
            }
        );
        // Manual Prev at index 0 wraps back to end
        assert_eq!(
            nav.prev(),
            NavigationOutcome::Select {
                queue_index: 1,
                toast: Some(ToastCode::WrappedToEnd)
            }
        );

        nav.set_mode(PlayMode::ListLoop);
        assert_eq!(
            nav.next(false),
            NavigationOutcome::Select {
                queue_index: 0,
                toast: Some(ToastCode::WrappedToStart)
            }
        );
        assert_eq!(
            nav.prev(),
            NavigationOutcome::Select {
                queue_index: 1,
                toast: Some(ToastCode::WrappedToEnd)
            }
        );
    }
}
