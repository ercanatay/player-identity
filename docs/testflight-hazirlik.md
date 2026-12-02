# TestFlight Hazırlık Durumu (iOS Companion)

> **Durum (2 Aralık 2026, akşam): iOS tarafı rafa kaldırıldı.** Uygulama App Store'da yayınlanmayacak. TestFlight adımı da şimdilik yapılmayacak; ileride gerekirse bu belgedeki adımlar kullanılacak. Aşağıdaki "Engel" satırları o tarihteki durumu anlatır.

Bu belge, `PlayerIdentityCompanion` iOS uygulamasının TestFlight'a yüklenmeden önceki durumunu ve kalan adımları özetler. Son güncelleme: 2 Aralık 2026.

## Durum

| Konu | Durum | Ayrıntı |
|---|---|---|
| Uygulama ikonu | Tamam | `PlayerIdentityCompanion/Assets.xcassets/AppIcon.appiconset/icon_1024.png` (1024×1024, alfa yok, lacivert #283347 zemin, kimlik kartı/kalkan motifi macOS ikonuyla aynı). `project.yml`: `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon`. Üretilen .app içinde `CFBundleIconName = AppIcon` ve `Assets.car` mevcut. |
| Ekip ve imza ayarları | Tamam | Her iki iOS hedefinde (`PlayerIdentityCompanion`, `PlayerIdentityCompanionWidget`): `DEVELOPMENT_TEAM: GJ3Y762WQ9`, `CODE_SIGN_STYLE: Automatic`, `CODE_SIGN_IDENTITY: "Apple Development"`, `CODE_SIGN_INJECT_BASE_ENTITLEMENTS: NO`. |
| App Group | Tamam | `group.tr.ercanatay.playeridentity.companion` portalda mevcut. |
| Widget bundle ID | Tamam | `tr.ercanatay.playeridentity.companion.widget` portalda oluşturuldu (ASC id `ZJ63VY5ZLJ`), `APP_GROUPS` yetkisi açık. |
| Release cihaz derlemesi (imzasız) | Tamam | `BUILD SUCCEEDED` (komut aşağıda "Doğrulama" bölümünde). |
| Apple Distribution sertifikası | Kuruldu (2 Aralık 2026) | Sertifika portalda zaten vardı (ASC id MNQ39S2MM5, bitiş 2027-11-19). Özel anahtarı bu Mac'te değildi; proje arşivindeki anahtar ve sertifika dosyalarından yeniden p12 üretilip login keychain'e aktarıldı. Artık "security find-identity -v -p codesigning" çıktısında "Apple Distribution: Rigicon, Inc. (GJ3Y762WQ9)" görünüyor. Yeni sertifika OLUŞTURULMADI. |
| Widget otomatik imza/profil | Engel | `-allowProvisioningUpdates` "Authentication failed" (Adım 1). |
| App Store Connect kaydı | Yapılmadı | Adım 2. |
| Gizlilik etiketi | Yapılmadı | Cevap belli: "Data Not Collected" (Adım 3). |
| Ekran görüntüleri | Yapılmadı | iPhone 6.9" ve 6.5" (Adım 4). |
| Sürüm numaraları | Tamam | `MARKETING_VERSION 1.0`, `CURRENT_PROJECT_VERSION 1`. |

**Kök neden notu (imza):** Proje düzeyindeki `CODE_SIGN_IDENTITY: "-"` (macOS için ad-hoc) iOS hedeflerine sızıyordu; iOS hedeflerinde açıkça `"Apple Development"` ile ezildi.

## Kalan adımlar

1. **Widget için provisioning profili.**
   `xcodebuild -allowProvisioningUpdates` widget için "Authentication failed" veriyor; ana uygulamanın profili oluşuyor, widget'ınki oluşmuyor.
   - Geçici çözüm: profili ASC API ile elle üret: `POST /v1/profiles` (tip `IOS_APP_DEVELOPMENT` veya `IOS_APP_STORE`). Development profili `devices` ilişkisini zorunlu kılar. Üretilen profili `~/Library/MobileDevice/Provisioning Profiles/` altına kopyala.
   - Kalıcı çözüm: Xcode GUI'de `PlayerIdentityCompanionWidget` hedefinde Signing & Capabilities → "Automatically manage signing" aç, **App Groups** yeteneğini ekle ve `group.tr.ercanatay.playeridentity.companion` grubunu seç.

2. **App Store Connect uygulama kaydı.**
   `POST /v1/apps` (veya App Store Connect → Apps → "+" → New App). Bundle ID: ana uygulamanın companion bundle ID'si; SKU ve birincil dil kullanıcı tarafından belirlenir.

3. **Gizlilik etiketi ve uyumluluk.**
   Kodda telemetry, analytics veya üçüncü taraf SDK yok; yalnızca yerel ağda A2S_INFO sorgusu ve yerel snapshot dosyası kullanılıyor. App Store Connect → App Privacy → **"Data Not Collected"** seç.
   - `NSLocalNetworkUsageDescription` Info.plist'te tanımlı.
   - `ITSAppUsesNonExemptEncryption = false` tanımlı.

4. **Ekran görüntüleri.**
   iPhone 6.9" ve 6.5" için gerekli görüntüleri simülatörden üret ve App Store Connect'e yükle:
   ```sh
   xcrun simctl io booted screenshot ekran.png
   ```

5. **Arşivle ve yükle** (1. adım bittikten sonra).
   ```sh
   xcodebuild -scheme PlayerIdentityCompanion -configuration Release \
     -destination 'generic/platform=iOS' -archivePath build/Companion.xcarchive archive
   xcodebuild -exportArchive -archivePath build/Companion.xcarchive \
     -exportOptionsPlist ExportOptions.plist -exportPath build/export
   ```
   `ExportOptions.plist` içinde `method: app-store-connect` ve `teamID: GJ3Y762WQ9` olmalı. IPA'yı Xcode Organizer veya `xcrun altool --upload-app` ile yükle. Her yeni yüklemede `CURRENT_PROJECT_VERSION` artırılmalı.

6. **Kendi iPhone'una doğrudan kurulum (App Store Connect gerekmez).**
   Geliştirme profili yeterli; cihaz `00008150-000608DC023A401C` portalda kayıtlı. Yol:
   ```sh
   xcodebuild -project PlayerIdentity.xcodeproj -scheme PlayerIdentityCompanion \
     -destination 'id=00008150-000608DC023A401C' -allowProvisioningUpdates build
   xcrun devicectl device install app --device 00008150-000608DC023A401C <yol>/PlayerIdentityCompanion.app
   ```

## Doğrulama

Release cihaz derlemesi (imzasız) başarıyla geçti:

```sh
xcodebuild -scheme PlayerIdentityCompanion -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
# ** BUILD SUCCEEDED **
```

İkon doğrulaması: üretilen .app içinde `CFBundleIconName = AppIcon` ve `Assets.car` bulunuyor.

Dağıtım imzası kontrolü (sertifika kurulumu sonrası):

```sh
security find-identity -v -p codesigning | grep "Apple Distribution"
```

## 2 Aralık 2026'da kurulan, rafa kaldırılan varlıklar

- `Apple Distribution: Rigicon, Inc. (GJ3Y762WQ9)` kimliği login keychain'de (p12 proje arşivinden yeniden üretildi, parolası yerelde saklanıyor).
- İki App Store tipi provisioning profili: `~/Library/MobileDevice/Provisioning Profiles/PlayerIdentity Companion App Store.mobileprovision` ve `... Widget App Store.mobileprovision`. Gerekmezse silinebilir; yeniden üretimi belgedeki ASC API adımıyla yapılır.
- Widget bundle ID `tr.ercanatay.playeridentity.companion.widget` (ASC id `ZJ63VY5ZLJ`) ve `APP_GROUPS` yetkisi portalda açık.
- iOS uygulama ikonu ve `project.yml` imza ayarları depoda (commit edilmedi).
- Simülatör doğrulaması: iOS 27.2 runtime kurulu, iPhone 18 Pro simülatörü çalışıyor, 4 ekran görüntüsü `~/Downloads/player-identity-ios/` altında.
