# Changelog

## 1.0.1

- Preserve intrinsic aspect ratio for `cover`, `contain`, `fitWidth`,
  `fitHeight`, `scaleDown`, and default display decode targets while keeping
  exact independent dimensions for `fill` and avoiding decode upscaling.
- Defer unresolved owned `PixaImage` work through one shared coordinator per
  `ScrollPosition`, cancel pending non-keep-alive loads during high-velocity
  scrolling, and resume mounted items when scrolling settles.
- Prevent cancelled pipeline work from remaining eligible for in-flight
  coalescing, avoiding stale request reuse during rapid cancel/restart cycles.

## 1.0.0

- Initial public release of the Pixa core Flutter image loading package.
- Includes `PixaImage`, `PixaProvider`, `PixaRequest`, controller APIs,
  cache/prefetch primitives, diagnostics, plugin contracts, and the packaged
  Rust-backed Native Assets runtime source.
- Links 64-bit Android Native Assets for native 16 KB page-size support.
