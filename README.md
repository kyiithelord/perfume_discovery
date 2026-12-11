# Scently

Burmese/English Flutter perfume discovery prototype for Android and web. The interface uses warm paper tones, botanical green, simple bottle illustrations, and familiar bottom navigation.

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
  "occasion": "နေ့စဉ်",
  "description": "မြန်မာလို အနံ့ဖော်ပြချက်",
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
- Four-question scent quiz with up to three matches and Burmese/English reasons
- Perfume details with notes and per-shop offers
- Shop link opening with contact-copy fallback
- Local wishlist and editable/deletable private tasting notes
- Live catalog refresh from an HTTPS feed
- Burmese/English switch, saved on the device
- Two-image swipe gallery on the first demo perfume and an image on the quiz landing screen; generated test images are illustrative, not product photography
- Local admin demo for scent category add/edit/delete and wording edits for the four Find My Scent questions in both languages

The admin demo is under **About → Open admin demo**. Its changes are local to the current device or browser. Category edits reassign affected perfumes locally. The four quiz question roles stay fixed because the recommendation logic depends on them; category edits change the scent choices in the quiz.

## Before public release

Set up restricted admin publishing, source 30 approved perfume records and two verified partner shops, provide actual licensed perfume images, add a support address and privacy notice, and test Burmese rendering, slow networks, stock updates, contact links, and the full customer flow on Android devices. No analytics are collected in this prototype.
