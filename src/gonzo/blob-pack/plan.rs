// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The range planner: which byte ranges of one pack to fetch for a set of
//! wanted entries.

use bytes::Bytes;

use crate::error::{Error, Result};
use crate::format::Location;

/// How eagerly to merge.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PlanConfig {
    /// The largest gap between two wanted entries that one range spans,
    /// fetching the unwanted bytes between them. Default 256 KiB, about
    /// what a GET's latency would transfer.
    pub max_gap: u64,
    /// The longest range, except that an entry longer than this gets a
    /// range of its own. Default 32 MiB.
    pub max_range: u64,
}

impl Default for PlanConfig {
    fn default() -> Self {
        PlanConfig {
            max_gap: 256 * 1024,
            max_range: 32 * 1024 * 1024,
        }
    }
}

/// The stored bytes of one wanted entry.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct Span {
    pub offset: u64,
    pub len: u64,
}

impl Span {
    /// Where the span ends, saturating at 2^64 - 1 for spans [`plan`]
    /// refuses because they end past it.
    pub fn end(&self) -> u64 {
        self.offset.saturating_add(self.len)
    }
}

impl From<&Location> for Span {
    fn from(location: &Location) -> Self {
        Span {
            offset: location.offset,
            len: location.stored_len,
        }
    }
}

/// One range to fetch, and the wanted entries it serves.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FetchRange {
    pub start: u64,
    pub end: u64,
    /// Indices into the spans given to [`plan`], in offset order.
    pub entries: Vec<usize>,
}

impl FetchRange {
    pub fn len(&self) -> u64 {
        self.end - self.start
    }

    pub fn is_empty(&self) -> bool {
        self.end == self.start
    }

    /// The bytes of `span` within `fetched`, the bytes of this range,
    /// without a copy.
    pub fn slice(&self, fetched: &Bytes, span: Span) -> Result<Bytes> {
        if fetched.len() as u64 != self.len() {
            return Err(Error::Truncated {
                needed: self.len(),
                got: fetched.len() as u64,
            });
        }
        if span.offset < self.start || span.end() > self.end {
            return Err(Error::invalid(format!(
                "{span:?} is outside the range {}..{}",
                self.start, self.end
            )));
        }
        let start = (span.offset - self.start) as usize;
        Ok(fetched.slice(start..start + span.len as usize))
    }
}

/// The ranges to fetch.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Plan {
    /// Disjoint, in offset order.
    pub ranges: Vec<FetchRange>,
    /// Wanted entries of no stored bytes (empty blobs), which need no fetch.
    pub empty: Vec<usize>,
}

/// Plan the fetches for `spans`, the stored bytes of entries wanted from
/// one pack, in any order.
///
/// Every span index appears in exactly one range, or in `empty`. Each
/// range starts at its first entry and ends at its last; consecutive
/// entries in a range are at most `max_gap` apart, and a range is at most
/// `max_range` long unless it is one entry (with any duplicates of it).
/// Merging is greedy in offset order, so no range could have absorbed the
/// next one's first entry.
///
/// Identical spans (an entry wanted twice) share a fetch. Spans that
/// overlap otherwise cannot both be entries of one pack, and are refused.
pub fn plan(spans: &[Span], config: &PlanConfig) -> Result<Plan> {
    if config.max_range == 0 {
        return Err(Error::invalid("max_range must be at least 1"));
    }
    let mut order = Vec::with_capacity(spans.len());
    let mut planned = Plan::default();
    for (index, span) in spans.iter().enumerate() {
        if span.offset.checked_add(span.len).is_none() {
            return Err(Error::invalid(format!("{span:?} ends past 2^64")));
        }
        if span.len == 0 {
            planned.empty.push(index);
        } else {
            order.push(index);
        }
    }
    order.sort_unstable_by_key(|&i| (spans[i], i));

    let mut current: Option<FetchRange> = None;
    let mut last: Option<Span> = None;
    for index in order {
        let span = spans[index];
        if let (Some(range), Some(prev)) = (&mut current, last) {
            if span == prev {
                range.entries.push(index);
                continue;
            }
            if span.offset < prev.end() {
                return Err(Error::invalid(format!(
                    "{span:?} overlaps {prev:?}, so they are not entries of one pack"
                )));
            }
            if span.offset - range.end <= config.max_gap
                && span.end() - range.start <= config.max_range
            {
                range.end = span.end();
                range.entries.push(index);
                last = Some(span);
                continue;
            }
        }
        if let Some(done) = current.take() {
            planned.ranges.push(done);
        }
        current = Some(FetchRange {
            start: span.offset,
            end: span.end(),
            entries: vec![index],
        });
        last = Some(span);
    }
    planned.ranges.extend(current);
    Ok(planned)
}
