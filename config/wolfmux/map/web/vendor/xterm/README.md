# xterm.js browser distribution

- xterm.js 5.5.0, published as @xterm/xterm, MIT, see XTERM-LICENSE.
- Fit addon 0.10.0, published as @xterm/addon-fit, MIT, see FIT-LICENSE.

The panel imports them from the local Map server when Terminal first opens.

The xterm.js bundle has one change. Its DOM row factory receives the renderer's
configured document (`this._document`) in place of the global `document`. The
Map renderer uses that document to apply xterm's color styles through CSSOM
under the existing content security policy. The other vendored files are the
original distributions.

The upstream `package/lib/xterm.js` SHA-256 is
`1f991ac3b4b283ebf96e60ae23a00a52765dd3a2e46fa6fdda9f1aab032f7495`.
`SHA256SUMS` records the shipped bundle and the other vendored files. To
reproduce the patch from this directory with the pinned npm tarball:

```sh
tar -xOf xterm-xterm-5.5.0.tgz package/lib/xterm.js |
  node ../../ui/dev/patch-xterm.mjs > xterm-candidate.js
cmp xterm-candidate.js xterm.js
node --test ../../ui/dev/patch-xterm.test.mjs
```
