# Odluke

## 2026-10-23, zatvoren tab se skida i dok je meni otvoren

- Odluka: kartica zatvorenog Chrome taba nestaje čim provera vrati spisak, i kada je prst već na meniju. Ako je baš ta kartica bila izabrana, izbor se gasi umesto da pređe na drugu.
- Razlog: korisnik i dalje vidi ugašenu aplikaciju pri prvom ulasku. Dnevnik 23.10.2026. u 21:56 UTC ima removed=1 i applied=false, pa je kartica ostala do sledećeg otvaranja.
- Izvor: čet 45189f9e-2e8a-4f84-97ad-2b4b8dfa250e.

## 2026-10-23, spisak tabova kreće kad tab nestane

- Odluka: čim sistem javi da je element prozora uništen, ili da se promenio naslov, lista Chrome tabova se osveži odmah. Meni koristi tu listu pre prvog crtanja. Ako je tab upravo uništen, meni sačeka najviše 0,45 s da se zatvoren tab ne pojavi.
- Razlog: korisnik kaže da skidanje nije trenutno, ali je brže. Dnevnik 23.10.2026. u 22:16 UTC: kartica je nestala 0,26 s posle otvaranja menija.
- Izvor: čet 45189f9e-2e8a-4f84-97ad-2b4b8dfa250e. Odluka iznad i dalje važi za crtanje dok je meni otvoren.

## 2026-10-24, potvrda zatvaranja važi samo za tabove iz početnog snimka

- Odluka: čuvaju se identiteti potvrđeno zatvorenih tabova (proces + prozor + tab), umesto da stari spisak otvorenih tabova bude trajni filter.
- Razlog: novi tabovi/prozori izostajali su iz menija zato što ih stariji spisak nije sadržao; kasni odgovor ne sme ukloniti novootvoreni tab.
- Izvor: čet 1a64a41c-35e3-4802-9b0a-87cdbb86fb57, prijava da se Chrome ne vidi.

## 2026-10-26, proba prikaza uživo samo dok je meni otvoren

- Odluka: obični prozori koriste SCStream do 12 fps i 12 prozora; opcija „Prikaz prozora uživo (proba)” je početno uključena i može da se isključi. Streamovi prestaju pri zatvaranju menija; sistemska oznaka snimanja se ne skriva.
- Razlog: korisnik traži probu aktuelnog sadržaja umesto starih snimaka i pita za duže prisustvo oznake. Ograničenje na obične prozore je implementacioni izbor za ovu probu: postojeći Chrome loader menja aktivni tab, pa video ne treba dodeliti pogrešnoj kartici.
- Izvor: čet 393d77db-4bcf-4064-85ed-fc97bb563b08, korisnik 26.10.2026. u 15:04 UTC.

## 2026-10-26, isključena proba zbog kočenja

- Odluka: opcija prikaza uživo isključena je u pokrenutoj aplikaciji i izbor je sačuvan. Vraćeni su pojedinačni snimci; kod probe nije brisan niti je uvedena nova optimizacija.
- Razlog: korisnik javlja da aplikacija sada dosta koči. Prioritet je povratak prethodnog ponašanja; precizan uzrok nije profilisan i prethodni test jednog prozora ne meri opterećenje celog menija.
- Izvor: čet 393d77db-4bcf-4064-85ed-fc97bb563b08, korisnik 26.10.2026. u 15:18 UTC. Zamenjuje raniji aktivan izbor probe na ovom računaru.

## 2026-11-03, prečice bez izbora i bez „Spusti sve prozore”
- Odluka: uklonjena prečica „Spusti sve prozore”, kolone Meni/Stalno i objašnjenje. Sve prečice su uvek u posebnom meniju. Okidač je samo Cmd ili 4 prsta.
- Razlog: korisnik traži jednostavnija podešavanja.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T22:42:14Z.

## 2026-11-03, kompaktna podešavanja bez objašnjenja
- Odluka: dve kolone, oznaka u istom redu sa kontrolom, bez objašnjenja ispod opcija. Ostaju samo uslovna upozorenja (gestovi, Chrome JavaScript, snimanje dugmeta, ažuriranje). Napomene o Logi dugmetu i ikonici su u tooltipu.
- Razlog: korisnik traži kraći meni, bez naslova gde su dugmad sama jasna.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T22:52:03Z.

## 2026-11-04, uklonjene opcije izgleda, zum, zvuci i video
- Odluka: pokazivač uvek nevidljiv, svetlo belo, pozadina 50%, zamućenje 20, uvećanje 5%, bez podešavanja. Obrisani su zum izabrane kartice, zvučni efekti i sva pravila za video u Chrome-u, zajedno sa kodom. Podešavanja su u jednoj koloni bez naslova, sa malim dugmadima Ažuriraj, Logovi i Ugasi na dnu. Menja odluku o dve kolone od 2026-11-03.
- Razlog: korisnik ne koristi te opcije i traži kraći meni i manje logike.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:00:14Z.

## 2026-11-04, engleski interfejs, bez prikaza uživo i opcije držanja
- Odluka: svi tekstovi aplikacije i podešavanja su na engleskom. Prikaz prozora uživo (proba) je obrisan sa kodom. Aktivacija mišem uvek radi držanjem dugmeta i puštanjem na kartici, bez opcije.
- Razlog: zahtev korisnika.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:15:23Z.

## 2026-11-04, jedan prekidač za ikonice, Finder tabovi uvek spojeni
- Odluka: „Site icons” je uklonjen; „Icons” uključuje ili isključuje i ikonice aplikacija i ikonice sajtova. Finder tabovi jednog prozora su uvek jedna kartica, bez opcije.
- Razlog: korisnik traži jednostavnija podešavanja.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:20:28Z.

## 2026-11-04, podešavanja samo kao checkboxovi
- Odluka: bez male ikonice aplikacije ili sajta na karticama (ikonica izabrane je u centru) i bez opcije trenutnog prozora u centru. Apps only, Titles (sve ili nijedna) i prečice su checkboxovi; Shortcuts with Cmd i Shortcuts with 4 fingers mogu oba, jedan ili nijedan. Miš je poslednji, dugmad Update/Logs/Quit ostaju na dnu. Menja odluku o jednom prekidaču „Icons” od istog dana.
- Razlog: korisnik traži da sve bude on/off.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:24:15Z.

## 2026-11-04, prečice samo sa 4 prsta, bez ikonice u traci
- Odluka: prečice se otvaraju samo sa četiri prsta, uz jedan checkbox; Cmd ih više ne otvara. Ikonica u gornjoj traci i opcija za nju su uklonjene; podešavanja se otvaraju ponovnim pokretanjem aplikacije. „Apps only” se zove „One card per app (windows and tabs merged)”. Menja odluku o posebnim prečicama za Cmd i 4 prsta od istog dana.
- Razlog: zahtev korisnika; naziv opcije treba da kaže da spaja i prozore i tabove.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:30:04Z.

## 2026-11-04, Apps i Settings u meniju prečica
- Odluka: meni prečica sa 4 prsta ima i „Apps” (sistemski prikaz aplikacija, Apps.app; Launchpad na starijem macOS-u) i „Settings” (prozor podešavanja ove aplikacije).
- Razlog: korisnik hoće da sa četiri prsta uđe u podešavanja i otvori prikaz aplikacija, pošto ikonica u traci više ne postoji.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:32:33Z.

## 2026-11-04, bez brzog tapa, kraći naslovi, uži prozor
- Odluka: uklonjen brzi tap sa tri prsta koji vraća prethodni prozor, zajedno sa istorijom prozora koju je koristio. Prozor podešavanja se zove „Settings”, opcija spajanja „Tabs as one app”, a kolona je široka 220 pt.
- Razlog: zahtev korisnika, kompaktniji prozor.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:35:09Z.

## 2026-11-04, izbor sa kartice zatvara prikaz aplikacija
- Odluka: kad je otvoren macOS prikaz aplikacija, izbor kartice ga zatvara (aplikacija nakratko uzme fokus, pa se aktivira izabrani prozor). Svi redovi u podešavanjima imaju isti razmak.
- Razlog: korisnik ne želi da klikće pored prikaza ili pritiska Esc.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:40:04Z.

## 2026-11-04, svetlo uvek uključeno, jednostavniji red za miš
- Odluka: svetlo u smeru prstiju je uvek uključeno, bez opcije. Dugme za miš se zove „Record mouse button”; natpis „Mouse: …” i „Turn off” vide se samo kad je dugme snimljeno. Naslov prozora je „Touchpad Switcher” (menja „Settings” od istog dana). Kartice zaobljavaju uglove prema poluprečniku prozora, da se ne vide crni uglovi iz JPEG snimka.
- Razlog: zahtev korisnika i prijava crnih ivica na karticama (snimak ekrana 2026-11-03T23:44Z).
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:46:01Z.

## 2026-11-04, redosled podešavanja i Esc pri snimanju miša
- Odluka: redosled je Titles, Tabs as one app, Window previews, Shortcuts with 4 fingers, Start at login. Esc tokom snimanja dugmeta miša samo otkazuje snimanje i ne zatvara prozor.
- Razlog: zahtev korisnika; zatvaranje prozora bez ikonice u traci izgleda kao gašenje aplikacije.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:50:42Z i 23:54:18Z.

## 2026-11-04, raspored u mreži
- Odluka: checkbox „Ring (off: grid)” iznad Window previews bira krug ili mrežu. Mreža ide istim redosledom kao krug (po nazivima, ne po skorašnjem korišćenju), popunjava ekran, a tri prsta pomeraju izbor levo, desno, gore i dole. Izbor počinje na prozoru ispred, pa podizanje bez pomeranja ne menja prozor.
- Razlog: zahtev korisnika, pregled kad je otvoreno mnogo kartica.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-03T23:56:36Z.

## 2026-11-04, jedno dugme za miš, checkbox „Ring”
- Odluka: podešavanje miša je jedno dugme koje pokazuje snimljeno dugme; klik pokreće snimanje, Esc tokom snimanja briše snimljeno dugme. Bez natpisa, „Turn off” i poruka o snimanju. Checkbox rasporeda se zove „Ring” (menja „Ring (off: grid)”).
- Razlog: zahtev korisnika, bez duplih dugmića i suvišnog teksta.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-04T00:08:55Z.

## 2026-11-04, osetljivija mreža
- Odluka: mreža prelazi karticu na 2,5% širine trackpada, umesto 5,5%; prag zadržavanja 0,55 ćelije umesto 0,62. Bez novog podešavanja, važi i za prečice.
- Razlog: korisnik prijavljuje spor i rigidan izbor.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-04T00:17:55Z.

## 2026-11-04, svetlo u mreži
- Odluka: zamućeno belo svetlo prati izabranu karticu u mreži; izdužuje se u smeru pokreta i postepeno se vraća u krug u mirovanju. Bez nove opcije; krug zadržava prethodno svetlo.
- Razlog: korisnikov zahtev za svetlom koje menja oblik pri kretanju.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-04T00:21:13Z.

## 2026-11-04, slobodno svetlo u mreži
- Odluka: svetlo je slobodan pokazivač, ograničen samo ekranom. Uvećava se kartica sa najbližim centrom, bez histereze i privlačenja svetla. Zamenjuje praćenje centra izabrane kartice iz prethodne odluke.
- Razlog: korisnik traži slobodnu kontrolu umesto magnetnog ponašanja.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-04T00:25:02Z.

## 2026-11-04, sporiji grid bez ubrzanja
- Odluka: korak mreže je 3,5% širine trackpada umesto 2,5%, što smanjuje brzinu za 28,6%. Brzina ostaje konstantna. Menja prethodnu osetljivost od 2,5%.
- Razlog: korisnik traži da se prvo smanji osetljivost, pa tek po potrebi razmatra ubrzanje.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-04T00:34:17Z.

## 2026-11-04, uklanjanje prototipa i neaktivnih režima
- Odluka: obrisati stari Objective-C/Python prototip i njegov config.json; ukloniti crtanje nevidljivih pokazivača, Cmd/Oba logiku i neaktivni klik-režim običnih dugmadi. Make build/run koriste aktuelnu aplikaciju.
- Granica: aktivna Logi Back/Forward podrška ostaje jer bez događaja otpuštanja mora koristiti klik; uklanjanje bi promenilo postojeću funkciju.
- Razlog: korisnik je izričito prihvatio prethodni predlog čišćenja neaktivnog koda.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-04T00:40:35Z.

## 2026-11-04, automatska ažuriranja
- Odluka: instalirana aplikacija proverava GitHub izdanje pri startu i svakih 15 minuta, automatski instalira noviju verziju i ponovo se pokreće po završetku gesta/snimanja miša. U podešavanjima ostaje samo oznaka verzije, bez dugmeta Update i statusa ažuriranja. Razvojne kopije ne pokreću updater.
- Razlog: korisnik traži automatsko ažuriranje čim se otkrije nova verzija, uz jednostavan prikaz trenutne verzije.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-04T00:48:45Z.
- Zamenjeno 2026-11-04: oznaka verzije je uklonjena iz podešavanja. Ažuriranje ostaje automatsko.

## 2026-11-04, podešavanja bez verzije i logova
- Odluka: verzija i dugme Logs se ne prikazuju. Quit stoji pored dugmeta za miš. Mreža i checkbox Ring ostaju. Dnevnik i dalje ide u ~/Library/Logs/TouchpadSwitcher/.
- Razlog: korisnik traži samo automatsko ažuriranje, bez prikaza verzije i logova, i Quit pored snimanja miša. Sledeća poruka zadržava grid umesto da ostane samo prsten.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-04T01:11:18Z, 01:12:06Z i 01:12:23Z.

## 2026-11-04, Titles bez prstena fokusa
- Odluka: pri otvaranju podešavanja nijedna stavka, uključujući Titles, ne dobija plavi prsten fokusa. Checkbox Titles i dalje pamti svoje stanje.
- Razlog: prsten na isključenom Titles izgleda kao da je stavka izabrana i klikabilna.
- Izvor: čet ec7b2afc-6462-422d-ac9e-e37739084f86, 2026-11-04T01:17:17Z.

## 2026-11-23, brz tap vraća prethodnu aplikaciju
- Odluka: brz tap okidača menija (< 250 ms, bez izbora kartice) prelazi na prethodnu aplikaciju kao Cmd+Tab; duži pritisak ostaje meni i X u centru. Zamenjuje uklanjanje brzog tapa od 2026-11-04 (tada prethodni prozor, 0,5 s).
- Razlog: korisnik: „ubaci u touchpadswitcher da kada se samo tapne da se ukljuci meni neka pozove prethodnu app, isto kao alt tab, tj ako je brzo ako je sporo onda isto x“.
- Izvor: Agent Desk čet d4e67fdf, podčet 8a99d82d, 2026-11-23.

## 2026-11-24, meni tek kad pritisak nije tap
- Odluka: meni se crta posle 250 ms držanja ili pomeranja od 1,2% širine trackpada (`kRingRevealTravel`), šta pre dođe; brz tap bez pomeranja ne prikazuje meni. Četiri prsta i Logi swipe prikazuju meni odmah. Dopunjuje odluku o brzom tapu od 2026-11-23.
- Razlog: korisnik: „namesti da ako ne pomeram u nekom smeru da se ne prikazuje meni jer ako je tap nema potrebe da se prikaze tek ako drzim duze od 0.25s onda neka se prikaze ili ako povucem ka nekoj strani“.
- Izvor: Agent Desk čet d4e67fdf, podčet 8a99d82d, 2026-11-24T12:28Z.

## 2026-11-26, meni odmah pri prevlačenju
- Odluka: dopuna odluke od 2026-11-24 (ona i dalje važi za 250 ms držanja). Prag pomeranja je 0,6% širine trackpada umesto 1,2% (mišem 6 tačaka umesto 12). Čekanje do 0,45 s pre prvog crtanja zbog zatvorenog Chrome taba (odluka od 2026-10-23) važi samo kad je uništen element u Chrome-u.
- Razlog: korisnik: „ako nije tap vec prevlacenje odmah prikazi“. Dnevnik: mirni pritisak se pomerio 0,5% za 250 ms, pa je 0,6% najmanji prag iznad šuma; 76 gestova 26. 11. čekalo je ~0,5 s na Chrome proveru izazvanu drugim aplikacijama.
- Izvor: Agent Desk čet 1b4121d9, podčet db7cd754, 2026-11-26T17:26Z.

