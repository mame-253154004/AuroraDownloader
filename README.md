# AuroraDownloader

AuroraDownloader, **Windows / Android / iOS** hedefli, gizlilik ve güvenlik odaklı, Flutter + Rust tabanlı açık kaynak bir indirme yöneticisidir.

> Bu bootstrap aşamasında sosyal medya extractor'ları, DRM/erişim kontrolü aşma, cookie theft veya yetkisiz erişim özellikleri **yoktur**.

## Amaç
- Yerel-first (serverless) indirme deneyimi
- Flutter UI + Rust çekirdek mimarisi
- HTTP(S) dosyaları için Flutter uygulamasında indirme, ilerleme, iptal ve kalıcı geçmiş
- Rust çekirdeğinde ayrıca güvenli URL politikası, dosya güvenliği ve test edilebilir modüler tasarım

## Tehdit modeli özeti
Bu sürümde aşağıdaki risklere ilk katman koruma eklenmiştir:
- Zararlı URL şemaları (`file:`, `data:`, `ftp:` vb.)
- Localhost / loopback / private / link-local / reserved IP hedefleri
- Güvensiz dosya adları ve path traversal denemeleri
- Sınırsız redirect ve dosya boyutu riskleri için konfigürasyon modeli

Flutter indirme servisi DNS sonuçlarını doğrular ve gerçek soket bağlantısını
doğrulanmış adrese sabitler; proxy bağlantıları kapalıdır. Rust çekirdeğine bu
DNS/anti-rebinding korumasının eklenmesi hâlâ planlanmaktadır.

## Kapsam dışı özellikler
- DRM bypass
- CAPTCHA bypass
- Cookie/session theft
- Unauthorized/private content access
- Platform koruması aşma

## Repository yapısı
- `apps/flutter_app/`: Yerel dosya kaydı, HTTP(S) indirme, geçmiş, iptal ve paylaşma içeren Flutter uygulaması
- `rust/core/`: Rust çekirdeği (model, URL policy, downloader, bellek ve SQLite storage)
- `docs/`: bridge ve platform notları

Flutter uygulaması şu anda indirme işini yerel Dart `HttpClient` servisiyle yürütür. Rust SQLite deposu ve indirme motoru ayrı çekirdek bileşenleridir; Flutter-Rust native bridge henüz uygulama başlangıcına bağlanmamıştır.

## Kurulum
### Gereksinimler
- Rust (stable)
- Flutter SDK (yerel geliştirme için)

### Rust
```bash
cargo fmt --all
cargo check --workspace
cargo test --workspace
```

### Flutter (SDK kuruluysa)
```bash
cd apps/flutter_app
flutter pub get
dart format lib
flutter analyze
flutter test
flutter build apk --debug
```

## Geliştirme komutları
- Rust CI adımları: `fmt`, `check`, `test`
- Flutter CI adımları: `format`, `analyze`, `test` (SDK yoksa açıkça skip edilir)

## Mimari
- UI katmanı doğrudan native detaylara bağlı değildir.
- Flutter tarafında servis/bridge sözleşmesi:
  - `apps/flutter_app/lib/core/services/download_service.dart`
  - `apps/flutter_app/lib/core/services/bridge_download_service.dart`
  - `apps/flutter_app/lib/core/services/rust_bridge_contract.dart`
- Rust tarafında domain modeller ve güvenlik katmanı:
  - `rust/core/src/models.rs`
  - `rust/core/src/security/url_policy.rs`
- Rust servis/manager katmanı:
  - `rust/core/src/download/manager.rs`
  - `rust/core/src/api/service.rs`
- Kalıcı depolama:
  - `rust/core/src/storage/mod.rs` (`SqliteDownloadRepository`, schema migrations)
- Downloader prototipi:
  - `rust/core/src/download/engine.rs`
  - `.part` geçici dosya + güvenli dosya adı sanitization + cancellation token + retry/timeout + max size

## Yol haritası (sıralı)
1. FRB gerçek kod üretimi ve native library packaging
2. Android foreground service entegrasyonu
3. iOS URLSession background download entegrasyonu
4. [x] Rust çekirdeğinde SQLite kalıcı storage ve schema versioning
5. Güvenli pause/resume ve mobilde arka plan indirme
6. Flutter-Rust bridge ve native library packaging

## Testler
- URL policy birim testleri
- Dosya adı sanitization/path traversal testleri
- Model JSON serialization testleri
- Downloader integration testi (yerel TCP test sunucusu)
- DownloadManager lifecycle testleri (enqueue/start/cancel/terminal state)

## Lisans
Bu repo `LICENSE` dosyasındaki lisans ile dağıtılır.

## Katkı
Bkz. `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`.
