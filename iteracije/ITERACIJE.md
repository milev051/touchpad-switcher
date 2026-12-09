# Iteracije

## 2026-11-21 19:10 · snimanje dugmeta miša
**Citat korisnika:** „zasto ovo ne radi za mb4“ i „dodaj to sam“
**Razlog:** dugme Record mouse button ostajalo je na „Press a mouse button…“ i dugme 4 se nije snimalo. Aplikacija je radila bez Accessibility i Input Monitoring (`input_filter enabled:false`), pa event tap nije postojao.
**Urađeno:** upozorenje ispod dugmeta sa dugmetom za Accessibility, Input Monitoring ili Restart; provera dozvole svake sekunde i pravljenje tapa bez restarta; prekid snimanja posle 10 s; događaji `mouse_learn_unavailable`, `mouse_input_changed`, `mouse_learn_timeout`, `mouse_learn_restart` u events.jsonl.
**Dokaz:** `make test` (10 + 13 + 6 provera), `--verify-mouse-learning` prolazi; posle reinstalacije events.jsonl: `permissions` accessibility:true, inputMonitoring:true, `input_filter enabled:true`. Snimak prozora nije napravljen (upozorenje se pojavljuje samo bez dozvola, a dozvole su sada uključene).
**Status:** zadržano

## 2026-11-21 19:15 · potvrda uzroka za mb4
**Citat korisnika:** „sad radi“
**Razlog:** potvrditi uzrok iz dnevnika.
**Urađeno:** bez izmene koda; pročitani events.jsonl i podešavanje dugmeta.
**Dokaz:** 19:07:22 accessibility:false, inputMonitoring:true, input_filter enabled:false; 19:07:50 accessibility:true, enabled:true; 19:08:34 MouseActivationButton = 4; posle instalacije u 19:12 vrednost ista, tap aktivan.
**Status:** zadržano


## 2026-11-23 09:59 · brz tap na prethodnu aplikaciju
**Citat korisnika:** „ubaci u touchpadswitcher da kada se samo tapne da se ukljuci meni neka pozove prethodnu app, isto kao alt tab, tj ako je brzo ako je sporo onda isto x“
**Razlog:** brz prelazak na prethodnu aplikaciju bez otvaranja menija.
**Urađeno:** pritisak kraći od 250 ms bez izbora kartice (tri prsta, dugme miša, taster) aktivira prethodnu aplikaciju; duži ostaje meni sa X u centru. Nov modul ring_quick_switch.m, događaj `quick_previous_app`.
**Dokaz:** `make test` (10 + 13 + 8 + 6 provera), `--verify` prolazi, aplikacija instalirana i pokrenuta (pid 71436). Pravi gest nije proban; snimak nije napravljen (nema vidljive izmene interfejsa).
**Status:** otvoreno

## 2026-11-24 13:31 · meni tek posle 250 ms ili pomeranja
**Citat korisnika:** „namesti da ako ne pomeram u nekom smeru da se ne prikazuje meni jer ako je tap nema potrebe da se prikaze tek ako drzim duze od 0.25s onda neka se prikaze ili ako povucem ka nekoj strani“
**Razlog:** pri brzom tapu nema potrebe da se meni prikaže.
**Urađeno:** crtanje menija odloženo do 250 ms držanja ili pomeranja od 1,2% širine trackpada; pomeranje i izbor pre crtanja se čuvaju; četiri prsta i Logi swipe crtaju odmah; događaj `menu_reveal` sa razlogom.
**Dokaz:** `make test` (10 + 13 + 15 + 6 provera), `--verify` prolazi, instalirano i pokrenuto (pid 29140). Pravi gest nije proban; snimak nije napravljen (promena je u vremenu prikaza, ne u izgledu).
**Status:** otvoreno

## 2026-11-24 17:37 · switcher tokom prevlačenja fajla
**Citat korisnika:** „touchpad switcher aplikaciju namesti da mogu da koristim dok dragujem fajlove“
**Razlog:** prebacivanje u ciljnu aplikaciju usred draga, kao Cmd+Tab.
**Urađeno:** prst koji drži klik na trackpadu ne broji se kao prst gesta (ring_drag.m); puštanje dugmeta započetog pre menija prolazi do aplikacije; mišji gest pomera pokazivač i uz držano levo dugme.
**Dokaz:** `make test` (10 + 13 + 15 + 6 + 7 provera), `--verify` prolazi, instalirano i pokrenuto (pid 99194). Pravi drag nije proban; snimak nije napravljen (nema vidljive izmene interfejsa).
**Status:** otvoreno


## 2026-11-26 18:35 · meni odmah pri prevlačenju
**Citat korisnika:** „ako nije tap vec prevlacenje odmah prikazi“
**Razlog:** pri prevlačenju meni kasni; tap i dalje ne sme da ga prikaže.
**Urađeno:** prag pomeranja `kRingRevealTravel` 1,2% → 0,6% širine trackpada (mišem 6 tačaka). Čekanje do 0,45 s pred prvim crtanjem (provera zatvorenog Chrome taba) sada kreće samo kad je uništen element u Chrome-u, ne u bilo kojoj aplikaciji. Dnevnik: `finish_requested` nosi `pressMs` i `travel`, nov događaj `menu_wait_chrome`.
**Dokaz:** events.jsonl: jedini mirni pritisak (generacija 72, X) imao je 0,5% pomeraja posle 250 ms; prevlačenja su do 1,2% stizala za medijan ~60 ms. 26. 11. je 76 od ~320 gestova čekalo ~480-550 ms između odluke i crtanja menija. `make test` (quick tap 20 slučajeva), `--verify` prolazi, instalirano i pokrenuto (pid 37448, tap aktivan). Pravi gest nije proban; snimak nije napravljen (menja se vreme prikaza, ne izgled).
**Status:** otvoreno

## 2026-12-09 10:27 · sakrivanje minimizovanih i skrivenih prozora u meniju
**Citat korisnika:** „za projekat touchpad switcher namesti da se minimizovani prozori ili hidovani ne prikazuju u meniju“
**Razlog:** nije naveden (korisnik ne želi minimizovane ni sakrivene prozore/aplikacije u spisku kartica menija).
**Urađeno:** u `ring_windows.m` izbačene sakrivene aplikacije (`app.hidden`) iz skeniranja, preskočeni minimizovani AX prozori (`axWindow.minimized`), minimizovani Chrome prozori (iz AppleScripta, AX-a i CG off-screen provere na aktivnom Space-u) i CG fallback prozori koji nisu na ekranu na aktivnom Space-u (`isOffScreenOnCurrentSpace`), dok prozori na drugom Space-u ostaju (`isOnAnotherSpace`). U `ring_window_source.m` (`chromeAXWindowsForPID`) i `touchpad_ring_test.m` (`fetchChromeTabRows`, `liveChromeTabs`) dodato čitanje i filtriranje `minimized`. Dodat test `tests/fixtures/minimized-and-hidden.json` i ažurirana očekivanja u `finder-tabs-one-card.json` i `finder-terminal-tabs.json`.
**Dokaz:** `make test` (14/14 snimaka prozora sa i bez Accessibility, 13 aktivacija, 20 brz tap, 6 miš, 7 drag) i `/tmp/touchpad-layout-preview --verify` prolaze; `make install-ring` uspeo i pokrenuta nova verzija (pid 90260). Snimak interfejsa nije napravljen (promena je u filtriranju spiska prozora, ne u vizuelnom izgledu kartica).
**Status:** otvoreno
