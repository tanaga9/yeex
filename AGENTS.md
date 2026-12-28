# YeeX development guidelines

- Prefer simple, predictable behavior. Some redundant work is acceptable when it keeps failure handling straightforward.
- Keep checks that protect the user's files, including replacement checks and recovery paths.
- Reuse existing threads and queues. Be especially cautious about increasing the number of threads. Avoid adding state variables, locks, or asynchronous tasks without a concrete need.
- Before optimizing, reproduce the problem or measure its impact. Keep changes focused and cover the affected behavior with regression tests.
