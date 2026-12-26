# Changelog

## 0.1.0 (not released yet)

- First version: `Delta`, `AttributeMap`, `Op` and `OpIterator` of quill-delta 5.1.0, with its fast-diff
  1.3.0 text diff, embed handlers and UTF-16 lengths. Results match quill-delta's byte for byte
  (about 200,000 random calls checked before the first release).
- Ruby extras: Symbol keys accepted (they become Strings), `Enumerable` over the ops, `to_h`, `to_json`,
  `Delta.from_json` (keeps lone surrogates as JavaScript does) and `==`.
