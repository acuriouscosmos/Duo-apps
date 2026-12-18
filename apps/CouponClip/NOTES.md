# CouponClip — notes (moved from CLAUDE.md 2026-12-17)

**CouponClip** (`io.github.acuriouscosmos.CouponClip`; App Store Connect name "CouponClipIt" because "CouponClip" was taken; started 2026-12-05) — photograph a receipt (VisionKit
document camera, or Photos); each decoded barcode = one coupon; text above it (to the previous coupon,
a dashed separator or a big gap) + digits/expiry below it are parsed into store, type, value, title,
expiry (`CouponParser`). Barcodes are redrawn (EAN-13/UPC-A, EAN-8, ITF, Code 39 hand-encoded;
Code 128, PDF417, QR via Core Image); other types (Aztec, Data Matrix, DataBar, UPC-E, GS1-128) show the
barcode cropped from the photo. SwiftData, on-device only. Review sheet before saving; list grouped by
store or type, Active vs Used & expired; register screen (white, full brightness, stays awake);
edit, mark used, share as image, expiry reminders (local notifications, N days before at a set hour).
Inner display: list and coupon split on the hinge (`HingeSplit`); compact: list pushes detail.
Build settings: Swift 6 + default MainActor isolation + approachable concurrency; analyzer, parser and
encoder types are `nonisolated`, analysis is `@concurrent`.
Status 2026-12-05: logic tests pass (parser cases, Vision decodes every redrawn type, synthetic
2-coupon receipt), simulator build clean; build 15.1 uploaded to TestFlight 2026-12-05. First real CVS receipt (3 coupons) read correctly
apart from titles repeating the value and "$3 off $3"; fixed in 17.1, with those lines as logic tests. Not yet
tested at a real register.
CVS coupon barcodes (decoded from Jake's receipt, 2026-12-05): plain Code 128 (]C0), 30 digits =
"41"/"42" + ExtraCare number + CPN# + value in cents; the 16 digits printed under the barcode are a
different code. The app redraws the encoded data and shows the printed number (`printedNumber`,
what a cashier keys in) under it; 18.1.
CVS policy (cvs.com coupon policy, checked 2026-12-05): "We cannot scan coupon barcodes directly from a
mobile device"; copied/scanned coupons are void. Coupons sent to the ExtraCare card apply automatically.
So at CVS the app is an organizer + expiry reminder (bring the paper, or send to card in the CVS app);
phone redemption may work at other stores (store policy varies). Register test at CVS cancelled.
Local survey 2026-12-05: Stop & Shop, Walmart, BJ's, Shaw's refuse phone-displayed coupons; Walgreens
only its own app; Target accepts its own mobile coupons; Aldi/Costco take no coupons.
**SHELVED 2026-12-05** (Jake): stores won't take phone coupons, so the core use case doesn't hold.
Kept as a working reference (receipt OCR + barcode decode/redraw, logic tests, hinge split). Last build 19.1.
Idea if revived: per-store "how to redeem here" note + "bring the receipt" in expiry reminders.
