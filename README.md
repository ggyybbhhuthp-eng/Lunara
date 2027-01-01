# LUNARA — Premium Regl Takvimi

Flutter kaynak projesi. Arayüz, kullanıcının gönderdiği üç ekranlı pastel pembe/lila regl uygulaması görseli referans alınarak yeniden düzenlenmiştir.

## Ekranlar
- **Cycle:** Gün özeti, döngü grafiği, Cycle / Save day kartları ve sonraki regl tahmini.
- **Calendar:** Aylık takvimler, kayıtlı regl günleri ve tahmini günler.
- **Symptoms:** Kanama yoğunluğu, ruh hâli ve belirti seçimleri; dairesel gün görünümü.
- **Reports:** Döngü geçmişi, ortalama döngü ve sonraki regl tahmini.
- Alt menüde ortada büyük `+` ile regl kaydı ekleme.

## Çalıştırma
```bash
flutter create . --platforms=android
flutter pub get
flutter run
```

## APK
```bash
flutter build apk --release
```
APK çıktısı: `build/app/outputs/flutter-apk/app-release.apk`

GitHub Actions workflow'u `.github/workflows/android.yml` altında bulunur. Depoya yükleyip Actions sekmesinden çalıştırarak APK artifact'ini alabilirsin.

## Tahmin hakkında
Son regl başlangıç tarihleri arasındaki döngüler değerlendirilir; yakın tarihli döngülere daha fazla ağırlık verilir ve uç değerlerin etkisi sınırlandırılır. Tahmin aralığı ve uygulama içi güven göstergesi sunulur. Bu algoritma klinik olarak doğrulanmış değildir; regl tahminleri kesin değildir ve doğum kontrol amacıyla kullanılmamalıdır.

## Veri
Regl kayıtları `shared_preferences` ile cihazda yerel olarak saklanır. Bu sürümde bulut senkronizasyonu yoktur.
