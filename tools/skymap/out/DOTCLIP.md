**Dot clip build check: tests 1-3 FAIL on the build's order-5 tiles; sizes OVER (first download 624 MB, order 5 12.9 MB a region).**

# Dot clip acceptance tests (skytiles-nsns-dr0.2-v2)

Framework: https://claude.ai/artifact/QXPoc9CLT13Fbhqiqv4ULL (Build framework for option B). Rule and numbers: `tools/skymap/dotclip.py`; this report: `tools/skymap/dotclip_check.py build`.

## Tests 1-3: the build's own order-5 tiles of the five probe cells (floats before JPEG)

Test 1 = star stack peak after / random peak after (pass at most 1.5). Test 2 = median change of 64 px block means (pass under 1 R) and worst block. Test 3 = bright crests away from stars, median clipped / survey (pass 0.98 to 1.02) and 1st percentile.

| Field / line | Stars G16-17 | Star stack peak before → after (R) | Random peak after | Test 1 | After JPEG 60 | Test 2 median / worst (R) | Test 3 median / p1 | Changed % | Pass |
|---|---|---|---|---|---|---|---|---|---|
| veil/halpha | 10663 | 2.97 → 0.53 | 1.17 | 0.45 | 0.12 | -0.367 / -2.56 | 1.000 / 0.71 | 57.6 | yes |
| veil/oiii | 10663 | 0.47 → 0.14 | 0.23 | 0.63 | 0.41 | -0.380 / -1.98 | 0.592 / -0.03 | 30.7 | NO |
| veil/sii | 10663 | 3.70 → 0.57 | 0.75 | 0.75 | 0.34 | -0.835 / -2.71 | 0.883 / 0.03 | 34.0 | NO |
| sh2-240/halpha | 4693 | 5.18 → 0.63 | 1.37 | 0.46 | 0.03 | -0.216 / -0.41 | 1.000 / 0.63 | 57.3 | yes |
| sh2-240/oiii | 4693 | 0.47 → 0.13 | 0.33 | 0.41 | 0.24 | -0.132 / -0.26 | 1.000 / 0.36 | 50.0 | yes |
| sh2-240/sii | 4693 | 7.92 → 0.96 | 1.46 | 0.66 | 0.28 | -0.464 / -0.72 | 0.968 / 0.56 | 58.2 | NO |
| squid/halpha | 5427 | 4.31 → 0.88 | 1.56 | 0.56 | 0.00 | -0.125 / -0.33 | 1.000 / 0.87 | 43.6 | yes |
| squid/oiii | 5427 | 0.25 → 0.09 | 0.17 | 0.55 | 0.29 | -0.073 / -0.21 | 1.000 / 0.60 | 27.7 | yes |
| squid/sii | 5427 | 5.74 → 0.58 | 0.88 | 0.65 | 0.19 | -0.288 / -0.47 | 1.000 / 0.72 | 52.5 | yes |
| nan/halpha | 8200 | 5.23 → 4.12 | 7.79 | 0.53 | 0.24 | -0.096 / -1.61 | 1.000 / 0.90 | 17.5 | yes |
| nan/oiii | 8200 | 1.52 → 0.94 | 1.03 | 0.91 | 0.87 | -0.074 / -1.89 | 1.000 / 0.94 | 38.6 | yes |
| nan/sii | 8200 | 5.71 → 1.45 | 2.18 | 0.67 | 0.24 | -0.340 / -1.97 | 1.000 / 0.77 | 57.6 | yes |
| blank/halpha | 318 | 3.95 → 0.24 | 0.26 | 0.92 | 0.98 | -0.173 / -0.28 | 0.544 / 0.04 (no crests, not counted) | 14.2 | yes |
| blank/oiii | 318 | 0.25 → 0.10 | 0.17 | 0.60 | 0.76 | -0.102 / -0.18 | 0.553 / -0.00 (no crests, not counted) | 20.7 | yes |
| blank/sii | 318 | 3.79 → 0.31 | 0.37 | 0.83 | 0.69 | -0.146 / -0.29 | 0.632 / -0.01 (no crests, not counted) | 13.4 | yes |

## Tests 1-3 on the review's order-6 tiles (sandbox, `dotclip_check.py probe`)

App route (survey 8-bit values through the lookup table, each order-6 tile clipped alone with mirrored edges): NOT all pass. Pack route (order 5 as means of order 6, clipped on the cell): NOT all pass. Full numbers in `out/dotclip-probe.json`.

| Field / line | App route test 1 / 2 / 3 | Pack route test 1 / 2 / 3 | Lone-tile edge: max / median diff (R), % px differing |
|---|---|---|---|
| veil/halpha | 1.05 / -0.367 / 1.000 | 0.46 / -0.367 / 1.000 | 8.06 / 0.000, 20.4 % |
| veil/oiii | 1.40 / -0.246 / 1.000 | 0.62 / -0.380 / 0.592 | 8.93 / 0.000, 8.0 % |
| veil/sii | 2.10 / -0.632 / 1.000 | 0.75 / -0.835 / 0.883 | 18.02 / 0.000, 11.5 % |
| sh2-240/halpha | 1.28 / -0.181 / 1.000 | 0.47 / -0.215 / 1.000 | 15.16 / 0.000, 20.9 % |
| sh2-240/oiii | 0.87 / -0.089 / 1.000 | 0.41 / -0.131 / 1.000 | 4.82 / 0.000, 16.5 % |
| sh2-240/sii | 1.98 / -0.392 / 1.000 | 0.64 / -0.463 / 0.968 | 22.52 / 0.000, 21.4 % |
| squid/halpha | 1.08 / -0.144 / 1.000 | 0.57 / -0.127 / 1.000 | 7.25 / 0.000, 14.1 % |
| squid/oiii | 1.24 / -0.041 / 1.000 | 0.54 / -0.073 / 1.000 | 3.79 / 0.000, 7.8 % |
| squid/sii | 1.58 / -0.278 / 1.000 | 0.65 / -0.289 / 1.000 | 9.53 / 0.000, 14.2 % |
| nan/halpha | 0.75 / -0.194 / 1.000 | 0.57 / -0.096 / 1.000 | 73.99 / 0.000, 4.1 % |
| nan/oiii | 1.21 / -0.041 / 1.000 | 0.94 / -0.073 / 1.000 | 12.69 / 0.000, 12.0 % |
| nan/sii | 1.41 / -0.446 / 1.000 | 0.63 / -0.342 / 1.000 | 27.27 / 0.000, 21.3 % |
| blank/halpha | 4.80 / -0.147 / 1.000 | 0.90 / -0.173 / 0.544 | 2.77 / 0.000, 3.0 % |
| blank/oiii | 1.14 / -0.069 / 1.000 | 0.60 / -0.102 / 0.553 | 2.44 / 0.000, 4.8 % |
| blank/sii | 2.47 / -0.090 / 1.000 | 0.84 / -0.146 / 0.633 | 2.42 / 0.000, 2.9 % |

## Test 4

Swift `SpikeClip` against `PlannerCoreTests/Fixtures/sky/dotclip.json` within 0.001 R: `SkyDotClipTests` in the Mac CI run.

## Test 5: sizes

| | v2 (dots removed, JPEG 60) | v1 (JPEG 45) |
|---|---|---|
| First download (to order 5) | 623.7 MB | 174.8 MB |
| Order 5, all regions | 463 MB | 605 MB |
| Order 5, average a region (36 regions) | 12.9 MB | 16.8 MB |
| Largest order-5 region file | 18.4 MB | 25.8 MB |
| Everything to order 5 | 624 MB | 780 MB |

Limits: first download at most 250 MB, order 5 at most 25 MB a region on average: **over, stop and ask**.

## Guard list and clip numbers

Guard rule: catalog targets under 1 arcminute, and planetary nebulae under 2, get a disc 1.5 times their size across (at least 30 arcseconds radius) where the clip is off. 4068 targets fall in the built cells; 89,750 order-5 pixels guarded in all.

Pixels changed per line (median over regions): Hydrogen-alpha 29.3 %, Oxygen III 24.2 %, Sulfur II 20.4 %.
Clip time over all regions: 73 min. Order-5 tiles fetched (with neighbour margins): 10,884.
Hosts: www.simg.de 32,652 files, 31.9 GB.

Guarded targets (first 200): Abell1, Abell10, Abell12, Abell14, Abell16, Abell18, Abell19, Abell2, Abell20, Abell22, Abell4, Abell40, Abell41, Abell42, Abell43, Abell44, Abell46, Abell47, Abell48, Abell49, Abell51, Abell52, Abell53, Abell54, Abell55, Abell57, Abell58, Abell59, Abell60, Abell63, Abell65, Abell67, Abell68, Abell69, Abell70, Abell73, Abell78, Abell79, Abell8, Abell82, Abell83, Abell86, IC1001, IC1002, IC1004, IC1006, IC1007, IC1008, IC1008 NED01, IC1008 NED02, IC1009, IC1011, IC1013, IC1015 NED01, IC1015 NED02, IC1015 NED03, IC1018, IC1019, IC102, IC1021, IC1022, IC1025, IC103, IC1031, IC1032, IC1034, IC1036, IC1037, IC1038, IC1039, IC1040, IC1041, IC1043, IC1046, IC1047, IC1049, IC105, IC1050, IC1051, IC1053, IC1059, IC1061, IC1062, IC1063, IC1065, IC1068, IC1070, IC1072, IC1073, IC1074, IC1076, IC1078, IC1082, IC1083, IC1084, IC1085, IC1086, IC1087, IC1089, IC109, IC1094, IC1094 NED01, IC1094 NED02, IC1094 NED03, IC1095, IC1096, IC1097, IC1103, IC1105, IC1106, IC1107, IC1109, IC1113, IC1117, IC1119 NED01, IC1119 NED02, IC112, IC1120, IC1122, IC113, IC1130, IC1131, IC1134, IC1135, IC1136, IC1137, IC1139, IC1141, IC1144, IC1147, IC115, IC1155, IC1157, IC1159, IC116, IC1160, IC1161, IC1162, IC1163, IC1165, IC1165 NED01, IC1165 NED02, IC1166, IC1166 NED01, IC1166 NED02, IC1167, IC1170, IC1173, IC1177, IC118, IC1182, IC1185, IC1186, IC1187, IC1188, IC1188A, IC1188B, IC1189, IC1191, IC1191 NED01, IC1191 NED02, IC1192, IC1193, IC1194, IC1195, IC1198, IC12, IC120, IC1201, IC1204, IC1205, IC1212, IC1215, IC1216, IC1218, IC122, IC1223, IC1226, IC1229, IC123, IC1230, IC1235, IC1242, IC1248, IC1249, IC125, IC1250, IC1254, IC1255, IC1258, IC1259, IC1259 NED01, IC126, IC1260, IC1261 NED01, IC1261 NED02, IC1268, IC1277, IC128, IC1281 NED01

## Sheets

- `out/sheets/dotclip-veil.png`
- `out/sheets/dotclip-sh2-240.png`
- `out/sheets/dotclip-squid.png`
- `out/sheets/dotclip-nan.png`
- `out/sheets/dotclip-blank.png`
