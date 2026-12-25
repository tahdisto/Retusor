# Sample photos

`scripts/fetch-samples.sh` downloads three photos taken with iPhones into `Samples/`, which git ignores, and checks each
against its SHA-256. The tests in `SampleTests` and some lines of `retusor-bench` use them; without them they're skipped.

| File | What it is | Source | License |
| --- | --- | --- | --- |
| `iphone12pro-proraw.dng` | ProRAW, 12 MP, portrait | [raw.pixls.us](https://raw.pixls.us) | CC0 |
| `iphonexs-bayer.dng` | Plain RAW from a third-party camera app, 12 MP | [raw.pixls.us](https://raw.pixls.us) | CC0 |
| `apple-hdr.heic` | HEIC with an HDR gain map, 1.3 MP | [johncf/apple-hdr-heic](https://github.com/johncf/apple-hdr-heic) | MIT |

No open sample of a 48 MP photo from an iPhone 16 Pro or 17 was found, HEIC or ProRAW. Those formats are covered by files
the tests make themselves, which are the same size but not the same inside.

## For comparing films by eye

Not used by the tests, so the script doesn't download them.

| File | What it was used for | Source | License |
| --- | --- | --- | --- |
| `shanghai_bund_2k.hdr` | A city at night with its real light, 15 stops over white: halation of it against halation of a clipped copy | [Poly Haven](https://polyhaven.com/a/shanghai_bund) | CC0 |
| `potsdamer_platz_2k.hdr` | An overcast day; it has no lights bright enough to say anything of halation | [Poly Haven](https://polyhaven.com/a/potsdamer_platz) | CC0 |
| First United Methodist Church, Willows (2025) | Portra 160 on 6 × 7: color, and grain in the sky (3.2 of 255 on the scan, 4.1 in Retușor) | [Frank Schulenburg, Wikimedia Commons](https://commons.wikimedia.org/wiki/File:First_United_Methodist_Church,_Willows_(2025)-P000327370004.jpg) | CC BY-SA 4.0 |
| Фаустово 2020-03, 50064315393 | Ektar 100 on 35 mm: color | [Wikimedia Commons](https://commons.wikimedia.org/wiki/Category:Photographs_taken_on_Kodak_Ektar_100_film) | CC BY 2.0 |
