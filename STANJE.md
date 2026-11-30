# Stanje
_2026-11-30, podčet 8cb84b42 (Telegram kao više prozora)_
- Uzrok: Telegramova donja traka (Chats/Contacts/Recent Calls/Settings) je AXRadioButton u AXTabGroup, pa je čitana kao tabovi. Sada je tab samo radio dugme sa podulogom AXTabButton (`isTabControl`, ring_window_source.m). Snimak telegram-one-window.json, `make test` 12/12. Instalirano i pokrenuto. Otvoreno: proveriti Safari tabove uživo (nema snimka).
_2026-11-26, podčet db7cd754 (meni odmah pri prevlačenju)_
- Prag pomeranja za prikaz menija 1,2% → 0,6% (`kRingRevealTravel`, mišem 6 tačaka); tap ispod praga i dalje prethodna aplikacija. Uzrok većeg kašnjenja: čekanje 0,45 s na Chrome proveru kretalo je posle uništenog elementa u bilo kojoj aplikaciji (76 gestova 26. 11.), sada samo u Chrome-u. Instalirano; pravi gest nije proban. Otvoreno: da li tap ponekad otvori meni (videti `travel` u `finish_requested`).
_2026-11-24, podčet ecb5cdcb (switcher tokom draga)_
- Gest radi dok se vuče fajl: prst koji drži klik na trackpadu se ne broji (`ring_drag.m`), mišji gest pomera pokazivač i uz držano levo dugme, puštanje dugmeta započetog pre menija prolazi do aplikacije. Instalirano, `make test` i `--verify` prolaze; pravi drag nije proban. Otvoreno: radi li sa tap-to-drag / drag lock i da li Finder prihvata drop posle prelaska.
_2026-11-23, podčet 8a99d82d (brz tap)_
- Brz tap (< 250 ms, bez izbora) tri prsta / dugmeta miša / tastera prelazi na prethodnu aplikaciju kao Cmd+Tab; sporo = meni, X u centru. Prag `kRingQuickTapMaxNanos` (ring_quick_switch.m). Instalirano, pravi gest nije proban. Otvoreno: da li je 250 ms dobar prag.
_2026-11-24_: meni se crta tek posle 250 ms ili pomeranja od 1,2% širine trackpada (`kRingRevealTravel`); brz tap ga ne prikazuje. Četiri prsta i Logi swipe odmah. Dnevnik `menu_reveal`. Instalirano, gest nije proban. Otvoreno: da li 1,2% kreće meni prelako ili preteško.
_2026-11-21, podčet 87cfb10c (snimanje dugmeta miša)_
- Record mouse button bez event tapa više ne čeka zauvek: upozorenje + dugme za Accessibility / Input Monitoring / Restart, provera dozvole svake sekunde (tap bez restarta), prekid posle 10 s. Uzrok prijave za mb4: instanca od 11:19 nije imala dozvole ni tap (`input_filter enabled:false`).
- Potvrđeno: presudna je Accessibility (19:07:50 uključena, tap aktivan); dugme snimljeno 19:08:34 (`MouseActivationButton = 4`, prikaz „button 5“), korisnik: „sad radi“. Važi i posle instalacije nove verzije.
- Commit 1 na grani izgled-menija sadrži ranije necommitovan rad od 16. 11. (čišćenje, grid svetlo, automatsko ažuriranje); commit 2 je ova izmena. Nije pushovano.
_2026-11-16 (WhatsApp poziv, dupli Chrome tab, aktivacija)_
- Bez Accessibility aplikacija dovodi napred samo aplikaciju, ne određeni prozor (`other_window_front_needs_accessibility`). Chrome tabovi imaju prave naslove (ključ `name`).
- `activation_failed` samo kad je zaista drugi prozor ispred, inače `activation_unverified`. Otvoreno: uživo proveriti WhatsApp poziv i `--activate-card` kad je ekran otključan.
- `make test`: snimci u tests/fixtures/ (10), aktivacija (13), snimanje miša (6). Snimanje: `--record-windows` (README, Dijagnostika).
- Otvoreno: prozor na drugom Space-u nije pokriven testom; sumnja da AX ne vidi prozore na drugom Space-u.
- Kod: prikupljanje prozora u ring_windows.m, Space u ring_spaces.m. Kandidati za izdvajanje: Chrome AppleScript, aktivacija prozora, crtanje kartica.
- Zoom: samo prozori „Zoom Meeting“; trake prevodioca nisu kartice ni bez Accessibility.
- Dijagnostika: `/tmp/touchpad-layout-preview --dump-windows [--assume-titles] [--no-ax]`; kartice u events.jsonl (menu_open.cards, cards_changed).
