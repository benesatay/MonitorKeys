# MonitorKeys

Harici monitörün parlaklığını ve sesini klavye tuşlarıyla, DDC/CI üzerinden ayarlayan
küçük bir macOS menü çubuğu uygulaması.

## Uyumluluk
- Apple Silicon işlemcili Mac, macOS 14 veya üstü
- DDC/CI destekleyen harici monitör (monitörün kendi menüsünde DDC/CI açık olmalı)
- Ses için monitörün DDC ile ses kontrolünü de desteklemesi gerekir
- Bazı HDMI çıkışları, adaptörler ve dock'lar DDC komutlarını iletmeyebilir

Menüde "yanit veren: 1" ya da daha fazlası yazıyorsa monitör destekleniyor demektir.

## Tuşlar
- Ses artır / azalt / sessiz: monitörün sesi
- Parlaklık tuşları (klavyede varsa): monitörün parlaklığı
- Parlaklık kısayolu: varsayılanı Ctrl + Option + Yukarı / Aşağı ok

Kısayollar menü çubuğundaki simgeye tıklanınca açılan menüde görünür. Parlaklık kısayolunu
değiştirmek için menüde "Degistir..." seçilir ve yeni tuş kombinasyonuna basılır (Esc: iptal).
Tek başına harf tuşu kabul edilmez; Ctrl/Option/Cmd/Shift ile birlikte ya da bir F tuşu seçilmelidir.

Parlaklık tuşu olmayan klavyelerde, klavyenin kendi uygulamasıyla (örneğin Logitech için
Logi Options+) bir tuşa bu kısayolu atamak mümkündür.

Birden çok harici monitör varsa hepsi birlikte ayarlanır. Dizüstü Mac'lerde tuşlar, imleç dahili
ekrandayken de harici monitörü ayarlar. Evrensel Denetim ile imleç başka bir Mac'e geçtiğinde
tuşlara dokunulmaz.

## Derleme ve kurulum
```
./build.sh
cp -R build/MonitorKeys.app /Applications/
```
Derlemek için Xcode ya da komut satırı araçları gerekir.
İlk açılışta Sistem Ayarları > Gizlilik ve Güvenlik altında **Erişilebilirlik** ve **Girdi İzleme**
listelerine MonitorKeys eklenmeli. Uygulama geçici (ad-hoc) imzalandığı için her yeni derlemede
izinlerin yeniden verilmesi gerekebilir.

## Teknik notlar
- DDC, `DCPAVServiceProxy` / `IOAVService` (özel API) üzerinden yapılır.
- Birden çok harici bağlantı kaydı olabilir; uygulama hepsini dener, yanıt verenleri kullanır.
- Bazı monitörler tek komuta yanıt vermediği için her komut iki kez gönderilir.
- Parlaklık VCP 0x10, ses 0x62, sessiz 0x8D.

## Uyarı
- Apple'ın belgelenmemiş (özel) API'lerini kullanır; bir macOS güncellemesi sonrasında çalışmayabilir.
- Az sayıda cihazda denendi; DDC/CI desteği monitörden monitöre değişir.
- Tuşları yakalayabilmek için klavye olaylarını dinler. Diske yalnızca seçilen kısayolları kaydeder, internete hiçbir şey göndermez.

## Lisans
[MIT](LICENSE)
