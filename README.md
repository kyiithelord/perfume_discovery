# Scently

English Flutter perfume discovery prototype for Android and web. The discovery screens follow Airbnb's layout: a sticky pill search bar with a category row, horizontal rails with a "Title →" heading and ‹ › pager buttons, square listing cards with a white pill badge and a dark heart on the photo, and — on desktop — a three-part search pill (What / When / Budget) that collapses to a compact "Any scent · Any occasion · Any budget" pill once you scroll. On phones the category pills sit under the search bar, the scent families form a "Destinations for you" style rail, and navigation moves to a bottom bar.

## Run

```bash
flutter pub get
flutter run

# Preview in Chrome when no Android SDK is installed:
flutter run -d chrome
```

The bundled six perfume records are **demo content**. They contain no verified shops, prices, stock, or contact links. Sample budget filtering and quiz recommendations therefore return no purchasable results until a live catalog is connected.

## Live catalog

Provide an HTTPS endpoint returning a JSON array and build with:

```bash
flutter run --dart-define=CATALOG_URL=https://example.com/catalog.json
```

Example item:

```json
{
  "id": "pear",
  "published": true,
  "brand": "JO MALONE LONDON",
  "name": "English Pear & Freesia",
  "family": "Floral",
  "occasion": "Everyday",
  "description": "English scent description",
  "descriptionEn": "English scent description",
  "notes": ["Pear", "Freesia", "Patchouli"],
  "color": "ffe3e6d9",
  "images": ["https://example.com/photo-1.jpg", "https://example.com/photo-2.jpg"],
  "offers": [
    {
      "shop": "Verified shop name",
      "size": "2 ml",
      "price": 12000,
      "available": true,
      "published": true,
      "confirmed": "2026-12-11",
      "channel": "Messenger",
      "contact": "https://m.me/example"
    }
  ]
}
```

The app hides unpublished perfumes and offers. The catalog endpoint must be protected by an authenticated admin publishing system; a public JSON file alone does **not** provide restricted admin access. Use server-side validation and a review workflow before allowing shop updates to appear. Confirm image rights, translations, prices, availability, dates, and contact links before publishing.

## Scope implemented

- Brand/name search and family, occasion, and available sample budget filters
- Four-question scent quiz with up to three matches and reasons for each match
- Perfume details with notes and per-shop offers
- Shop link opening with contact-copy fallback
- Local wishlist (server-synced when the API is configured) and editable/deletable private tasting notes
- User accounts (register/login) via the API; sample requests, wishlist and reviews follow the account
- Sample request lifecycle: request → shop confirms → shop marks completed → customer reviews (reviews require a completed request); customers can cancel pending/confirmed requests
- Normalized database v2 (users/shops/perfumes/offers/requests/reviews/wishlist) with automatic v1 migration; see [ARCHITECTURE.md](ARCHITECTURE.md)
- Live catalog refresh from an HTTPS feed
- Two-image swipe gallery on the first demo perfume and an image on the quiz landing screen; generated test images are illustrative, not product photography
- Local admin demo for scent category add/edit/delete and wording edits for the four Find My Scent questions

The admin demo is under **About → Open admin demo**. Its changes are local to the current device or browser. Category edits reassign affected perfumes locally. The four quiz question roles stay fixed because the recommendation logic depends on them; category edits change the scent choices in the quiz.

## Before public release

Set up restricted admin publishing, source 30 approved perfume records and two verified partner shops, provide actual licensed perfume images, add a support address and privacy notice, and test slow networks, stock updates, contact links, and the full customer flow on Android devices. No analytics are collected in this prototype.

## Database နှင့် Sample Request

Flutter app က database ကို Python API ကတစ်ဆင့် ချိတ်ပါတယ်။ Python 3.10 နှင့်အထက် ရှိရင် package ထပ်သွင်းစရာမလိုပါ။ အောက်ပါ command တွေကို project root မှာ run ပါ။

```bash
python3 backend/server.py import backend/demo_catalog.json
python3 backend/server.py serve
```

အခြား terminal တစ်ခုမှာ Chrome နဲ့ Flutter ကို ဖွင့်ပါ။

```bash
flutter run -d chrome --web-port=8080 --dart-define=SCENTLY_API_URL=http://127.0.0.1:8787
```

Android emulator မှာ local API ကို `http://10.0.2.2:8787` နဲ့ ခေါ်နိုင်ပါတယ်။ Local HTTP အတွက် debug manifest ကို သုံးပါတယ်။ ဖုန်းအစစ်နှင့် release build တွေအတွက် ရောက်နိုင်တဲ့ HTTPS URL ကို သုံးပါ။

**English Pear & Freesia → Request sample** မှာ စမ်းသပ် contact တစ်ခုနဲ့ request ပို့နိုင်ပါတယ်။ **About → My sample requests** မှာ status ပြန်ကြည့်နိုင်ပါတယ်။ ပထမဆုံး status က Pending ဖြစ်ပါတယ်။ Demo Sample Shop က စမ်းသပ်ဒေတာဖြစ်ပါတယ်။

ဆိုင်တာဝန်ခံက server terminal မှာ request စာရင်းကို ကြည့်ပြီး အခြေအနေ ပြောင်းနိုင်ပါတယ်။

```bash
python3 backend/server.py requests
python3 backend/server.py status REQUEST_ID confirmed
```

`declined` နဲ့ `cancelled` ကိုလည်း သုံးနိုင်ပါတယ်။ Catalog ပြင်ဖို့ JSON မှာ လိုအပ်တာတွေပြင်ပြီး import ပြန်လုပ်ပါ။ Perfume နဲ့ offer တိုင်းမှာ တည်ငြိမ်တဲ့ `id` ရှိရပါမယ်။ Import လုပ်တာက catalog တစ်ခုလုံးကို အစားထိုးပြီး ယခင် request တွေကို သိမ်းထားပါတယ်။

Request history ကို app ထည့်ထားတဲ့ device သို့မဟုတ် browser ကနေ ကြည့်နိုင်ပါတယ်။ App data ဖျက်ရင် history ဝင်ကြည့်နိုင်တဲ့ key ပျောက်နိုင်ပါတယ်။ Payment နှင့် ဆိုင်သို့ အလိုအလျောက် notification မပါသေးပါ။ User account ကို API ဖြင့် register/login လုပ်နိုင်ပြီး request/wishlist/review ကို account အောက်မှာ သိမ်းနိုင်ပါတယ် (ARCHITECTURE.md ကိုကြည့်ပါ)။ Public release မလုပ်ခင် verified shop ဒေတာ၊ HTTPS hosting၊ request rate limits နဲ့ contact ဒေတာကို ကာကွယ်ဖို့ server access ကို သတ်မှတ်ပါ။

## Shop Dashboard

ဆိုင်အတွက် access key ထုတ်ရန် project root မှာ run ပါ။

```bash
python3 backend/server.py shop-key "Demo Sample Shop"
```

ဒီ command က key အသစ်ထုတ်ပြီး အရင် key ကို ပိတ်လိုက်ပါတယ်။ Output ကို ဆိုင်တာဝန်ခံကိုသာ ပေးပါ။ ဆိုင်နာမည်က catalog ရဲ့ offer မှာ ရေးထားတဲ့ `shop` နဲ့ အတိအကျ ကိုက်ရပါမယ်။ ဆိုင်တစ်ဆိုင်စီအတွက် catalog မှာ သီးသန့်နာမည် သုံးပါ။

Backend အဟောင်း run နေရင် ရပ်ပြီး `python3 backend/server.py serve` နဲ့ ပြန်ဖွင့်ပါ။ Flutter မှာ **About → Shop dashboard** ကိုဖွင့်ပြီး key နဲ့ **Sign in** လုပ်ပါ။ **Pending** request တွေကို **Confirm** သို့မဟုတ် **Decline** လုပ်နိုင်ပါတယ်။ Customer က **My sample requests → Refresh** မှာ ပြောင်းထားတဲ့ status ကို ကြည့်နိုင်ပါတယ်။

UI ထဲမှာပဲ **Shop dashboard → Shop account → New shop? Create a shop account** နဲ့ register လုပ်ရင် shop access key ကို တစ်ကြိမ် copy ရနိုင်ပြီး dashboard ထဲ တန်းရောက်သွားပါမယ်။ Register လုပ်ထားတဲ့ shop account ရဲ့ email/password နဲ့လည်း sign in လုပ်နိုင်ပါတယ်။

Shop dashboard မှာပဲ **My products** tab နဲ့ product အသစ်ဖန်တီး (Draft) → offer ထည့် → Publish လုပ်နိုင်ပြီး completed request တွေမှာ requester ကို review ရေးနိုင်ပါတယ်။ Product photos ကို **Upload photo** ခလုတ်နဲ့ file ရွေးပြီး တိုက်ရိုက် upload လုပ်နိုင်ပါတယ် (5 MB အထိ PNG/JPEG/WebP/GIF)။ Customer ရဲ့ My sample requests page ကို Airbnb Trips ပုံစံ (All/Upcoming/Past tabs + timeline) အဖြစ် design ပြန်လုပ်ထားပါတယ်။

## Tests

```bash
python3 -m unittest discover -s backend/tests -t backend -v
flutter analyze && flutter test
# သို့မဟုတ် နှစ်ခုလုံးကို တစ်ပြိုင်တည်း run ရန်:
./scripts/test_all.sh
./scripts/dev.sh   # backend စတင်ရန် (ပထမဆုံး run မှာ demo catalog import လုပ်ပါတယ်)
```

## Release preparation

See [RELEASE.md](RELEASE.md) for production setup, verified catalog data, shop approvals, account deletion, notification delivery, backups, and Android signing. Local development uses `backend/requirements.txt` for image processing.
