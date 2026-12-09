# Stanje
_2026-12-09, podčet 4478b795 (sakriveni i minimizovani prozori van menija)_
- Sakrivene aplikacije (`app.hidden`, Cmd+H) i minimizovani prozori (AX `minimized`, Chrome AppleScript/AX `minimized`, CG off-screen na aktivnom Space-u bez Accessibility) više se ne prikazuju u meniju; prozori na drugom Space-u ostaju vidljivi (`ring_windows.m`, `ring_window_source.m`, `touchpad_ring_test.m`). Dodat `tests/fixtures/minimized-and-hidden.json`, ažurirani `finder-tabs-one-card.json` i `finder-terminal-tabs.json`. `make test` (14/14 snimaka + ostale provere) i `--verify` prolaze; instalirano i pokrenuto (pid 90260). Otvoreno: proveriti uživo sa minimizovanim i Cmd+H prozorima.
_2026-11-30, podčet 8cb84b42 (Telegram kao više prozora)_
- Uzrok: Telegramova donja traka (Chats/Contacts/Recent Calls/Settings) je AXRadioButton u AXTabGroup, pa je čitana kao tabovi. Sada je tab samo radio dugme sa podulogom AXTabButton (`isTabControl`, ring_window_source.m). Snimak telegram-one-window.json. Otvoreno: proveriti Safari tabove uživo (nema snimka).
_2026-11-26, podčet db7cd754 (meni odmah pri prevlačenju)_
- Prag pomeranja za prikaz menija 1,2% → 0,6% (`kRingRevealTravel`, mišem 6 tačaka); čekanje na Chrome proveru samo za Chrome. Otvoreno: da li tap ponekad otvori meni.
_2026-11-24, podčet ecb5cdcb (switcher tokom draga)_
- Gest radi dok se vuče fajl (`ring_drag.m`). Otvoreno: radi li sa tap-to-drag / drag lock i prihvata li Finder drop.
_2026-11-23, podčet 8a99d82d (brz tap)_
- Brz tap (< 250 ms, bez izbora) prelazi na prethodnu aplikaciju (`ring_quick_switch.m`); meni se crta posle 250 ms ili pomeranja 0,6%.
_2026-11-21, podčet 87cfb10c (snimanje dugmeta miša)_
- Record mouse button prikazuje upozorenje i proverava dozvole svake sekunde; potvrđeno da je Accessibility presudna (`MouseActivationButton = 4`, „sad radi“).
_2026-11-16 (WhatsApp poziv, dupli Chrome tab, aktivacija)_
- Chrome tabovi imaju prave naslove (ključ `name`); `activation_failed` samo kad je zaista drugi prozor ispred. Otvoreno: uživo proveriti WhatsApp poziv i `--activate-card`.
- `make test`: snimci u tests/fixtures/ (14), aktivacija (13), brz tap (20), snimanje miša (6), drag (7). Snimanje: `--record-windows`.
- Kod: prikupljanje prozora u `ring_windows.m`, Space u `ring_spaces.m`. Zoom: samo prozori „Zoom Meeting“.
- Dijagnostika: `/tmp/touchpad-layout-preview --dump-windows [--assume-titles] [--no-ax]`; kartice u events.jsonl.
