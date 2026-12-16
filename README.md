# Scanform – skaner 3D LiDAR na iPhone

Natywna aplikacja iOS (Swift, SwiftUI, ARKit, RealityKit, RoomPlan, Object Capture, Model I/O, SceneKit) do skanowania obiektów i pomieszczeń sensorem LiDAR, edycji, pomiarów i eksportu modeli 3D.

## Wymagania

| | |
|---|---|
| Xcode | **16 lub nowszy** (projekt używa formatu folderów synchronizowanych z Xcode 16) |
| iOS | 17.0+ |
| Urządzenie | iPhone z LiDAR: 12 Pro / Pro Max i każdy nowszy model Pro z LiDAR |
| Konto | Darmowe Apple ID wystarczy do instalacji na własnym telefonie |

Symulator nie ma LiDAR – aplikacja się w nim uruchomi, ale pokaże „Urządzenie nieobsługiwane”.

## Uruchomienie

1. Otwórz `Scanform.xcodeproj` w Xcode.
2. Kliknij projekt **Scanform** → target **Scanform** → **Signing & Capabilities**.
3. W polu **Team** wybierz swoje Apple ID. Jeśli Xcode zgłosi zajęty identyfikator, zmień **Bundle Identifier** (np. `com.twojenazwisko.scanform`).
4. Podłącz iPhone'a, wybierz go jako cel i naciśnij **Run** (⌘R).
5. Na iPhonie: Ustawienia → Ogólne → VPN i urządzenia → zaufaj certyfikatowi dewelopera. Przy pierwszym uruchomieniu włącz też **Tryb dewelopera**, jeśli iOS o to poprosi.

Konfiguracja **Debug** ma włączoną optymalizację `-O`, bo przetwarzanie siatki (setki tysięcy trójkątów) bez optymalizacji byłoby kilkadziesiąt razy wolniejsze.

## Co robi aplikacja

**Tryby skanowania**
- **Object Scan**
  - *Siatka LiDAR*: dotknięcie obiektu ustawia ramkę 3D, dopasowywaną automatycznie do obiektu i podłoża. W trakcie skanu pierścień pokrycia (24 sektory × 3 wysokości) pokazuje, z których stron brakuje ujęć. Na koniec siatka jest przycinana do ramki, a podłoże usuwane.
  - *Object Capture*: fotogrametria Apple (ObjectCaptureSession + PhotogrammetrySession na urządzeniu) daje najwyższą szczegółowość małych obiektów.
- **Room Scan**
  - *RoomPlan*: ściany, drzwi, okna i meble z wymiarami. Powstaje kolorowy model parametryczny, oryginalny USDZ z RoomPlan oraz podsumowanie z powierzchnią podłogi, wysokością i kubaturą.
  - *Siatka LiDAR*: realistyczna siatka pomieszczenia.
- **Space Scan**: duże przestrzenie. Siatka jest automatycznie upraszczana do budżetu urządzenia.
- **Custom Scan**: ramka, usuwanie podłoża, wygładzanie i tekstura do wyboru.

**Skanowanie LiDAR (ARKit)**
- Odbudowa siatki ARKit `meshWithClassification` z głębią sceny i podglądem siatki na żywo (wypełnienie lub siatka). Podgląd odświeża się partiami, rzadziej przy przegrzaniu lub w trybie oszczędzania energii.
- Ocena jakości 0–100 na podstawie śledzenia, prędkości ruchu, odległości (mediana głębi LiDAR), pewności głębi i oświetlenia, z podpowiedziami („Zwolnij”, „Podejdź bliżej”…).
- Pauza i wznowienie: wznowienie bez resetu, więc ARKit relokalizuje się, a nowe fragmenty dołączają do siatki. Przy pracy w tle i krytycznej temperaturze skan pauzuje się sam.
- Wybór klatek tekstury: ostre, różnorodne ujęcia z głębią, zapisywane w pamięci jako JPEG.

**Przetwarzanie** (w tle, z postępem i anulowaniem)
1. Scalanie kotwic do przestrzeni świata.
2. Przycięcie do ramki.
3. Spawanie wierzchołków i usunięcie duplikatów.
4. Usunięcie luźnych fragmentów (szumu).
5. Uproszczenie bardzo dużych siatek.
6. Ujednolicenie orientacji trójkątów.
7. Wygładzanie Taubina (bez kurczenia brzegów).
8. Normalne.
9. **Teksturowanie z klatek kamery**: atlas „trójkąt na komórkę”, test zasłonięcia głębią LiDAR, wybór najlepszego ujęcia dla każdego trójkąta.
10. Analiza: wymiary, rzut minimalny, powierzchnia, objętość, otwory czyli brakujące fragmenty.

**Edytor 3D (SceneKit)**
- Obrót jednym palcem, zoom szczypnięciem, przesuwanie dwoma palcami. Widoki: całość, przód, bok, góra, 3D, ortogonalny.
- Tryby wyświetlania: model (tekstura lub kolory), bryła, siatka, punkty.
- Usuwanie fragmentów:
  - zaznaczanie lassem (tylko ściany widoczne albo „przez model”),
  - zaznaczanie fragmentu dotknięciem,
  - usuń / zachowaj / odwróć zaznaczenie,
  - automatyczne usuwanie luźnych fragmentów.
- Przycinanie ramką osiowo dla X/Y/Z. Cofanie (6 kroków).
- Podświetlanie brakujących fragmentów (czerwone krawędzie otworów) i wymiary narysowane na modelu.
- Zmiana nazwy projektu.

**Pomiary**: odległość, wysokość (różnica pionowa), powierzchnia wielokąta, objętość (dokładna dla siatek zamkniętych i otwartych tylko od podłoża), rzut długość × szerokość. Etykiety są pokazywane w 3D, w mm, cm lub m. Pomiary zapisują się w projekcie.

**Eksport** (arkusz udostępniania iOS)
- **USDZ**: własny zapis USD i pakowanie ZIP z wyrównaniem 64 B, materiał z teksturą. Dla nieedytowanych skanów RoomPlan i Object Capture można wysłać oryginał.
- **OBJ**: z kolorami wierzchołków. Z teksturą jako ZIP (OBJ + MTL + JPG).
- **PLY**: binarny, z normalnymi i kolorami.
- **STL**: binarny, do druku 3D.
- Opcje: jednostki pliku (m/cm/mm), oś Z w górę, wyśrodkowanie na podłożu.

**Biblioteka**: miniatury, nazwa, data, tryb, metoda i rozmiar. Wyszukiwanie, filtr trybu i sortowanie. Otwieranie, zmiana nazwy, eksport i usuwanie. Wszystko zapisuje się lokalnie w `Documents/Projects/<uuid>/` (`project.json`, `mesh.bin`, `texture.jpg`, `original.usdz`, `thumbnail.jpg`).

**Ustawienia**: imię do powitania, jednostki, jakość skanowania, tekstura, wygładzanie, styl podglądu, haptyka, domyślne opcje eksportu. Dalej: pamięć (rozmiar projektów, wolne miejsce, czyszczenie plików tymczasowych, usuwanie wszystkiego), informacje o urządzeniu (LiDAR, RoomPlan, Object Capture, RAM, klasa wydajności, temperatura) i o aplikacji.

**Dopasowanie do sprzętu**: obsługa LiDAR, RoomPlan i Object Capture jest wykrywana w czasie działania. Klasa wydajności (A14/A15, A16, A17 Pro+) ustala budżet trójkątów i liczbę klatek tekstury. Przed skanem aplikacja sprawdza uprawnienia kamery, wolne miejsce i temperaturę.

## Architektura (MVVM)

```
Scanform/
  App/            wejście aplikacji, router, zakładki
  DesignSystem/   motyw, komponenty UI, arkusz udostępniania
  Core/           wykrywanie urządzenia, ustawienia, formatowanie, pliki, matematyka
  Models/         ScanMesh (+ zapis binarny), projekt, tryby, pomiary
  Scanning/       LiDAR (ARKit), Room (RoomPlan), ObjectCapture, kontrola przed skanem
  Processing/     potok siatki, czyszczenie, wygładzanie, teksturowanie, analiza, import Model I/O, edycja
  Export/         zapis OBJ/PLY/STL/USDZ, ZIP, opcje
  Projects/       magazyn projektów, miniatury
  Viewer/         SceneKit: geometria, kamera, nakładki, pomiary 3D
  Features/       ekrany: Home, Scan, Projects, Editor, Settings
```

## Status weryfikacji – przeczytaj

Kod powstał w środowisku bez macOS i Xcode. **Nie został jeszcze skompilowany ani uruchomiony na iPhonie.** Sprawdzono:

- **Składnię** wszystkich 60 plików Swift parserem tree-sitter: 0 błędów.
- **Zgodność API Apple**: niepewne miejsca (Object Capture, RoomPlan, SceneKit) porównano z aktualną dokumentacją Apple.
- **Formaty eksportu** przez wierne odtworzenie zapisu w Pythonie:
  - USDZ przechodzi wszystkie 30 walidatorów Pixar USD 26.11, w tym pakiet USDZ, wyrównanie 64 B i powiązanie materiału.
  - PLY, STL i OBJ poprawnie wczytuje biblioteka trimesh.
  - Mapowanie UV atlasu tekstury zostało sprawdzone.

Przy pierwszej kompilacji mogą pojawić się drobne błędy typów lub ostrzeżenia o współbieżności. Wklej je, a poprawię. **Na urządzeniu warto sprawdzić:**

1. Kolejne przejście / odwrócenie obiektu w Object Capture. Na niektórych wersjach iOS sesja może wymagać pauzy przed `beginNewScanPass`.
2. Teksturę edytowanych modeli z Object Capture (orientacja UV z Model I/O).
3. Wydajność przetwarzania bardzo dużych skanów Space na iPhonie 12 Pro.
4. Wygląd tekstury w AR Quick Look (USDZ).

## Ograniczenia

- Siatka ARKit ma rozdzielczość rzędu 1–3 cm. Do małych przedmiotów i części samochodowych zalecana jest metoda **Object Capture**, która daje znacznie więcej szczegółów.
- Tekstura LiDAR pochodzi z wielu klatek, więc między fragmentami mogą być widoczne różnice jasności.
- SceneKit (edytor) jest w iOS 26 oznaczony przez Apple jako „deprecated”, ale nadal działa. Docelowo podgląd można przenieść na RealityKit.
- Pomiar objętości jest dokładny tylko dla siatek zamkniętych lub otwartych wyłącznie od podłoża. W pozostałych przypadkach jest oznaczony jako szacowany.
