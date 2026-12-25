//! 4-mode playback queue navigator with memoryless non-repeating shuffle (doc/10 D15).
//!
//! In `PlayMode::Shuffle`:
//! - Maintains NO shuffle history or permutation list.
//! - Pre-rolls only a single `pending_random_next` / `pending_random_prev` target
//!   (each guaranteed `!= current_index` when `len > 1`) so Gapless preload and
//!   Mini-Bar swipe previews remain accurate without storing any playback memory.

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

/// Queue order controller managing normal order + memoryless random shuffle.
#[derive(Debug, Clone)]
pub struct QueueNavigator {
    len: usize,
    current_index: Option<usize>,
    mode: PlayMode,
    /// Single pre-rolled next target used in `PlayMode::Shuffle` (no history list).
    pending_random_next: Option<usize>,
    /// Single pre-rolled previous target used in `PlayMode::Shuffle` (no history list).
    pending_random_prev: Option<usize>,
    rng_state: u64,
}

impl QueueNavigator {
    pub fn new(seed: u64) -> Self {
        Self {
            len: 0,
            current_index: None,
            mode: PlayMode::ListLoop,
            pending_random_next: None,
            pending_random_prev: None,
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
        self.refresh_random_targets();
    }

    pub fn set_mode(&mut self, mode: PlayMode) {
        self.mode = mode;
        self.refresh_random_targets();
    }

    pub fn select_index(&mut self, index: usize) -> Option<usize> {
        if index >= self.len {
            return None;
        }
        self.current_index = Some(index);
        self.refresh_random_targets();
        Some(index)
    }

    pub fn on_item_inserted(&mut self, insert_idx: usize) {
        self.len += 1;
        if let Some(cur) = self.current_index {
            if insert_idx <= cur {
                self.current_index = Some(cur + 1);
            }
        }
        self.refresh_random_targets();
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
        self.refresh_random_targets();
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
        self.refresh_random_targets();
    }

    /// Fisher-Yates shuffles `items` in-place while anchoring `anchor_index` at position `0`.
    pub fn shuffle_slice_anchoring_first<T>(&mut self, items: &mut [T], anchor_index: usize) {
        if items.len() <= 1 {
            return;
        }
        let anchor = anchor_index.min(items.len() - 1);
        items.swap(0, anchor);
        for i in (2..items.len()).rev() {
            let j = 1 + (self.next_rand() as usize % i);
            items.swap(i, j);
        }
    }

    /// Fisher-Yates shuffles all `items` uniformly across `0..items.len()` (W40 #1).
    pub fn shuffle_slice_all<T>(&mut self, items: &mut [T]) {
        if items.len() <= 1 {
            return;
        }
        for i in (1..items.len()).rev() {
            let j = self.next_rand() as usize % (i + 1);
            items.swap(i, j);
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
            PlayMode::Shuffle => self
                .pending_random_next
                .filter(|&i| i < self.len)
                .or(Some((cur + 1) % self.len)),
        }
    }

    /// Peeks the manual Next track index (for Mini-Bar swipe preview) without mutating state.
    pub fn peek_manual_next(&self) -> Option<usize> {
        let cur = self.current_index?;
        if self.len == 0 {
            return None;
        }
        match self.mode {
            PlayMode::Shuffle => self
                .pending_random_next
                .filter(|&i| i < self.len)
                .or(Some((cur + 1) % self.len)),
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
            PlayMode::Shuffle => self
                .pending_random_prev
                .filter(|&i| i < self.len)
                .or(Some(if cur > 0 { cur - 1 } else { self.len - 1 })),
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
            self.refresh_random_targets();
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
                if self.len == 1 {
                    self.current_index = Some(0);
                    self.refresh_random_targets();
                    return NavigationOutcome::Select {
                        queue_index: 0,
                        toast: None,
                    };
                }
                let idx = self
                    .pending_random_next
                    .filter(|&i| i < self.len && i != cur)
                    .unwrap_or_else(|| self.roll_random_other(cur));
                self.current_index = Some(idx);
                self.refresh_random_targets();
                NavigationOutcome::Select {
                    queue_index: idx,
                    toast: None,
                }
            }
        }
    }

    /// Rewinds to previous track (in `PlayMode::Shuffle`, memorylessly picks a random other track).
    pub fn prev(&mut self) -> NavigationOutcome {
        if self.len == 0 {
            return NavigationOutcome::Empty;
        }
        let Some(cur) = self.current_index else {
            self.current_index = Some(0);
            self.refresh_random_targets();
            return NavigationOutcome::Select {
                queue_index: 0,
                toast: None,
            };
        };

        match self.mode {
            PlayMode::Shuffle => {
                if self.len == 1 {
                    self.current_index = Some(0);
                    self.refresh_random_targets();
                    return NavigationOutcome::Select {
                        queue_index: 0,
                        toast: None,
                    };
                }
                let idx = self
                    .pending_random_prev
                    .filter(|&i| i < self.len && i != cur)
                    .unwrap_or_else(|| self.roll_random_other(cur));
                self.current_index = Some(idx);
                self.refresh_random_targets();
                NavigationOutcome::Select {
                    queue_index: idx,
                    toast: None,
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

    fn roll_random_other(&mut self, avoid: usize) -> usize {
        if self.len <= 1 {
            return 0;
        }
        let r = (self.next_rand() as usize) % (self.len - 1);
        if r >= avoid {
            r + 1
        } else {
            r
        }
    }

    fn refresh_random_targets(&mut self) {
        if self.mode == PlayMode::Shuffle {
            if let Some(cur) = self.current_index {
                if self.len <= 1 {
                    self.pending_random_next = Some(0);
                    self.pending_random_prev = Some(0);
                } else {
                    self.pending_random_next = Some(self.roll_random_other(cur));
                    self.pending_random_prev = Some(self.roll_random_other(cur));
                }
                return;
            }
        }
        self.pending_random_next = None;
        self.pending_random_prev = None;
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use super::*;

    #[test]
    fn memoryless_shuffle_avoids_immediate_repeat_and_matches_peeks() {
        let mut nav = QueueNavigator::new(42);
        nav.set_queue(10, Some(3));
        nav.set_mode(PlayMode::Shuffle);

        let mut forward_history = vec![3usize];
        let mut cur = 3usize;
        for _ in 0..50 {
            let expected_next = nav.peek_auto_next().expect("peek_auto_next");
            assert_eq!(nav.peek_manual_next(), Some(expected_next));
            assert_ne!(expected_next, cur, "shuffle must never immediately repeat");
            match nav.next(true) {
                NavigationOutcome::Select { queue_index, toast } => {
                    assert_eq!(toast, None);
                    assert_eq!(queue_index, expected_next);
                    assert_ne!(queue_index, cur);
                    cur = queue_index;
                    forward_history.push(queue_index);
                }
                other => panic!("unexpected outcome: {other:?}"),
            }
        }

        let mut prev_sequence = Vec::new();
        for _ in 0..50 {
            let expected_prev = nav.peek_prev().expect("peek_prev");
            assert_ne!(
                expected_prev, cur,
                "shuffle prev must never immediately repeat"
            );
            match nav.prev() {
                NavigationOutcome::Select { queue_index, toast } => {
                    assert_eq!(toast, None);
                    assert_eq!(queue_index, expected_prev);
                    assert_ne!(queue_index, cur);
                    cur = queue_index;
                    prev_sequence.push(queue_index);
                }
                other => panic!("unexpected outcome: {other:?}"),
            }
        }

        let reversed_forward: Vec<usize> = forward_history.iter().rev().skip(1).copied().collect();
        assert_ne!(
            prev_sequence, reversed_forward,
            "memoryless shuffle prev must not deterministically retrace next history"
        );
    }

    #[test]
    fn on_item_inserted_shifts_current_index_only_when_at_or_before_current() {
        let mut nav = QueueNavigator::new(9);
        nav.set_queue(5, Some(2));

        // Insert after current (index 3 > 2): current stays 2
        nav.on_item_inserted(3);
        assert_eq!(nav.len(), 6);
        assert_eq!(nav.current_index(), Some(2));

        // Insert at current (index 2 <= 2): current shifts to 3
        nav.on_item_inserted(2);
        assert_eq!(nav.len(), 7);
        assert_eq!(nav.current_index(), Some(3));

        // Insert before current (index 0 <= 3): current shifts to 4
        nav.on_item_inserted(0);
        assert_eq!(nav.len(), 8);
        assert_eq!(nav.current_index(), Some(4));
    }

    #[test]
    fn shuffle_slice_anchoring_first_keeps_anchor_and_preserves_elements() {
        let mut nav = QueueNavigator::new(12345);
        let mut items: Vec<i64> = (10..22).collect();
        let expected_set: HashSet<i64> = items.iter().copied().collect();

        nav.shuffle_slice_anchoring_first(&mut items, 5);
        assert_eq!(items[0], 15);
        let actual_set: HashSet<i64> = items.iter().copied().collect();
        assert_eq!(actual_set, expected_set);
    }

    #[test]
    fn shuffle_slice_all_preserves_elements_and_moves_first() {
        let mut nav = QueueNavigator::new(987654);
        let orig: Vec<i64> = (10..30).collect();
        let expected_set: HashSet<i64> = orig.iter().copied().collect();
        let mut moved_first = false;
        for _ in 0..8 {
            let mut items = orig.clone();
            nav.shuffle_slice_all(&mut items);
            assert_eq!(items.iter().copied().collect::<HashSet<_>>(), expected_set);
            if items[0] != orig[0] {
                moved_first = true;
            }
        }
        assert!(moved_first, "shuffle_slice_all should move index 0");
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
