**No setting passes every numeric test; see the fails below.**

# Cleaning probe (v2 packs)

Built 2026-12-20T15:08Z by `sky-tiles.yml` stage `clean-probe` (41 min). Method and pass marks: `tools/skymap/clean.py` and the framework doc. Sheets show the cell's order-6 data at 3x in face pixel order (not sky orientation).

## Hosts

| Host | Tiles | MB | MB/s (4 connections) |
|---|---|---|---|
| www.simg.de | 0 | 0.0 | 0.00 |
| dc.g-vo.org | 8 | 8.0 | 0.35 |

## Verdicts

| Setting | Thresholds | Rule | Support fill | Residual passes | Pass | Fails |
|---|---|---|---|---|---|---|
| spec | 4.0/3.5/3.0/3.0/3.0 | hard | off | 0 | no | blank halpha noise ratio 0.53 > 0.25; veil halpha flux 0.455 of blocks < 0.99; veil halpha bright mean 0.958; veil halpha filament width +511%; veil oiii flux 0.026 of blocks < 0.99; veil sii flux 0.035 of blocks < 0.99 … |
| spec-gentle | 3.5/3.0/2.5/2.5/2.5 | hard | off | 0 | no | blank halpha noise ratio 0.62 > 0.25; veil halpha flux 0.439 of blocks < 0.99; veil halpha bright mean 0.965; veil halpha filament width +257%; veil oiii flux 0.025 of blocks < 0.99; veil sii flux 0.028 of blocks < 0.99 … |
| support | 4.0/3.5/3.0/3.0/3.0 | hard | 2.0 | 2 | no | blank halpha noise ratio 0.70 > 0.25; blank oiii noise ratio 0.28 > 0.25; blank sii noise ratio 0.28 > 0.25; veil halpha flux 0.974 of blocks < 0.99; veil halpha bright mean 0.962; veil halpha filament width +386% … |
| support-gentle | 3.5/3.0/2.5/2.5/2.5 | hard | 2.0 | 2 | no | blank halpha noise ratio 0.76 > 0.25; blank oiii noise ratio 0.30 > 0.25; blank sii noise ratio 0.30 > 0.25; veil halpha flux 0.985 of blocks < 0.99; veil halpha bright mean 0.968; veil halpha filament width +161% … |
| smooth | 4.0/3.5/3.0/3.0/3.0 | garrote | 2.0 | 2 | no | blank halpha noise ratio 0.69 > 0.25; blank oiii noise ratio 0.27 > 0.25; blank sii noise ratio 0.27 > 0.25; veil halpha flux 0.965 of blocks < 0.99; veil halpha bright mean 0.962; veil halpha filament width +395% … |
| smooth-gentle | 3.5/3.0/2.5/2.5/2.5 | garrote | 2.0 | 2 | no | blank halpha noise ratio 0.76 > 0.25; blank oiii noise ratio 0.29 > 0.25; blank sii noise ratio 0.29 > 0.25; veil halpha flux 0.979 of blocks < 0.99; veil halpha bright mean 0.968; veil halpha filament width +179% … |

## Setting `spec`

| Field | Line | Noise ratio | Flux blocks passing | Worst block (R) | Bright mean | Width growth (median, p90) | Ridge px |
|---|---|---|---|---|---|---|---|
| veil | halpha | 0.069 | 0.455 | 6.995 | 0.958 | +511%, +1881% | 2199051 |
| veil | oiii | 0.351 | 0.026 | 1.411 | 0.982 | -1%, +7% | 493515 |
| veil | sii | 0.180 | 0.035 | 3.669 | 0.930 | +1%, +29% | 485473 |
| sh2-240 | halpha | 0.081 | 0.297 | 4.448 | 0.915 | +107%, +1485% | 1248535 |
| sh2-240 | oiii | 0.265 | 0.022 | 1.044 | 0.959 | -1%, +10% | 429934 |
| sh2-240 | sii | 0.237 | 0.021 | 5.024 | 0.921 | -1%, +11% | 459336 |
| squid | halpha | 0.059 | 0.477 | 12.058 | 0.962 | +480%, +1853% | 1668161 |
| squid | oiii | 0.285 | 0.185 | 0.402 | 0.972 | -1%, +6% | 353663 |
| squid | sii | 0.204 | 0.046 | 4.629 | 0.908 | -0%, +36% | 480908 |
| nan-sii | halpha | 0.085 | 0.587 | 51.668 | 0.993 | +380%, +1682% | 2996855 |
| nan-sii | oiii | 0.243 | 0.137 | 12.663 | 0.981 | +0%, +669% | 633151 |
| nan-sii | sii | 0.126 | 0.104 | 7.479 | 0.875 | +4%, +233% | 450736 |
| blank | halpha | 0.529 | 0.031 | 0.286 | 0.939 | -2%, +6% | 715099 |
| blank | oiii | 0.188 | 0.350 | 0.183 | 0.944 | -2%, +4% | 278730 |
| blank | sii | 0.187 | 0.042 | 0.310 | 0.944 | -3%, +3% | 264842 |

| Seam | Line | Across / inside | Offset (R) | Margin RMS diff (R) |
|---|---|---|---|---|
| same face | halpha | 1.00 | +0.092 | 0.652 |
| same face | oiii | 1.03 | +0.000 | 0.116 |
| same face | sii | 1.01 | +0.028 | 0.581 |
| across a face edge | halpha | 1.00 | +0.004 | 0.923 |
| across a face edge | oiii | 0.97 | -0.043 | 0.13 |
| across a face edge | sii | 1.00 | -0.033 | 0.681 |

## Setting `spec-gentle`

| Field | Line | Noise ratio | Flux blocks passing | Worst block (R) | Bright mean | Width growth (median, p90) | Ridge px |
|---|---|---|---|---|---|---|---|
| veil | halpha | 0.080 | 0.439 | 5.463 | 0.965 | +257%, +1639% | 2195143 |
| veil | oiii | 0.383 | 0.025 | 1.196 | 0.987 | -1%, +5% | 493759 |
| veil | sii | 0.211 | 0.028 | 3.418 | 0.952 | +1%, +20% | 487023 |
| sh2-240 | halpha | 0.096 | 0.268 | 3.901 | 0.933 | +46%, +1268% | 1248570 |
| sh2-240 | oiii | 0.285 | 0.018 | 0.950 | 0.972 | -1%, +8% | 430352 |
| sh2-240 | sii | 0.269 | 0.017 | 4.368 | 0.947 | -1%, +8% | 459915 |
| squid | halpha | 0.069 | 0.440 | 10.124 | 0.969 | +215%, +1604% | 1665159 |
| squid | oiii | 0.309 | 0.169 | 0.349 | 0.980 | -1%, +5% | 353876 |
| squid | sii | 0.234 | 0.037 | 3.605 | 0.935 | -0%, +23% | 481687 |
| nan-sii | halpha | 0.101 | 0.614 | 39.028 | 0.995 | +232%, +1471% | 2992919 |
| nan-sii | oiii | 0.261 | 0.125 | 12.141 | 0.985 | +0%, +513% | 633297 |
| nan-sii | sii | 0.153 | 0.090 | 7.542 | 0.905 | +3%, +87% | 452255 |
| blank | halpha | 0.617 | 0.028 | 0.277 | 0.956 | -2%, +5% | 715114 |
| blank | oiii | 0.207 | 0.267 | 0.166 | 0.960 | -2%, +3% | 278800 |
| blank | sii | 0.208 | 0.019 | 0.298 | 0.961 | -2%, +2% | 264862 |

| Seam | Line | Across / inside | Offset (R) | Margin RMS diff (R) |
|---|---|---|---|---|
| same face | halpha | 0.99 | +0.109 | 0.615 |
| same face | oiii | 1.23 | +0.004 | 0.113 |
| same face | sii | 1.01 | +0.039 | 0.563 |
| across a face edge | halpha | 1.00 | +0.051 | 0.857 |
| across a face edge | oiii | 1.00 | -0.040 | 0.132 |
| across a face edge | sii | 1.01 | -0.049 | 0.738 |

## Setting `support`

| Field | Line | Noise ratio | Flux blocks passing | Worst block (R) | Bright mean | Width growth (median, p90) | Ridge px |
|---|---|---|---|---|---|---|---|
| veil | halpha | 0.111 | 0.974 | 1.562 | 0.962 | +386%, +1403% | 2144647 |
| veil | oiii | 0.458 | 0.749 | 0.241 | 0.992 | -1%, +2% | 493497 |
| veil | sii | 0.253 | 0.480 | 0.710 | 0.966 | -0%, +13% | 485365 |
| sh2-240 | halpha | 0.123 | 0.911 | 1.060 | 0.938 | +54%, +1146% | 1233194 |
| sh2-240 | oiii | 0.373 | 0.885 | 0.238 | 0.982 | -1%, +3% | 430130 |
| sh2-240 | sii | 0.335 | 0.430 | 1.016 | 0.972 | -1%, +5% | 459533 |
| squid | halpha | 0.092 | 0.969 | 1.899 | 0.966 | +374%, +1415% | 1630054 |
| squid | oiii | 0.399 | 0.992 | 0.075 | 0.985 | -1%, +2% | 353624 |
| squid | sii | 0.288 | 0.701 | 1.021 | 0.954 | -0%, +16% | 480663 |
| nan-sii | halpha | 0.138 | 0.976 | 12.491 | 0.994 | +296%, +1235% | 2911160 |
| nan-sii | oiii | 0.326 | 0.801 | 3.673 | 0.990 | +0%, +510% | 628505 |
| nan-sii | sii | 0.187 | 0.685 | 2.201 | 0.924 | +1%, +198% | 450408 |
| blank | halpha | 0.700 | 0.967 | 0.074 | 0.975 | -2%, +1% | 715126 |
| blank | oiii | 0.275 | 1.000 | 0.051 | 0.981 | -1%, +2% | 278732 |
| blank | sii | 0.277 | 0.969 | 0.096 | 0.981 | -2%, +1% | 264847 |

| Seam | Line | Across / inside | Offset (R) | Margin RMS diff (R) |
|---|---|---|---|---|
| same face | halpha | 1.10 | +0.066 | 0.995 |
| same face | oiii | 1.11 | -0.002 | 0.12 |
| same face | sii | 1.23 | +0.006 | 0.82 |
| across a face edge | halpha | 0.93 | -0.014 | 1.525 |
| across a face edge | oiii | 1.05 | -0.025 | 0.156 |
| across a face edge | sii | 1.16 | -0.081 | 1.104 |

## Setting `support-gentle`

| Field | Line | Noise ratio | Flux blocks passing | Worst block (R) | Bright mean | Width growth (median, p90) | Ridge px |
|---|---|---|---|---|---|---|---|
| veil | halpha | 0.125 | 0.985 | 1.412 | 0.968 | +161%, +1206% | 2157487 |
| veil | oiii | 0.481 | 0.799 | 0.215 | 0.995 | -0%, +2% | 493771 |
| veil | sii | 0.283 | 0.487 | 0.549 | 0.979 | -0%, +9% | 487039 |
| sh2-240 | halpha | 0.143 | 0.932 | 0.876 | 0.953 | +18%, +971% | 1237973 |
| sh2-240 | oiii | 0.388 | 0.916 | 0.164 | 0.989 | -0%, +3% | 430546 |
| sh2-240 | sii | 0.363 | 0.457 | 0.741 | 0.984 | -0%, +4% | 460116 |
| squid | halpha | 0.108 | 0.979 | 1.787 | 0.973 | +132%, +1211% | 1637386 |
| squid | oiii | 0.417 | 0.997 | 0.068 | 0.990 | -0%, +1% | 353873 |
| squid | sii | 0.317 | 0.721 | 0.855 | 0.970 | -0%, +10% | 481761 |
| nan-sii | halpha | 0.159 | 0.984 | 9.011 | 0.995 | +171%, +1075% | 2928251 |
| nan-sii | oiii | 0.348 | 0.821 | 2.766 | 0.993 | +0%, +401% | 630010 |
| nan-sii | sii | 0.219 | 0.708 | 2.127 | 0.947 | +1%, +58% | 452237 |
| blank | halpha | 0.763 | 0.978 | 0.069 | 0.982 | -1%, +1% | 715128 |
| blank | oiii | 0.297 | 1.000 | 0.048 | 0.987 | -1%, +2% | 278800 |
| blank | sii | 0.302 | 0.977 | 0.087 | 0.987 | -1%, +1% | 264860 |

| Seam | Line | Across / inside | Offset (R) | Margin RMS diff (R) |
|---|---|---|---|---|
| same face | halpha | 1.26 | +0.172 | 0.961 |
| same face | oiii | 1.46 | +0.002 | 0.121 |
| same face | sii | 1.23 | +0.001 | 0.752 |
| across a face edge | halpha | 1.09 | +0.013 | 1.302 |
| across a face edge | oiii | 1.08 | -0.036 | 0.176 |
| across a face edge | sii | 1.65 | -0.104 | 1.02 |

## Setting `smooth`

| Field | Line | Noise ratio | Flux blocks passing | Worst block (R) | Bright mean | Width growth (median, p90) | Ridge px |
|---|---|---|---|---|---|---|---|
| veil | halpha | 0.107 | 0.965 | 1.664 | 0.962 | +395%, +1400% | 2144440 |
| veil | oiii | 0.459 | 0.730 | 0.236 | 0.991 | -1%, +2% | 493521 |
| veil | sii | 0.243 | 0.414 | 0.749 | 0.964 | -0%, +14% | 485457 |
| sh2-240 | halpha | 0.119 | 0.892 | 1.192 | 0.935 | +61%, +1143% | 1233271 |
| sh2-240 | oiii | 0.375 | 0.864 | 0.261 | 0.979 | -1%, +3% | 430187 |
| sh2-240 | sii | 0.329 | 0.378 | 1.436 | 0.967 | -1%, +5% | 459591 |
| squid | halpha | 0.088 | 0.961 | 1.950 | 0.966 | +382%, +1412% | 1630228 |
| squid | oiii | 0.400 | 0.990 | 0.074 | 0.984 | -1%, +2% | 353650 |
| squid | sii | 0.282 | 0.635 | 1.113 | 0.950 | -0%, +18% | 480879 |
| nan-sii | halpha | 0.133 | 0.973 | 12.314 | 0.994 | +301%, +1228% | 2910772 |
| nan-sii | oiii | 0.324 | 0.783 | 3.816 | 0.990 | -0%, +510% | 628881 |
| nan-sii | sii | 0.179 | 0.625 | 2.264 | 0.921 | +1%, +212% | 450732 |
| blank | halpha | 0.692 | 0.947 | 0.082 | 0.972 | -2%, +1% | 715125 |
| blank | oiii | 0.269 | 0.999 | 0.052 | 0.979 | -2%, +2% | 278732 |
| blank | sii | 0.270 | 0.941 | 0.105 | 0.979 | -2%, +1% | 264849 |

| Seam | Line | Across / inside | Offset (R) | Margin RMS diff (R) |
|---|---|---|---|---|
| same face | halpha | 1.05 | +0.079 | 0.757 |
| same face | oiii | 1.02 | -0.002 | 0.09 |
| same face | sii | 1.28 | +0.006 | 0.665 |
| across a face edge | halpha | 0.94 | -0.013 | 1.19 |
| across a face edge | oiii | 1.03 | -0.024 | 0.125 |
| across a face edge | sii | 1.14 | -0.077 | 0.908 |

## Setting `smooth-gentle`

| Field | Line | Noise ratio | Flux blocks passing | Worst block (R) | Bright mean | Width growth (median, p90) | Ridge px |
|---|---|---|---|---|---|---|---|
| veil | halpha | 0.118 | 0.979 | 1.515 | 0.968 | +179%, +1203% | 2156976 |
| veil | oiii | 0.480 | 0.790 | 0.207 | 0.994 | -0%, +1% | 493795 |
| veil | sii | 0.270 | 0.422 | 0.618 | 0.977 | -0%, +10% | 487133 |
| sh2-240 | halpha | 0.136 | 0.914 | 0.878 | 0.950 | +21%, +967% | 1238349 |
| sh2-240 | oiii | 0.391 | 0.900 | 0.198 | 0.986 | -1%, +2% | 430601 |
| sh2-240 | sii | 0.355 | 0.394 | 0.863 | 0.980 | -1%, +4% | 460157 |
| squid | halpha | 0.101 | 0.972 | 1.838 | 0.972 | +148%, +1207% | 1637649 |
| squid | oiii | 0.419 | 0.995 | 0.068 | 0.988 | -1%, +1% | 353923 |
| squid | sii | 0.309 | 0.662 | 0.937 | 0.967 | -0%, +11% | 481937 |
| nan-sii | halpha | 0.150 | 0.982 | 10.415 | 0.995 | +180%, +1068% | 2928267 |
| nan-sii | oiii | 0.343 | 0.814 | 2.871 | 0.992 | -0%, +406% | 630610 |
| nan-sii | sii | 0.209 | 0.646 | 2.197 | 0.943 | +1%, +68% | 452553 |
| blank | halpha | 0.755 | 0.963 | 0.074 | 0.981 | -2%, +1% | 715129 |
| blank | oiii | 0.291 | 1.000 | 0.051 | 0.986 | -1%, +2% | 278802 |
| blank | sii | 0.295 | 0.953 | 0.097 | 0.987 | -1%, +1% | 264861 |

| Seam | Line | Across / inside | Offset (R) | Margin RMS diff (R) |
|---|---|---|---|---|
| same face | halpha | 1.14 | +0.163 | 0.7 |
| same face | oiii | 1.25 | -0.000 | 0.087 |
| same face | sii | 1.16 | +0.005 | 0.596 |
| across a face edge | halpha | 1.01 | +0.011 | 0.987 |
| across a face edge | oiii | 0.97 | -0.030 | 0.134 |
| across a face edge | sii | 1.32 | -0.099 | 0.831 |

Survey seams before cleaning (reference):

- same face: halpha 0.94, oiii 1.01, sii 1.01
- across a face edge: halpha 0.85, oiii 0.80, sii 0.83

## JPEG

Setting `smooth`. Passing = codec error under half the survey noise (what cleaning removed); the next column uses Phase A's neighbour-difference noise instead.

| Quality | Tile-lines passing | Passing (Phase A noise) | Median score | KB order 6 | KB order 5 | KB order 4 | KB order 3 | First download MB | Order 6 MB |
|---|---|---|---|---|---|---|---|---|---|
| 70 | 0.040 | 0.000 | 1.48 | 65.9 | 83.7 | 85.8 | 77.1 | 228 | 2051 |
| 75 | 0.067 | 0.000 | 1.31 | 74.0 | 95.2 | 98.6 | 88.8 | 262 | 2303 |
| 80 | 0.089 | 0.000 | 1.17 | 86.7 | 113.3 | 118.9 | 107.8 | 316 | 2699 |
| 85 | 0.124 | 0.000 | 0.99 | 104.1 | 138.3 | 146.8 | 134.6 | 392 | 3239 |
| 88 | 0.182 | 0.004 | 0.87 | 120.5 | 161.6 | 172.6 | 159.8 | 461 | 3751 |
| 90 | 0.218 | 0.018 | 0.76 | 134.9 | 181.4 | 194.6 | 181.5 | 521 | 4198 |
| 92 | 0.293 | 0.071 | 0.66 | 149.7 | 202.2 | 217.7 | 204.1 | 584 | 4660 |

Setting `support`. Passing = codec error under half the survey noise (what cleaning removed); the next column uses Phase A's neighbour-difference noise instead.

| Quality | Tile-lines passing | Passing (Phase A noise) | Median score | KB order 6 | KB order 5 | KB order 4 | KB order 3 | First download MB | Order 6 MB |
|---|---|---|---|---|---|---|---|---|---|
| 70 | 0.036 | 0.000 | 1.48 | 67.4 | 85.6 | 87.9 | 78.3 | 233 | 2099 |
| 75 | 0.058 | 0.000 | 1.33 | 75.7 | 97.2 | 100.9 | 90.3 | 267 | 2357 |
| 80 | 0.076 | 0.000 | 1.23 | 88.7 | 115.4 | 121.5 | 109.6 | 323 | 2760 |
| 85 | 0.107 | 0.000 | 1.03 | 106.4 | 140.7 | 149.8 | 136.8 | 399 | 3313 |
| 88 | 0.164 | 0.004 | 0.89 | 123.3 | 164.3 | 175.8 | 162.3 | 470 | 3836 |
| 90 | 0.213 | 0.013 | 0.77 | 137.9 | 184.3 | 198.0 | 184.3 | 530 | 4292 |
| 92 | 0.271 | 0.062 | 0.67 | 153.1 | 205.3 | 221.3 | 206.9 | 593 | 4766 |

## Sheets

![veil](sheets/clean-veil.png)
![sh2-240](sheets/clean-sh2-240.png)
![squid](sheets/clean-squid.png)
![nan-sii](sheets/clean-nan-sii.png)
![blank](sheets/clean-blank.png)
