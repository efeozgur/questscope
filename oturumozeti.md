# QuestScope – Oturum Özeti

Bir sonraki oturumda bu dosyayı oku ve kaldığımız yerden devam et.
Proje: WoW Classic "Forever" (Interface 16001, Lua 5.1) eklentisi. Kullanıcı Türkçe konuşuyor; yanıtlar Türkçe.

## Kurallar
- Saf Lua 5.1, `local addonName, QS = ...`, sıfır `_G` sızıntısı. Veri dinamik, placeholder yok.
- Yerelleştirme: Türkçe kaynak metinler anahtardır. Yeni metinler `Locales/enUS.lua` ve `Locales/trTR.lua` içine eklenir; eksik anahtar anahtarın kendisine düşer.
- Lua yorumlayıcısı yok. `pip`/`npm install` kullanıcı izin sistemi tarafından reddediliyor. Kod elle gözden geçirilir; oyunda doğrulama kullanıcıdan istenir (`/reload`, `/console scriptErrors 1`).
- Ortam tuzakları: bash heredoc ters eğik çizgileri yutar (yolları `Interface\\Icons` gibi yazarken Python betiğini **Write aracıyla** dosyaya yaz ya da `chr(92)` kullan). Dosyalar CRLF/LF karışık: Python'da `newline=''` ile oku, satır sonunu algıla.
- **OzgurX markası eklendi (kullanıcı onayladı).** `Core/Brand.lua` (`QS.Brand:Badge()/Signature()`), TOC'ta `Title: |cff8b7cf6[OX]|r QuestScope`, `Author/X-Brand: OzgurX`, Hub başlığında `[OX]` rozeti, Ayarlar sol altında imza. **Logo görseli yok:** evdeki `C:\Users\ahmet\Desktop\QuestLineage\Brand.lua` ve `Media/ozgurx.tga` dosyaları iş bilgisayarında yoktu, rozet metin tabanlı. Evde `Media/ozgurx.tga` varsa rozet görsele çevrilebilir.
- İş bilgisayarında `luaparse` (npm) çalışıyor; denetim betikleri scratchpad'de (`audit.js`, `toccheck.js`), repoda yok. Evde de kurulabiliyorsa `npm i luaparse` ile sözdizimi/global sızıntı denetimi yapılabilir.

## Mimari (kısa)
- `QS.Events`, `QS.Runner` (CoroutineRunner, FIFO kuyruk; görev başına `budget` seçeneği eklendi, varsayılan 0,45 ms; büyük dizinlere 3–5 ms), `QS.QuestieAdapter`, `QS.ChainDB`, `QS.ZoneIndex`, `QS.ZoneStats`, `QS.QuestPoints`, `QS.Geo`, modüller (WaypointArrow, Chronicle, Atlas, MapCanvas, NpcFinder…).
- `UI/MainHub.lua`: ana pencere (`/qs`). Sayfa kaydı `Hub:RegisterPage(key, def)`; `def` alanları: `build`, `onShow`, `hideSearch`, `hideFooter`, `parchment`, `placeholder`, `onSearchChanged`, `infoTitle`, `info`.
- Sağ dış kenarda dikey ikon rayı (tüm sekmeler + konum sıfırlama). Üstte ince başlık: ortada `Bölge   Seviye N`, sağda (i) ve X, solda madalyon.
- İki zemin: koyu Blizzard çerçevesi (varsayılan) ve yırtık kenarlı parşömen (`def.parchment = true`; doku `Media/parchment.tga`, `Media/` altında, `mkparch.py` ile üretildi; betik scratchpad'de, repoda yok).
- Parşömen kullanan sekmeler: **Bölge (atlas)**, **NPC'ler (npcs)**, **Zincirler (chains)**, **Rehber (guide = Chronicle gömülü)**. Diğerleri (Zindanlar, Eşyalar, Roadmap, Ayarlar) koyu başlatıcı sayfalar.

## Bu oturumda yapılanlar
1. **Gear/Upgrades sekmesi eklendi sonra tamamen kaldırıldı** (QuestonForever'ın GearFinder'ını okuyordu; kullanıcı gereksiz buldu). Dosya, TOC satırı, Hub ikonu ve 35 yerelleştirme anahtarı silindi.
2. **Yavaş dizinler**: Zone/NPC sekmeleri her oturumda "hazırlanıyor" diyordu. Runner'a görev başına bütçe eklendi; ZoneIndex/ChainDB/NpcFinder dizinleri 5 ms. NPC dizini artık zincir değerlendirmesi bittikten sonra başlıyor (`QS_CHAINDB_UPDATED "evaluated"`), 45 sn güvenlik zamanlayıcısı var. İndeks hâlâ her girişte bellekte kuruluyor (kalıcı önbellek yapılmadı; ihtiyaç olursa SavedVariables'a sürüm anahtarıyla kaydet).
3. **Zincir dizini hatası düzeltildi**: `ChainDatabase.lua` aşama 5'te bağlantısız düğüm `find(uf,id)` ile nil dönüyordu ("table index is nil"). Artık atlanıyor. Runner görev hatalarını sohbete yazıyor, `/qs perf` çıktısı `son hata:` gösteriyor.
4. **Bölge (Atlas) sayfası yeniden tasarlandı**: parşömen zemin, 3 sütun, V-kesimli flama + madalyon, harita (dışarıda başlık ve 5 düğme, kenar vignette), Now bölümü (3 düğme tek hap içinde), Who has quests (PlayerModel portre kartları, sayılar kare dışında), sağda Plan/Rewards/New in Forever/Quest Chains (büyük harf başlık, kırmızı vurgu çizgisi, sağda `[+]/[-]` kutusu, zincir ikonu halka içinde). Kullanıcı isteğiyle **`!`/`?` simgelerinde ve harita pinlerinde çerçeve/parlama yok**.
5. **Parşömen penceresi**: doku üretildi, köşeler yuvarlatıldı, kenar dalgası dokunun sınırından 12 px içeride bitiyor (düz kesim kalmasın). Başlık şeridi Bölge'de yok, yazı koyu mürekkep.
6. **NPC'ler ve Zincirler sekmeleri parşömene geçirildi** (kartlar açık parşömen, kırmızı seçili kenar).
7. **WaypointArrow** katmanı `DIALOG` yapıldı (Hub arkasında kalıyordu).
8. **Chronicle, Hub Rehber sekmesine gömüldü** (`Chronicle:BuildPage`, `buildWindow(host)`, `embedded` bayrağı, renkler parşömene uyarlandı). `/qs chronicle` artık Hub'ı Rehber'de açıyor/kapatıyor. `Hub:GetActiveTab()` eklendi.
9. `ZoneStats` NPC kartlarına `avail`/`ready` sayaçları eklendi.

## İş bilgisayarı oturumu (evden sonra)
1. **Frames.xml hatası:** `enableMouseWheel` XML özniteliği tanınmıyordu; kaldırıldı, tekerlek `scrollSetup` içinde `EnableMouseWheel(true)` ile Lua'dan açılıyor.
2. **Dokü yolu hatası:** `MainHub.lua`, `AtlasView.lua`, `Components.lua` içinde 9 satırda tek ters eğik çizgi (`"Interface\Icons\..."`) vardı; Lua 5.1 bunu yutar, yol bozulur. `\\` yapıldı (madalyon portresi/halka, bilgi düğmesi, arama simgesi/temizle, kaydırıcı tutamacı). Yeni dosya yazarken dikkat: Windows araçlarıyla yazarken yollar her zaman `\\`.
3. **OzgurX markası** eklendi (yukarıya bak).
4. **Tracker (Modules/Tracker.lua) tasarımı, "Klasik Blizzard" yönü:**
   - Pencere: kalın DialogBox yerine ince altın tooltip çerçevesi. `Components.lua` panel rolü artık pencere başına `frame.qsWindowSpec(theme)` ve `frame.qsMetrics` geçersiz kılmayı destekliyor (yalnızca blizzard temasında).
   - Bölge başlığı: klasik `UI-PlusButton/MinusButton` simgesi, altın `UI-QuestLogTitleHighlight` hover vurgusu; başlık/satır fontu `GameFontNormal`; ilerleme çubuklarına Tooltip-Border kenarlığı; alt bant altın çizgili, kısayol bandı **yalnızca oyun kolu bağlıyken** (`C_GamePad.IsEnabled`) görünür; başlık sayacı altın (≥%90 dolu kırmızı).
   - Kullanıcı ilk sürümü "karmaşık, yeni oyuncu anlamaz" buldu. **Varsayılan görünüm sadeleştirildi.** Varsayılan: bölge başlığı + görevler (zorluk renkli) + hedefler (+ sayılabilirlerde bar) + hazırsa yeşil "Teslim:" satırı. Satırdaki harita simgesi kaldırıldı.
   - `showDetails` ayarı (varsayılan **kapalı**, filtre menüsünde "Ayrıntıları göster (yüzde, teslim NPC'si, ödüller)"): görev yüzdesi + ince ilerleme şeridi, bölge `hazır/toplam` sayacı + ölçer, soluk teslim NPC'si satırı, ödül satırı (XP/altın/eşya). Hedeflerde madde işareti/onay işareti.
   - Doğrulanmadı. Kullanıcı hâlâ tasarımdan memnun olmayabilir; ekran görüntüsü isteyip somut şikâyete göre düzelt.

## Yapılmayanlar / bilinen eksikler
- **Hiçbir şey oyunda doğrulanmadı** (yorumlayıcı yok). Kullanıcı Bölge, NPC, Zincirler sayfalarını görüp geri bildirim verdi; **Rehber (Chronicle gömülü) henüz görülmedi** – ilk iş bunun çalıştığını doğrula.
- Rehber sayfasında ilerleme çubuğu (`CreateAnimatedProgressBar`) ve kaydırma çubuğu koyu temalı kalıyor; parşömene uydurulabilir.
- Üstteki Hub arama kutusu koyu stilde (Bölge'de gizli, NPC/Zincirler'de görünür).
- Sol listenin sağ altındaki gri kare düğmeler (kaydırma çubuğu okları) parşömende koyu duruyor.
- `Explored: %` ve harita alan daireleri yok (veri yok). Rehber dışındaki sekmelerde koyu çerçeve devam ediyor.
- OzgurX logo görseli (`Media/ozgurx.tga`) yok; rozet metin.
- Takipçi tasarımı oyunda doğrulanmadı; hover/`+/-` dokularının Classic'te var olup olmadığı belirsiz.
- Eski bağımsız Chronicle penceresi kodu geri dönüş olarak duruyor; ölü kod temizlenebilir.
- Kullanıcı bölgeyle ilgili açık sorun söylemedi; QuestonForever bazı karakterlerde kapalı (Atlas'taki "New in Forever" bölümü ona bağlı).

## Sonraki adımlar (öneri sırası)
1. Rehber sekmesini oyunda doğrulat; hata varsa düzelt.
2. Kalan parşömen/koyu tutarsızlıkları (arama kutusu, ilerleme çubuğu, kaydırma okları).
3. Takipçi tasarımını oyunda gör, kullanıcının somut şikâyetine göre düzelt (ekran görüntüsü iste). Evdeki `ozgurx.tga` ile rozeti görsele çevir.
4. QuestScope ile QuestonForever'ın örtüşen parçalarını (Chains, ok, NPC) karşılaştırma önerisi bekliyor (kullanıcı seçim yapmadı).
5. Gerekirse kalıcı dizin önbelleği.

## Yararlı komutlar
`/qs` Hub, `/qs perf` kuyruk durumu + son hata, `/qs debug`, `/qs chronicle`, `/qs arrow [clear|lock|reset|to N]`, `/qs locale en|tr`, `/console scriptErrors 1`.

## Oturum 3 özeti (takipçi, hedef kartı, Chronicle, harita)
Yapılanlar (hepsi oyunda doğrulanmadı; katlama düğmeleri hariç, onu kullanıcı doğruladı):
- **Takipçi**: zincir zaman çizgisi (mevcut adım ayrı simge), görevler arası elmas ayraç, aktif görev için sakin mor sol şerit + hafif gradyan (altın/mavi/krem/mor zemin ve nabız animasyonu reddedildi), yön oku aktif göreve döner, görev başına katlama düğmesi.
- **Hedef kartı** (kalıcı parşömen "WANTED" tarzı, takipçinin yanına yapışır): 3D yaratık portresi, 4 tip (poster/wide/compact/minimal), temalar, boyut/portre yüksekliği/taraf/3D ayarları (Ayarlar > Takipçi > Hedef kartı). Portre/simgeye tıklayınca yön oku göreve döner; ipucu kutusu başlık + sarmalı satırla yenilendi.
- **Chronicle** parşömen tasarımı: "Şimdi" kartı, zaman çizgisi, Geri/Atla/İleri düğme metni düzeltildi, `excludedTab` nil hatası giderildi, oyuncu seviyesinin altındaki bantlar soluk ("düşük seviye"), günlükteki görevler `[alındı]/[günlükte]/[hazır]` etiketli.
- **Dünya haritası**: Chronicle'da seçili adım için kırmızı elmas işaret + halka (Ayarlar > Harita > "Chronicle adım işareti").
Tuzaklar: Lua yollarında `\` kullan (tek `\` doku yolunu sessizce bozar); Python ile yazarken CRLF/LF'yi normalize et.
Açık: hepsini oyunda doğrula; Chronicle 4-6 bandının nedeni anlaşılmadı; mini harita işareti ve hover ödül/parti ipucu önerildi, yapılmadı; OzgurX markası hâlâ eklenmedi.
