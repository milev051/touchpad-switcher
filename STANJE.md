# Stanje
_2026-11-16, podčet 0465f951 (WhatsApp poziv, dupli Chrome tab)_
- Bez Accessibility aplikacija ne može da podigne određeni prozor iste aplikacije: SkyLight (`sls_front_window`) dovodi samo aplikaciju (izmereno 3/13 na Chrome-u). WhatsApp poziv zato traži dozvolu Accessibility (Device Control and Data Access) i restart aplikacije. Dnevnik: `ax_unavailable`, razlog `other_window_front_needs_accessibility`.
- Chrome tabovi imaju prave naslove (ključ `name` iz AppleScript-a); „duplikat“ su bila dva taba sa naslovom prozora. Test chrome-two-tabs.json, `make test` 10+13.
- Otvoreno: uživo proveriti WhatsApp poziv kad postoji (i posle uključivanja Accessibility).
_2026-11-16, podčet 28152691 (lažni activation_failed)_
- Provera aktivacije: `activation_failed` samo kad je zaista drugi prozor/aplikacija ispred; zatvoren prozor ili nečitljiv prednji prozor daje `activation_unverified` sa razlogom. Chrome tab proveren AppleScript-om. Test u `make test` (13 slučajeva). Instalirano.
- Uspeh aktivacije uživo nije proveren (ekran zaključan); proveriti `--activate-card` i `--verify-settings` kad je ekran otključan i Chrome ima prozor.
_2026-11-16, podčet 96a36d63 (testovi i upozorenja)_
- `make test`: 4 snimka u tests/fixtures/, 8 provera (sa i bez Accessibility). Snimanje: `--record-windows` (README, Dijagnostika).
- Upozorenje za Accessibility pri startu (jednom dnevno) i `activation_failed` u events.jsonl. Instalirano i pokrenuto.
- Otvoreno: prozor na drugom Space-u nije pokriven testom; sumnja da AX ne vidi prozore na drugom Space-u, pa aplikacija čiji su svi prozori tamo ostaje bez kartice (proveriti kad postoji drugi Space). Posle uključivanja Accessibility treba ponovo pokrenuti aplikaciju.
_2026-11-16, podčet 12788f89 (organizacija koda)_
- Prikupljanje prozora je u ring_windows.m (collectOpenWindows razbijen po koracima, svaki filter CG rezerve je zasebna funkcija), a Space funkcije u ring_spaces.m. Ponašanje je isto: dump izlazi su identični pre i posle izmene, --verify i --verify-settings prolaze. Instalirano i pokrenuto.
- Sledeći korak: testovi, pa nove funkcije. Kandidati za dalje izdvajanje: Chrome AppleScript, aktivacija prozora i crtanje kartica.
_2026-11-16, čet 5c1f8a8d (podčet od 8502528e)_
- Zoom u switcheru: samo prozori „Zoom Meeting“ (po instanci). Izbačeni AX paneli (interpreter toolbar), sakriveni (ordered-out) prozori na trenutnom Space-u i radio dugmad za zvuk koja su se brojala kao tabovi. Instalirano i pokrenuto.
- 2026-11-16 (podčet 015232cf): trake „zoom audio interpreter toolbar window“ više nisu kartice ni bez Accessibility. Aplikacija nema dozvolu Accessibility (events.jsonl, permissions); radi preko CG liste. Spisak kartica je u events.jsonl (menu_open.cards, cards_changed).
- Dijagnostika (dodaj --no-ax za uslove prave aplikacije): `/tmp/touchpad-layout-preview --dump-windows [--assume-titles]` (make /tmp/touchpad-layout-preview) ispisuje kartice kako ih pravi aplikacija.
_2026-11-04, čet ec7b2afc-6462-422d-ac9e-e37739084f86_
