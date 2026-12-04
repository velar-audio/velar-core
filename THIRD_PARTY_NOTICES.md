# Third-Party Notices

Velar Core is licensed under the GNU General Public License, version 3 or later (see `LICENSE`).
It contains a small part that comes from another project under a GPL-compatible license.

## libebur128

- **Used in**: `Sources/CEngine/loudness.c`, function `design()` – design and constants of the
  K-weighting filter (ITU-R BS.1770) for any sample rate. The same constants are used in
  `Sources/CEngine/levelmatch.c`.
- **Project**: libebur128, https://github.com/jiixyj/libebur128
- **License**: MIT

```
Copyright (c) 2011 Jan Kokemüller

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## Published methods (no code taken, listed for credit)

- Robert Bristow-Johnson, "Audio EQ Cookbook" – biquad formulas (`eq.c`, `xover.c`)
- Martin Vicanek, "Matched Second Order Digital Filters" – equalizer design (`eq.c`)
- ITU-R BS.1770-4 and EBU R 128 / EBU Tech 3341 – loudness measurement and its test cases
  (`loudness.c`, `Tests/test_loudness.c`)
- Paul Kellet – pink noise filter used to generate test signals (`Tests/test_levelmatch.c`)
