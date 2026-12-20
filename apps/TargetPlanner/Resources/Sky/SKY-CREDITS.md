# Sky map data bundled with Target Planner

- `sky-stars.bin`: HYG Database v4.1 (David Nash, astronexus; https://codeberg.org/astronexus/hyg), CC BY-SA 4.0.
  Stars to visual magnitude 9, re-packed (tools/skymap/stars.py; format in that script). Shared under CC BY-SA 4.0.
- `sky-star-names.json`: the proper names of HYG v4.1 stars to magnitude 3 (map labels), from the same file and
  script, CC BY-SA 4.0.
- `sky-constellation-lines.json`, `sky-constellation-bounds.json`: d3-celestial by Olaf Frohn
  (https://github.com/ofrohn/d3-celestial), BSD 3-Clause, Copyright (c) 2015, Olaf Frohn. Right ascension converted
  to 0..360 degrees (tools/skymap/constellations.py).
- Emission tiles (downloaded, not bundled): Northern Sky Narrowband Survey DR0.2 by Stefan Ziegenbalg (simg.de),
  CC BY-NC-SA 4.0; see LICENSE-NSNS.txt on the sky tiles release. The packs (release skytiles-nsns-dr0.2-v2) are
  smoothed from the survey: each line's finest tiles were noise-reduced with a wavelet threshold measured from the
  data (tools/skymap/clean.py), and the coarser levels are means of the cleaned tiles. They are shared under the
  same licence. The Storage switch "Raw survey tiles" draws the survey's own unsmoothed tiles instead. The NSNS true colour photo layer is the same
  survey's DR0.2 "RGB continuum" tiles, fetched on demand from simg.de, same licence.
- Photo and dust tiles (fetched on demand from CDS, Strasbourg Astronomical Observatory, France, and cached; not
  bundled): this app uses the HiPS tiles served by CDS.
  - DSS2 colour: the Digitized Sky Surveys were produced at the Space Telescope Science Institute under U.S.
    Government grant NAG W-2166, from photographic data of the Oschin Schmidt Telescope on Palomar Mountain and the
    UK Schmidt Telescope. Coloured and tiled by CDS.
  - Pan-STARRS colour: Pan-STARRS1 DR1 (PS1 Science Consortium; the Institute for Astronomy, University of Hawaii,
    and partners). Colour tiles (z, z+g, g) by CDS.
  - Planck dust: based on observations obtained with Planck (http://www.esa.int/Planck), an ESA science mission
    with instruments and contributions directly funded by ESA Member States, NASA and Canada. HFI 353, 545 and
    857 GHz colour tiles from the Planck Legacy Archive, by CDS.
  - AKARI far-infrared: based on observations with AKARI, a JAXA project with the participation of ESA (FIS
    all-sky survey, Doi et al. 2015). Colour tiles (65, 90 and 140 micrometres) by CDS.
- Dark nebula outlines: Lynds, Catalogue of Dark Nebulae (1962), from the app's catalog.

## d3-celestial licence

Copyright (c) 2015, Olaf Frohn
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.