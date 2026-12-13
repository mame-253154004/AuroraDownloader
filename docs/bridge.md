# Flutter ↔ Rust Bridge durumu

Flutter uygulaması şu anda kendi `FileDownloadService` Dart servisini
kullanır; uygulama açılışında Rust kütüphanesi çağrılmaz. Rust çekirdeği,
bağımsız bir kütüphane olarak test edilir ve `flutter_rust_bridge` entegrasyonu
sonraki aşamadır.

## Neden bu yaklaşım?
- Tip güvenli API sözleşmesi
- Rust async fonksiyonlarını Flutter tarafında güvenli çağırma
- Platformlar arası tutarlı interface

## Hazırlık sözleşmesi
- Dart: `apps/flutter_app/lib/core/services/rust_bridge_contract.dart`
- Dart adapter: `apps/flutter_app/lib/core/services/bridge_download_service.dart`
- Rust: `rust/core/src/api/mod.rs`
- Rust service: `rust/core/src/api/service.rs`

Hazırlık sözleşmesindeki operasyonlar:
- `createDownload`
- `cancelDownload`
- `listDownloads`

`BridgeDownloadService` uygulamanın aktif servisi değildir. Gerçek FRB
binding'leri üretildiğinde ve native kütüphane paketlendiğinde, bu adapter
`FileDownloadService` yerine bağlanabilir.

## Bağımlılık sürüm yaklaşımı
- Rust crate bağımlılıkları `rust/core/Cargo.toml` içinde açık sürümlerle pinlenmiştir.
- Flutter tarafında `flutter_lints` sürümü pinlenmiştir.
- `flutter_rust_bridge` henüz eklenmedi; FRB kod üretimi gerçek native entegrasyon adımında eklenecek.
