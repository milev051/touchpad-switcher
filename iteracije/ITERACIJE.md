# Iteracije

## 2026-11-21 19:10 · snimanje dugmeta miša
**Citat korisnika:** „zasto ovo ne radi za mb4“ i „dodaj to sam“
**Razlog:** dugme Record mouse button ostajalo je na „Press a mouse button…“ i dugme 4 se nije snimalo. Aplikacija je radila bez Accessibility i Input Monitoring (`input_filter enabled:false`), pa event tap nije postojao.
**Urađeno:** upozorenje ispod dugmeta sa dugmetom za Accessibility, Input Monitoring ili Restart; provera dozvole svake sekunde i pravljenje tapa bez restarta; prekid snimanja posle 10 s; događaji `mouse_learn_unavailable`, `mouse_input_changed`, `mouse_learn_timeout`, `mouse_learn_restart` u events.jsonl.
**Dokaz:** `make test` (10 + 13 + 6 provera), `--verify-mouse-learning` prolazi; posle reinstalacije events.jsonl: `permissions` accessibility:true, inputMonitoring:true, `input_filter enabled:true`. Snimak prozora nije napravljen (upozorenje se pojavljuje samo bez dozvola, a dozvole su sada uključene).
**Status:** zadržano
