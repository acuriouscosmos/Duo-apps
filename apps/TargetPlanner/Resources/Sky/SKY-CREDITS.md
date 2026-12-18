# Sky map data bundled with Target Planner

- `sky-stars.bin`: HYG Database v4.1 (David Nash, astronexus; https://codeberg.org/astronexus/hyg), CC BY-SA 4.0.
  Stars to visual magnitude 9, re-packed (tools/skymap/stars.py; format in that script). Shared under CC BY-SA 4.0.
- `sky-star-names.json`: the proper names of HYG v4.1 stars to magnitude 3 (map labels), from the same file and
  script, CC BY-SA 4.0.
- `sky-constellation-lines.json`, `sky-constellation-bounds.json`: d3-celestial by Olaf Frohn
  (https://github.com/ofrohn/d3-celestial), BSD 3-Clause, Copyright (c) 2015, Olaf Frohn. Right ascension converted
  to 0..360 degrees (tools/skymap/constellations.py).
- Emission tiles (downloaded, not bundled): Northern Sky Narrowband Survey DR0.2 by Stefan Ziegenbalg (simg.de),
  CC BY-NC-SA 4.0; see LICENSE-NSNS.txt on the sky tiles release.

## d3-celestial licence

Copyright (c) 2015, Olaf Frohn
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.