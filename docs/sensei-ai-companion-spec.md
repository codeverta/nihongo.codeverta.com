# Sensei: AI teman belajar

Status: **fase 1, 2 dan 3 sudah ditulis dan lulus tes (backend dan aplikasi); belum di-commit, belum di-deploy, dan belum dicoba di perangkat.**

## Hasil fase 3

Backend (`backend/internal/api/ai_habits.go`, `backend/internal/aichat/roleplay.go`):
- **Sensei hari ini**: `GET /v1/ai/daily?style=` mengembalikan 3 soal kilat (format quiz JSON yang sama) sesuai profil siswa.
  - Dibuat sekali per akun per hari WIB, lalu disimpan sebagai percakapan `daily:<YYYYMMDD>-<locale>`. Kunci ini tidak muncul di riwayat dan dihapus bersama retensi 90 hari.
  - Tidak memakai kuota chat. Biayanya 1 panggilan per akun aktif per hari.
  - Ada kunci per akun agar dua ketukan cepat tidak membuat kartu dua kali.
- **Roleplay SSW**:
  - 11 skenario terkurasi: 3 umum (terlambat, minta instruksi diulang, izin sakit) dan 8 per sektor (kaigo ×2, restoran, hotel, cleaning, konstruksi, manufaktur, pertanian).
  - `GET /v1/ai/roleplay/scenarios?sector=` memberi daftar skenario (sektor sendiri dulu) dan sisa sesi hari ini.
  - `POST /v1/ai/roleplay/chat` (`scenarioId`, `sessionId`, `message`, `chip: "" | "feedback"`). Sensei menjawab sesuai peran dalam 1–3 kalimat Jepang N4–N5 plus terjemahan.
  - Maksimal 8 balasan per sesi, lalu `roleplay_finished`. `feedback` memakai JSON mode dan menghasilkan kartu nilai (skor 0–100, ringkasan, maks 3 koreksi dari kalimat siswa, 2–3 frasa berguna). Kartu ini divalidasi dan disimpan, dan meminta nilai lagi tidak memanggil model.
  - Sesi dihitung per hari WIB lewat `sessionId` (`<YYYYMMDD><acak>`). Free: `roleplayFreePerDay` (1), Lifetime: `roleplayPremiumPerDay` (5).
  - Sesi berikutnya hari itu dibuka dengan unlock baru `ai-roleplay:<YYYYMMDD>-<n>` (402 `ai_roleplay_locked`). Pesan roleplay tidak memakai kuota chat.
- Dashboard admin: isian roleplay dan label sumber baru di laporan biaya (frasa berita, kamus, flashcard, Sensei hari ini, roleplay).

Aplikasi:
- Kartu **"Sensei hari ini"** di Beranda untuk user yang login dan online. Soal baru dimuat saat kartu diketuk, lalu tampil sebagai quiz interaktif.
- **Roleplay SSW** dari tab Sensei: daftar skenario dengan sisa sesi, layar chat roleplay (situasi, peran, tujuan, kalimat pembuka, sisa balasan), tombol "Selesai & nilai", kartu nilai, dan "Coba lagi dari awal".
  - Sesi bisa dilanjutkan dari riwayat tab Sensei.
  - Saat sesi habis, unlock sheet yang sudah ada menawarkan iklan.

Yang berbeda dari rencana fase 3:
- Teks skenario (judul, situasi, peran, tujuan) berbahasa Indonesia dari server dan belum punya versi Inggris. Pengguna English melihatnya dalam bahasa Indonesia, sedangkan balasan Sensei dan kartu nilai mengikuti bahasa pengguna.
- Iklan "tantangan bonus" untuk kartu harian belum dibuat.
- Push notification tetap tidak ada (sesuai keputusan 8).

## Hasil fase 2

Backend:
- **Quiz interaktif**: `format: "interactive"` pada chip `quiz` memakai JSON mode DeepSeek. Jawaban divalidasi (`aichat.ParseQuiz`: 3–7 soal, 2–5 opsi, indeks jawaban valid, batas panjang), diminta ulang sekali bila rusak, lalu error yang jelas. JSON tidak di-stream; dikirim utuh sebagai event SSE `quiz`. Aplikasi lama tanpa `format` tetap mendapat quiz Markdown. Di riwayat yang dikirim ke model, JSON quiz diganti penanda pendek agar tidak membuang token.
- **Frasa yang diblok** (chip `phrase`, frasa sebagai pesan, maks 120 karakter): berlaku di berita (`lessonType: "news"`, ID artikel) dan di pelajaran. Server memeriksa frasa benar-benar ada di teks konteks (spasi diabaikan); jika tidak, 422 `phrase_not_found`. Cache dibagi per frasa × gaya × bahasa.
- **Kamus** (`lessonType: "dictionary"`, slug entri, chip `word`): konteksnya entri yang diringkas (bentuk, cara baca, JLPT, arti). Entri dicari di arsip, lalu lewat pencarian biasa bila belum diarsip.
- **Anki** (`lessonType: "anki"`, `<deckId>.<indexKartu>`, chip `mnemonic` dan `examples`): kartu dari dek bawaan, dengan gerbang akses dek yang sama (N3–N1 terkunci kecuali Lifetime atau dibuka iklan).
- Chip yang hanya menjelaskan materi app (`why`, `phrase`, `word`, `mnemonic`) tidak memakai kuota chat (`Chip.ContentBound`). Pertanyaan lanjutan bebas tetap memakai kuota.

Aplikasi:
- Quiz di pelajaran tampil sebagai kartu yang bisa diketuk: benar/salah, penjelasan per soal, dan skor. Quiz Markdown lama di riwayat tetap tampil sebagai teks.
- **Berita**: menu blok teks punya "Tanya Sensei" di samping "Cari arti". Pilihan di atas 120 karakter ditolak di aplikasi.
- **Kamus**: tombol Sensei di header detail kata.
- **Anki**: tombol "Tanya Sensei" setelah jawaban dibuka (tidak untuk dek pribadi `user-…`). Jawaban Sensei bisa "Simpan ke kartu"; catatan tampil di bawah jawaban. Catatan disimpan **di perangkat saja** (SharedPreferences, maks 500 catatan).

Yang berbeda dari rencana fase 2:
- **Manga tidak bisa**: halaman manga hanya gambar, tidak ada teks Jepang di server. Butuh OCR, yang di luar batasan "DeepSeek teks saja".
- **Reading**: teks bacaan digambar dengan ruby painter khusus yang tidak bisa diblok, jadi belum ada "blok → Jelaskan". Chip `phrase` sudah diterima server untuk pelajaran. Tombol Tanya AI di pelajaran membaca tetap ada.
- **Dek Anki pribadi** belum didukung karena kartunya tidak ada di file dek bawaan.
- Catatan kartu tidak ikut pindah perangkat. Menyinkronkannya butuh tabel dan endpoint baru. Dokumen ini berisi hasil fase 1, konsep, keputusan, kondisi sebelum fase 1, rencana teknis, risiko, dan urutan kerja.

## Hasil fase 1

Backend (`backend/internal/aichat`, `backend/internal/api/ai_sensei.go`, `ai_chat.go`):
- **Gaya**: field `style` di `POST /v1/ai/chat` (`formal`, `casual`, `cheer`, `roast`, `sensei_jp`). Instruksi gaya ditaruh setelah catatan pelajaran agar prefiks prompt tetap kena cache DeepSeek. `roast` dan `sensei_jp` ditolak dengan 402 `ai_style_locked` untuk akun free, kecuali ada unlock `ai-style:<gaya>-<YYYYMMDD>` hari itu. Unlock gaya tidak punya cadangan tanpa iklan.
- **Chat umum**: `lessonType: "general"`, `lessonId: "sensei"`. Chip yang diizinkan hanya pertanyaan bebas dan `correct`.
- **Pembahasan ujian**: `lessonType: "exam"`, `lessonId: "<attemptId>.<questionId>"`, chip `why`. Hanya untuk ujian milik akun itu yang **sudah selesai** (simulasi, diagnostik, JFT, SSW). Konteksnya soal, pilihan, kunci, jawaban siswa, dan pembahasan statis. Cache dibagi per soal × pilihan × gaya × bahasa. Tidak memakai kuota chat. Free: `examExplainFree` (4) per attempt, lalu 402 `ai_explain_locked` menawarkan unlock `exam-explain:<attemptId>-b<N>` yang membuka `examExplainPerAd` (5) berikutnya. Membuka ulang soal yang sudah dijelaskan selalu gratis.
- **Cache tidak memotong kuota**: jawaban dari cache dilayani sebelum kuota diperiksa.
- **Profil belajar**: target, level, dan streak disisipkan hanya di jawaban pribadi (tidak di jawaban cache). Topik yang sering salah dan kartu Anki yang sering lupa **belum** dimasukkan.
- **Keandalan**: retry sekali bila gagal sebelum token pertama (jaringan, 429, 5xx). Pesan error terpisah untuk timeout (`ai_timeout`) dan sibuk (`ai_busy`). Validasi JSON belum diperlukan karena belum ada output JSON (masuk fase 2 bersama quiz interaktif).
- **Endpoint baru**: `GET /v1/ai/conversations` (riwayat dari semua tempat), `GET /v1/ai/quota` (sisa pesan hari ini), `GET /v1/admin/ai-stats?days=N` (jawaban, cache, token, biaya per fitur per hari, iklan, dan perkiraan pendapatan).
- **Config baru** (bisa diatur dari dashboard AI): `examExplainFree`, `examExplainPerAd`, harga token per juta (`priceInputMissPerM`, `priceInputHitPerM`, `priceOutputPerM`), `rewardedEcpm`.
- Kolom baru `ai_usage.ads_watched` (dibuat otomatis) untuk menghitung iklan Tanya AI yang benar-benar ditonton. Iklan unlock `exam-explain` dan `ai-style` masuk grup statistik unlock baru `ai`.
- `promptVersion` naik ke `v3`, sehingga cache jawaban lama tidak dipakai lagi.

Admin: halaman Tanya AI punya kartu "Biaya AI vs pendapatan iklan (14 hari)" dan isian baru di atas. Statistik unlock punya grup "Sensei AI".

Aplikasi (Flutter):
- Tab baru **Sensei** di navigasi bawah (antara Kamus dan Profil): kartu "Ngobrol dengan Sensei", sisa kuota, pemilih gaya, dan riwayat percakapan dari semua tempat.
- Pemilih gaya di header sheet chat dan di tab Sensei, disimpan di perangkat.
- Tombol **"Kenapa jawabanku? Tanya Sensei"** di setiap pembahasan halaman hasil simulasi dan diagnostik. Penjelasannya diminta otomatis saat dibuka, dan tidak diminta ulang bila sudah ada.
- 402 gaya atau pembahasan memakai `showUnlockSheet` yang sudah ada, lalu pesan dikirim ulang setelah terbuka. Tanpa iklan (iOS), yang ditawarkan Lifetime.

Yang belum dari rencana fase 1:
- Tombol "tonton iklan untuk +N" langsung dari tab Sensei. Iklan tetap ditawarkan saat bertanya, seperti sebelumnya.
- Profil belajar baru berisi target, level, dan streak.
- Bottom navigation sekarang berisi 6 tab. Perlu dicek di HP layar kecil.

## Konsep

Tanya AI sekarang hanya bisa dibuka dari halaman pelajaran. Sensei dijadikan **teman belajar** yang muncul di seluruh aplikasi: di ujian, kamus, berita, manga, Anki, SSW, dan punya tab sendiri. Tujuannya agar AI sering dipakai dan menjadi alasan pengguna kembali setiap hari.

Batasan yang tidak berubah:
- **Model tetap DeepSeek teks.** Tidak ada model suara, gambar, atau model mahal lain.
- **Biaya ditutup iklan rewarded.** Yang dikendalikan adalah *jumlah panggilan*, bukan modelnya.
- Jawaban yang sama untuk semua pengguna **di-cache** sehingga hanya dibuat sekali.
- iOS tetap hanya Lifetime (tidak ada iklan di iOS), sesuai `docs/rewarded-unlock-spec.md`.

## Keputusan (dikonfirmasi pemilik produk)

| # | Keputusan |
|---|---|
| 1 | Prioritas **fitur dan kemudahan akses**; fondasi keandalan tetap masuk fase 1. |
| 2 | DeepSeek teks saja; biaya ditutup iklan. |
| 3 | AI hadir di **semua tempat**: pelajaran, ujian, kamus, berita, manga, reading, Anki, SSW, Beranda. |
| 4 | Output **JSON terstruktur** hanya untuk UI interaktif (quiz, roleplay, Anki); sisanya Markdown. |
| 5 | Pintu masuk: **tab "Sensei"** + **tombol kontekstual** di tiap layar. Tanpa FAB. |
| 6 | Personalisasi lewat **profil belajar ringkas** dari data yang sudah ada. Tanpa memori yang ditulis AI. |
| 7 | Jawaban **dari cache tidak memotong kuota**. Chat bebas tetap memakai kuota + rewarded. **Tanpa interstitial** di fitur AI. |
| 8 | Kartu **"Sensei hari ini"** di Beranda. Tanpa push notification buatan AI. |
| 9 | Nama tetap **Sensei**, tanpa maskot. Pengguna memilih **gaya/kepribadian**. |
| 10 | 5 gaya: **Santai, Formal, Galak/roasting, Penyemangat, Ala sensei Jepang**. |
| 11 | Cache dibuat **per gaya × bahasa**, supaya gaya konsisten di semua jawaban. |
| 12 | Gaya dipilih di header chat dan Pengaturan. **Roasting** dan **Ala sensei Jepang** terkunci: permanen dengan Lifetime, atau 24 jam dengan rewarded. |
| 13 | Ujian: "Kenapa salah?" **hanya di halaman hasil** (simulasi, diagnostik, JFT). Pengguna free: **4 pembahasan AI gratis per ujian, lalu 1 iklan membuka 5 berikutnya**. Dicatat di server; yang sudah dibuka tetap terbuka. |
| 14 | **Blok teks → "Jelaskan"** di berita, manga, reading, kamus: gratis dan di-cache untuk 1–2 kalimat (≤ 120 karakter). Pertanyaan lanjutan memakai kuota. |
| 15 | **Roleplay SSW**: skenario per sektor, maksimal 8 giliran, diakhiri kartu nilai dan koreksi. 1 sesi gratis per hari, tambahan lewat rewarded, Lifetime lebih banyak. |
| 16 | **Anki**: mnemonik, contoh kalimat lain, simpan ke kartu (di-cache per kartu × gaya). Deck buatan AI ditunda. |
| 17 | Tab Sensei: kartu harian, chat umum, pintu roleplay, riwayat dari semua tempat (dengan asal), pemilih gaya, sisa kuota + "tonton iklan untuk +N". |
| 18 | Fondasi fase 1: retry + pesan error jelas, validasi JSON, dashboard biaya vs pendapatan iklan. |
| 19 | Urutan rilis tiga fase (lihat "Urutan kerja"). |

## Kondisi sebelum fase 1 (hasil pembacaan kode)

- Backend: paket `backend/internal/aichat` (prompt, `deepseek.go`, kuota, rate limit, repositori memori dan GORM) dan `backend/internal/api/ai_chat.go`.
- Endpoint: `POST /v1/ai/chat` (SSE), `POST /v1/ai/ad-credits`, `GET`/`DELETE /v1/ai/conversations/{lessonType}/{lessonID}`, admin `GET`/`PUT /v1/admin/ai-config`, `POST /v1/admin/ai-cache/clear`.
- Konteks AI hanya **satu pelajaran** (`Lesson{Key, Type, Title, Content}`), riwayat 6 pesan, jawaban lama dipangkas 500 rune.
- Chip: `summary`, `explain`, `examples`, `quiz`, `correct`, dan pertanyaan bebas. `summary`, `explain`, `examples` di-cache per pelajaran × locale × hash isi × `promptVersion`.
- Kuota default: free 3/hari + maks 20 kredit iklan; Lifetime 15/hari + 5 per iklan (maks 4 iklan); burst 6/menit.
- Quiz sekarang berupa teks Markdown dengan kunci jawaban di bawah, belum interaktif.
- Paket `backend/internal/unlock` sudah menangani rewarded terverifikasi SSV dengan berbagai `Kind`. Dipakai ulang untuk gaya terkunci dan pembahasan ujian.
- Ujian: simulasi, diagnostik, JFT. Halaman hasil (`simulation_result_view.dart`) **sudah menampilkan pembahasan statis** dari bank soal. Tidak ada mode latihan per soal.

**Asumsi dari kondisi di atas:** pembahasan statis tetap gratis seperti sekarang. Batas "4 gratis lalu iklan" pada keputusan 13 hanya menghitung **penjelasan AI** ("Kenapa jawabanku salah?"), yang membahas pilihan yang diambil pengguna, bukan sekadar mengulang pembahasan statis.

## Rencana teknis

### Model konteks

`Lesson` diganti menjadi konteks umum yang dibangun **server** dari ID, bukan dari teks klien:

| `source` | ID dari klien | Konteks yang disusun server | Cache bersama |
|---|---|---|---|
| `lesson` | `lessonType`, `lessonID` | isi pelajaran (seperti sekarang) | chip summary/explain/examples |
| `exam` | `attemptID`, `questionID` | soal, pilihan, kunci, pembahasan statis, pilihan pengguna | per soal × pilihan × gaya × bahasa |
| `text` | `contentKind`, `contentID`, rentang teks | kalimat terpilih + judul konten; teks harus benar-benar ada di konten itu | per hash kalimat × gaya × bahasa |
| `dictionary` | `entryID` | entri kamus | per entri × gaya × bahasa |
| `anki` | `deckID`, `cardID`, aksi | isi kartu | per kartu × aksi × gaya × bahasa |
| `roleplay` | `sector`, `scenarioID`, `sessionID` | skenario + riwayat sesi | tidak di-cache |
| `general` | — | profil belajar saja | tidak di-cache |

Klien tidak pernah mengirim isi konteks. Untuk `text`, server memverifikasi bahwa kalimat itu ada di konten yang disebut, supaya jalur gratis tidak bisa dipakai untuk pertanyaan bebas.

### Gaya

- `Style` enum: `casual`, `formal`, `roast`, `cheer`, `sensei_jp`. Default `formal` (perilaku sekarang).
- Tiap gaya menambah 2–3 kalimat di system prompt. Aturan inti (topik hanya bahasa Jepang, singkat, tahan injeksi) tetap di atas dan tidak bisa ditimpa gaya.
- Roasting: menyindir kesalahan, bukan orangnya; tanpa kata kasar, tanpa menyinggung fisik, agama, suku, atau kemampuan.
- Gaya masuk ke kunci cache; `promptVersion` dinaikkan.
- Gaya terkunci divalidasi di server: `unlock.Kind` baru `ai-style` dengan masa berlaku 24 jam, atau Lifetime.

### Profil belajar

Disusun server per permintaan (di-cache singkat per pengguna), sekitar 100 token:
target JLPT, pelajaran terakhir selesai, 3 topik soal ujian paling sering salah, 3 kartu Anki paling sering lupa, sektor SSW bila ada.
Tidak disisipkan ke jawaban yang di-cache bersama, karena isinya pribadi.

### Kuota dan iklan

- Jalur cache-hit tidak memanggil `quota.Reserve`.
- Pembahasan AI ujian: penghitung per `attemptID` di server. 4 gratis, lalu `unlock.Kind` baru `exam-explain` membuka 5 berikutnya untuk attempt itu. Pembahasan yang sudah dibuka tersimpan per attempt.
- Roleplay: kuota sesi terpisah (`RoleplayFreePerDay`, `RoleplayAdPerDay`, `RoleplayPremiumPerDay`) di `aichat.Config`.
- Semua batas baru bisa diatur dari dashboard admin AI.

### Keandalan

- Timeout koneksi dan timeout token pertama ke DeepSeek. **Retry sekali** hanya bila belum ada token yang terkirim ke klien.
- Error dipetakan ke pesan yang jelas (sibuk, timeout, kuota) dan kuota dikembalikan bila gagal (sudah ada `Release`).
- Output JSON (quiz, roleplay feedback, Anki): pakai JSON mode DeepSeek, validasi skema di server, ulangi sekali bila tidak valid, lalu error yang jelas. JSON tidak di-stream ke klien; dikirim utuh setelah valid.

### Pemantauan biaya

- Catat per panggilan: fitur (`source`/chip), cache hit/miss, token masuk/keluar, latensi, status.
- Dashboard admin: pemakaian dan perkiraan biaya per fitur per hari, rasio cache hit, dan pendapatan rewarded dari unit AI. Pendapatan diimpor manual dari AdMob bila belum ada API.

### Aplikasi (Flutter)

- `lib/features/ai_chat`: sheet chat menerima konteks umum, bukan hanya pelajaran.
- Tab baru "Sensei" di bottom navigation.
- Tombol kontekstual: hasil ujian ("Kenapa jawabanku salah?"), kamus ("Tanya Sensei"), menu seleksi teks ("Jelaskan"), Anki ("Mnemonik", "Contoh lain").
- Pemilih gaya di header chat dan Pengaturan; gaya terkunci menampilkan tawaran rewarded atau Lifetime.
- Kartu quiz interaktif dan kartu nilai roleplay dari JSON.

## Keamanan dan penyalahgunaan

- Konteks selalu dibangun server dari ID; klien tidak bisa menyelipkan teks ke bagian "trusted".
- Jalur gratis (`text`, `exam`, `dictionary`) hanya menerima konten yang ada di database, sehingga tidak bisa dipakai sebagai chat bebas gratis.
- Unlock gaya dan pembahasan ujian memakai SSV, sama seperti unlock lain.
- Aturan anti-injeksi dan batas topik yang sekarang tetap berlaku untuk semua `source`.

## Risiko

- **Biaya cache bertambah per gaya** (sampai 5×). Tetap kecil karena tiap kombinasi dibuat sekali; dipantau di dashboard.
- **Gaya roasting** bisa terasa menyinggung. Mitigasi: aturan prompt yang ketat, tombol lapor jawaban, dan gaya ini bisa dimatikan dari admin.
- **Roleplay** paling mahal; dirilis terakhir setelah data biaya vs iklan dari fase 1 tersedia.
- Unlock `exam-explain` dan `ai-style` ikut **batas unlock harian** yang sama dengan materi (`unlockDailyCap`, bawaan 20).
- **iOS** tidak punya iklan: pengguna free iOS hanya mendapat 4 pembahasan AI per ujian dan tidak bisa membuka gaya terkunci kecuali Lifetime.

## Urutan kerja

1. **Fase 1: fondasi + yang paling sering dipakai**
   - Keandalan (timeout, retry, validasi JSON) dan log pemakaian per panggilan.
   - Dashboard biaya vs iklan.
   - Model konteks umum, profil belajar, 5 gaya (2 terkunci).
   - Tab Sensei: chat umum, riwayat, kuota.
   - "Kenapa jawabanku salah?" di hasil ujian dengan aturan iklan keputusan 13.
2. **Fase 2: AI di mana-mana**
   - Blok teks → "Jelaskan" (berita, manga, reading, kamus).
   - Anki: mnemonik, contoh lain, simpan ke kartu.
   - Quiz interaktif JSON di pelajaran.
3. **Fase 3: kebiasaan harian + premium**
   - Kartu "Sensei hari ini" di Beranda.
   - Roleplay SSW per sektor.

## Tes

- Unit: penyusunan prompt per `source` dan gaya, kunci cache (gaya dan locale ikut), sanitasi tetap berlaku.
- Kuota: cache hit tidak memotong kuota; penghitung pembahasan ujian per attempt (4 gratis, unlock 5 berikutnya, tidak bisa dipakai ulang di attempt lain).
- Jalur gratis menolak teks yang tidak ada di konten yang disebut.
- Keandalan: retry hanya sebelum token pertama; JSON tidak valid diulang sekali lalu error; kuota dikembalikan saat gagal.
- Gaya terkunci ditolak tanpa unlock yang masih berlaku atau Lifetime.
