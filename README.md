# Touchpad Switcher

> **English:** A macOS menu-bar app (macOS 14+) for switching windows and Chrome
> tabs with a three-finger trackpad gesture: a radial menu of live window
> thumbnails opens, you move your fingers toward a card and lift to switch, no
> clicks needed. Written in Objective-C (Cocoa/AppKit, Core Animation,
> ScreenCaptureKit, Accessibility API, AppleScript) and reads raw touches from
> the private MultitouchSupport framework. The rest of this README is in Serbian.

macOS aplikacija za prebacivanje između prozora i tabova gestom sa tri prsta
na trackpadu, bez klikova i bez tastature. Kad se tri prsta spuste na trackpad,
na sredini ekrana se otvara kružni meni sa karticama otvorenih prozora i
Chrome tabova (sa sličicama). Pomeranjem prstiju bira se kartica, a podizanjem
prstiju aplikacija prelazi na izabrani prozor.

Aplikacija radi u pozadini, bez ikonice u gornjoj traci i u Dock-u, i
instalira se kao `/Applications/Touchpad Switcher.app` (bundle ID
`com.milev.touchpad-switcher`, trenutna verzija 1.0.6).

Napisana je u **Objective-C** (Cocoa/AppKit, Core Animation), kompajlira se sa
`clang` preko `Makefile`-a. Dodire čita direktno iz privatnog okvira
`MultitouchSupport`, sličice pravi preko `ScreenCaptureKit`, prozore prati
preko Accessibility (AX) API-ja, a Chrome tabove preko AppleScript-a
(Apple Events).

## Zahtevi

- macOS 14 (Sonoma) ili noviji; Apple Silicon ili Intel.
- Trackpad (ugrađeni ili Magic Trackpad). Bez trackpada meni može da se otvara
  dugmetom miša (vidi Aktivacija mišem).
- Xcode Command Line Tools za pravljenje aplikacije iz izvornog koda.
- Tri prsta ne smeju biti zauzeta sistemskim gestovima (vidi niže).

### Dozvole

| dozvola | čemu služi |
|---|---|
| Screen Recording | sličice prozora i uvećanje pozadine, samo kada su snimci na karticama uključeni |
| Accessibility (na macOS-u 27: Device Control and Data Access) | precizniji prelazak na prozor, Finder i Terminal tabovi, događaji prozora, aktivacija mišem, „Spusti sve prozore” |
| Automation → Google Chrome | spisak Chrome tabova, izbor taba |

Posle uključivanja Screen Recording ili Accessibility dozvole aplikaciju treba
ponovo pokrenuti. Dozvole ostaju posle ažuriranja, jer se aplikacija uvek
potpisuje istim identifikatorom.

### Sistemski gestovi sa tri prsta

Ako macOS koristi tri prsta za Mission Control, App Exposé, prelazak između
ekrana, listanje stranica ili prevlačenje, meni ostaje zaključan i aplikacija
prikazuje obaveštenje sa dugmadima za odgovarajuća podešavanja. Rešenje:

- **System Settings → Trackpad → More Gestures**: Mission Control, App Exposé i
  prelazak između ekrana na četiri prsta, listanje stranica na dva prsta.
- **System Settings → Accessibility → Pointer Control → Trackpad Options**:
  isključiti Three Finger Drag.

Provera se radi pri pokretanju, jednom u sekundi i pre svakog otvaranja menija,
posebno za ugrađeni i Bluetooth trackpad. Meni se otključava sam čim se konflikt
ukloni.

## Kako se koristi

### Gest sa tri prsta

1. **Spusti tri prsta** na trackpad (bilo gde, položaj kursora nije bitan).
   Otvara se kružni meni: kartice prozora i tabova raspoređene u krug oko
   centra ekrana, ekran iza njih je zatamnjen i zamućen.
2. **Pomeri prste** u smeru kartice. Pokazivač menija kreće iz centra i bira
   najbližu karticu; izabrana kartica se uveća. Pokret ima ubrzanje kao miš:
   spor pokret je precizan, brz prebacuje na drugu stranu kruga.
3. **Podigni prste** (dovoljno je da ostanu jedan ili dva). Aplikacija prelazi
   na izabrani prozor ili tab.

Ostala pravila geste:

- **Odustajanje**: podizanje prstiju dok je pokazivač u centralnom krugu (X i
  poruka „Otpusti za izlazak”) ne bira ništa.
- **Brzi tap**: pritisak kraći od 250 ms bez izbora kartice (tri prsta, snimljeno
  dugme miša ili taster) prelazi na prethodnu aplikaciju, kao jedan Cmd+Tab.
  Uzastopni tapovi prebacuju između poslednje dve aplikacije. Duži pritisak
  ostavlja meni, a podizanje u centru je i dalje X. Prag: `kRingQuickTapMaxNanos`
  u ring_quick_switch.m; dnevnik `quick_previous_app`.
- **Tokom prevlačenja fajla**: dok se fajl vuče (levo dugme ili klik na trackpadu
  držan), gest radi kao Cmd+Tab: brzi tap ili izbor kartice prebacuje aplikaciju,
  a drag ostaje živ, pa se fajl pušta u novu aplikaciju. Na trackpadu prst koji
  drži klik ne broji se kao prst gesta (inače bi 1 + 3 prsta poništilo meni);
  modul `ring_drag.m`. Puštanje dugmeta pritisnutog pre menija uvek stiže do
  aplikacije. Dnevnik: `gesture_start` sa `leftButton`, `drag_click_fingers`,
  `drag_release_during_menu`.
- **Meni se crta tek kad nije tap**: posle 250 ms držanja ili čim se prsti ili
  kursor pomere za 1,2% širine trackpada (`kRingRevealTravel`, kod miša oko 12
  tačaka), šta pre dođe. Pomeranje pre crtanja se ne gubi. Četiri prsta i Logi
  swipe prikazuju meni odmah. Dnevnik: `menu_reveal` sa razlogom hold, motion,
  selection, shortcuts ili toggle.
- **Četiri prsta** poništavaju trenutni izbor (osim kad su podešena za meni
  prečica). Vraćanje na tri prsta odmah otvara nov meni.
- **Ponovni izbor bez podizanja ruke**: sa jednog ili dva prsta nazad na tri
  otvara nov meni.
- **Više od 10 kartica**: meni ih deli na stranice; leva i desna strelica na
  tastaturi menjaju stranicu.
- Dok je meni otvoren, sistemski kursor je sakriven, a skrol i pomeranje
  pokazivača su blokirani za aplikaciju ispod.

### Šta se nalazi na karticama

- Svaki otvoren prozor, uključujući minimizovane i prozore na drugim desktopima.
  Prelazak radi i na drugi Space i u full screen.
- Svaki Chrome tab kao zasebna kartica, sa sopstvenom sličicom i ikonicom sajta.
- Aplikacija bez otvorenih prozora nema karticu.
- Opciono: režim „samo aplikacije” (jedna kartica po aplikaciji, Chrome po
  prozoru), Finder tabovi jednog prozora kao jedna kartica, trenutni prozor u
  centru umesto X-a.

Sličice se snimaju u smanjenoj rezoluciji i čuvaju samo u memoriji. Snimaju se
prozori sa trenutnog desktopa; Chrome tab koji nikad nije bio vidljiv prikazuje
ikonicu sajta dok ga korisnik ne otvori.

Kada isključite „Window previews”, prikazuju se samo ikonice u
kompaktnom prstenu. Sličice se ne učitavaju, prozori i pozadina se ne snimaju
i Screen Recording dozvola nije potrebna. Zamućenje i zatamnjenje ostaju.

### Meni prečica

Uz **Shortcuts with 4 fingers**, dodavanje četvrtog prsta (ili spuštanje četiri
odjednom) otvara meni prečica: Downloads, Desktop, Documents, New Chrome tab,
New YouTube tab, **Apps** (sistemski prikaz aplikacija, ranije Launchpad) i
**Settings** (podešavanja ove aplikacije). Podizanje četvrtog prsta vraća prozore.

### Aktivacija mišem

U podešavanjima, klik na **Record mouse button** i
pritisak na dugme miša. Dugme zatim pokazuje snimljeno dugme; klik pa Esc ga briše. Drži dugme, pomeri miš
ka kartici i pusti. Logi bočna dugmad (Back/Forward) rade na klik: klik otvara
meni, isto dugme ili levi klik bira. Potrebna je Accessibility dozvola.

Bez Accessibility filter ulaza (event tap) ne nastaje i dugme miša ne može da
se pročita. Klik na Record mouse button tada ne čeka, nego ispod dugmeta
pokazuje upozorenje i dugme za odgovarajući panel System Settings
(Accessibility ili Input Monitoring). Dozvola data dok je prozor otvoren
primećuje se za sekundu i tap se pravi bez restarta; ako su obe dozvole
uključene a tap i dalje ne nastaje, nudi se Restart. Snimanje se prekida posle
10 s bez pritiska.

## Podešavanja

Ponovno pokretanje aplikacije (Spotlight ili `/Applications`) otvara prozor podešavanja (zatvara se na
Esc, Cmd+W ili klik van prozora). Podešavanja se čuvaju u
`defaults read com.milev.touchpad-switcher`.

| podešavanje | podrazumevano |
|---|---|
| Tabs as one app (Chrome ostaje po prozoru) | isključeno |
| Ring: kartice u krugu, isključeno daje mrežu preko celog ekrana, po nazivu; u mreži tri prsta pomeraju izbor levo, desno, gore i dole, a izbor počinje na prozoru ispred | uključeno |
| Window previews | uključeno |
| Titles (na svim karticama ili nijednoj) | isključeno |
| Shortcuts with 4 fingers | uključeno |
| Start at login | uključeno |
| Record mouse button (jedno dugme: pokazuje snimljeno, klik pa Esc briše) | nije snimljeno |

U mreži pomeranje od 3,5% širine trackpada prelazi jednu karticu; brzina je konstantna, bez ubrzanja. Isto važi za meni prečica sa četiri prsta. Meko belo svetlo slobodno prati prste preko celog ekrana: u pokretu se izdužuje, u mirovanju ostaje kružno na mestu zaustavljanja. Uvećava se kartica čiji je centar najbliži svetlu, bez privlačenja na kartice.

Fiksno, bez podešavanja: nema ikonice u gornjoj traci (podešavanja se otvaraju ponovnim pokretanjem aplikacije), Cmd ne otvara prečice, bez male ikonice na karticama (ikonica izabrane aplikacije ili sajta je u centru), trenutni prozor nije u centru, Finder tabovi jednog prozora su jedna kartica, pokazivač je nevidljiv, svetlo u smeru prstiju uvek uključeno i belo, pozadina
zatamnjena 50%, zamućenje 20 i uvećanje pozadine 5%. Zum izabrane kartice,
zvučni efekti, pravila za video u Chrome-u i prikaz prozora uživo su uklonjeni (2026-11-04). Aplikacija i podešavanja su na engleskom.

Sakrivena ikonica se vraća kad se aplikacija ponovo otvori (Spotlight ili
`/Applications`).

## Instalacija

Detaljno uputstvo, korak po korak: [INSTALACIJA.md](INSTALACIJA.md).

```bash
git clone https://github.com/milev051/touchpad-switcher.git ~/Applications/touchpad-switcher
cd ~/Applications/touchpad-switcher
./Instaliraj.command          # ili: make install-ring && open -n "/Applications/Touchpad Switcher.app"
```

`Instaliraj.command` (dupli klik u Finder-u) proverava Xcode Command Line Tools,
pravi aplikaciju za procesor ovog računara, potpisuje je, stavlja u
`/Applications` i pokreće. Pokretanje nove instance zamenjuje prethodnu.

### Ažuriranje

Instalirana aplikacija automatski proverava poslednje GitHub izdanje pri pokretanju
(posle oko 5 sekundi) i svakih 15 minuta, nezavisno od prozora podešavanja.
Kad pronađe noviju verziju, odmah preuzima i instalira ZIP. Ponovno pokretanje
sačeka završetak aktivnog gesta ili snimanja dugmeta miša. Podešavanja ne
prikazuju verziju, dugme za ažuriranje ni status. Neuspeh se beleži u sistemskom
logu, a naredna provera ponavlja pokušaj; postojeća aplikacija ostaje pokrenuta.
Razvojne kopije i test-alat ne pokreću automatska ažuriranja.

`Ažuriraj.command` i `make update` ostaju ručne razvojne komande (git pull,
ponovno pravljenje i pokretanje).

### Make ciljevi

| cilj | šta radi |
|---|---|
| `make build` ili `make touchpad_ring_test` | kompajlira aplikaciju u `Touchpad Switcher.app` i potpisuje je |
| `make run` ili `make ring-test` | kompajlira i pokreće iz foldera |
| `make install-ring` | instalira u `/Applications` |
| `make update` | git pull, instalacija i pokretanje nove verzije |
| `make dist` | univerzalni binarni fajl (arm64 + x86_64) u `dist/Touchpad Switcher.zip` |
| `make layout-preview` | prozor za vizuelni pregled rasporeda kartica, bez trackpada i dozvola |
| `make test` | pravi kartice iz snimaka u `tests/fixtures/` i poredi ih sa očekivanim (sa i bez Accessibility), i proverava odluke provere aktivacije |

## Dijagnostika

- Dnevnik je u `~/Library/Logs/TouchpadSwitcher/`. Podešavanja ga ne otvaraju.
  `events.jsonl` beleži gestove, izbor, dozvole i rezultat prelaska (bez naslova
  stranica i URL-ova), rotira se na 4 MB.
- Praćenje uživo: `tail -F ~/Library/Logs/TouchpadSwitcher/events.jsonl`.
- Proces se zove `touchpad_ring_test` (`pgrep -fl touchpad_ring_test`).
- Automatske provere rasporeda i unosa:
  `make /tmp/touchpad-layout-preview && /tmp/touchpad-layout-preview --verify`
  (takođe `--verify-input`, `--verify-logs`, `--verify-system-gestures`).
- Kartice kakve pravi aplikacija: `/tmp/touchpad-layout-preview --dump-windows`
  (`--no-ax` kao bez Accessibility, `--assume-titles` kao sa Screen Recording).
- Novi test: `/tmp/touchpad-layout-preview --record-windows tests/fixtures/ime.json
  --apps us.zoom.xos,com.apple.finder --titles-from-ax` snima prozore tih
  aplikacija (CG lista, AX prozori i tabovi, Space-ovi, Chrome AppleScript
  redovi) i upisuje očekivane kartice iz sadašnjeg ponašanja; proveri ih pre
  commita. Posle namerne izmene ponašanja: `--replay-windows ime.json --write-expected`.
  Snimak sadrži naslove prozora, pa snimaj samo potrebne aplikacije.
- Neuspela aktivacija (izabrani prozor nije ispred posle 0,6 s) upisuje
  `activation_failed` u `events.jsonl` sa aplikacijom, prozorom, naslovom,
  granicama, Space-om, spiskom pokušaja i razlogom (`reason`). Ako se to ne
  može utvrditi (prozor zatvoren, prednji prozor nečitljiv), upisuje
  `activation_unverified`. Provera radi bez Accessibility: CG lista prozora,
  a za Chrome tab AppleScript (prozor 1 i aktivni tab). Odluka je u
  `ring_activation_check.m`; uživo: `/tmp/touchpad-layout-preview --activate-card "deo naslova" [--no-ax]`
  (`--no-ax`: put bez Accessibility kao u aplikaciji bez te dozvole). Bez
  Accessibility aplikacija dovodi napred samo aplikaciju; prozor iste aplikacije
  koji je bio ispred ostaje ispred (`other_window_front_needs_accessibility`).
- Bez Accessibility dozvole aplikacija pri startu, najviše jednom dnevno,
  nudi otvaranje System Settings (`ring_accessibility_notice.m`).
- Snimanje dugmeta miša: `mouse_learn_unavailable` (razlog: accessibility,
  input_monitoring, restart), `mouse_input_changed`, `mouse_learn_timeout`,
  `mouse_learn_restart`; tap napravljen naknadno je `input_filter` sa
  `retry:true`. Provere: `--test-mouse-learning` (u `make test`) i
  `--verify-mouse-learning` (prozor sa lažnim dozvolama).
- Test animacija bez trackpada: `defaults write com.milev.touchpad-switcher
  TestHooks -bool YES`, pa distribuirane notifikacije
  `com.milev.touchpad-switcher.test-pick` i `.test-record`
  (`ring_test_recording.m`).

## Organizacija koda

| fajl | sadržaj |
|---|---|
| `touchpad_ring_test.m` | glavni program: čitanje dodira, gest, kružni meni, inventar prozora i Chrome tabova, sličice, prelazak na prozor (podeljen oznakama `#pragma mark`) |
| `ring_settings.m` | čuvanje podešavanja i prozor podešavanja |
| `ring_windows.m` | spisak prozora i tabova koji postaje kartice |
| `ring_window_source.m` | izvor podataka za `ring_windows.m`: živi sistem ili snimak iz JSON-a (testovi) |
| `ring_spaces.m` | Space-ovi (SkyLight) |
| `ring_accessibility_notice.m` | prozor koji nudi Accessibility dozvolu |
| `ring_window_events.m` | događaji prozora preko AXObserver-a i NSWorkspace-a umesto čestih provera |
| `ring_zoom.m` | kursor prati izabrani prozor na drugi ekran |
| `ring_favicons.m` | ikonice sajtova |
| `ring_update.m` | provera i instalacija novih izdanja sa GitHub-a |
| `ring_test_recording.m` | snimanje ekrana za automatske testove |
| `ring_shared.h` | zajednički tipovi i podešavanja |
| `tools/` | pregled rasporeda (`ring_layout_preview.m`) i generator ikonice aplikacije |

Novi modul se dodaje u `RING_MODULES` u `Makefile`-u.
