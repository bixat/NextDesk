# Click-accuracy benchmark, 23 Dec 2026

`click_benchmark.py`, 62 valid targets in Calculator, Font Book, Dictionary and
Digital Color Meter on macOS (two runs; the second run's Calculator section was
dropped because another app came to the front partway through, which broke it
for every approach equally). A hit is a point inside the element's frame as
reported by the accessibility tree.

| Approach | Hits | Median time per lookup | Cost per 1,000 lookups |
|---|---|---|---|
| NextDesk (accessibility tree, then Qwen3-VL) | 61/62 (98%) | 0.04 s | $0.00 |
| Claude Opus 5.6, screenshot only | 61/62 (98%) | 2.35 s | $6.30 |
| Claude Sonnet 5.6, screenshot only | 59/62 (95%) | 1.79 s | $3.19 |
| Qwen3-VL 235B, screenshot only | 45/62 (73%) | 2.33 s | $0.28 |

NextDesk answered 61 of 62 from the accessibility tree, with no model call.

Caveats:
- The right answers come from the accessibility tree that NextDesk reads, so on
  standard apps it is close to exact by design. That is the advantage measured.
- For custom-drawn apps (no accessibility tree), compare the screenshot-only
  rows: Qwen3-VL, NextDesk's fallback, is well behind Claude. It usually
  answers "not found" for icon-only buttons named by their tooltip.
- Screenshot-only models were asked with a plain prompt, not Anthropic's
  computer-use tool, and saw a 1280-pixel-wide screenshot.
