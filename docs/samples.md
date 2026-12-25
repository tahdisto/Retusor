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

## For comparing films

Not used by the tests, so the script doesn't download them.

| File | What it was used for | Source | License |
| --- | --- | --- | --- |
| `shanghai_bund_2k.hdr` | A city at night with its real light, 15 stops over white: halation of it against halation of a clipped copy | [Poly Haven](https://polyhaven.com/a/shanghai_bund) | CC0 |
| `potsdamer_platz_2k.hdr` | An overcast day; it has no lights bright enough to say anything of halation | [Poly Haven](https://polyhaven.com/a/potsdamer_platz) | CC0 |
| First United Methodist Church, Willows (2025) | Portra 160 on 6 × 7: color, and grain in the sky (3.2 of 255 on the scan, 4.1 in Retușor) | [Frank Schulenburg, Wikimedia Commons](https://commons.wikimedia.org/wiki/File:First_United_Methodist_Church,_Willows_(2025)-P000327370004.jpg) | CC BY-SA 4.0 |
| Фаустово 2020-03, 50064315393 | Ektar 100 on 35 mm: color | [Wikimedia Commons](https://commons.wikimedia.org/wiki/Category:Photographs_taken_on_Kodak_Ektar_100_film) | CC BY 2.0 |

How strongly each film's layers hold each other back, which decides its saturation, isn't published. It is set against:

- **Color tables of film emulations** by Pat David, from [G'MIC](https://gmic.eu/color_presets/index.html), for Portra 160, 400
  and 800, Ektar 100, Superia 400, Superia Reala, Pro 160C and 400H, Velvia 50, Provia 100F and Kodachrome 64. They were made
  by hand to look like the film, not measured, and only their saturation on a 24-patch chart was used. The tables themselves
  are not in the repository.
- **A test of 14 real films** under one light by Pablo Maraver, reported by
  [PetaPixel](https://petapixel.com/2025/11/17/the-color-science-behind-the-most-popular-35mm-films-available-today): UltraMax
  400 came out the most saturated and Portra 400 among the least. Ektar 100 follows this test, since its table is paler than
  that of Portra 400.
- **Dehancer's articles** on [halation](https://blog.dehancer.com/articles/halation/) and
  [grain](https://blog.dehancer.com/articles/how-does-film-grain-work-in-dehancer-ofx-plugin/): what the two should look like,
  without numbers.

Saturation on the chart, as a share of the scene's own:

| Film | Table | Retușor before | Retușor now |
| --- | --- | --- | --- |
| Portra 160 | 0.98 | 1.15 | 1.08 |
| Portra 400 | 1.06 | 1.21 | 1.13 |
| Portra 800 | 1.21 | 1.21 | 1.21 |
| Ektar 100 | 0.92 | 1.23 | 1.23 |
| UltraMax 400 | none | 1.21 | 1.31 |
| Superia X-TRA 400 | 1.01 | 1.35 | 1.24 |
| Superia Reala | 0.96 | 1.26 | 1.17 |
| Pro 160C | 1.04 | 1.29 | 1.19 |
| Pro 400H | 1.03 | 1.23 | 1.14 |
| Velvia 50 | 1.06 | 1.00 | 1.03 |
| Provia 100F | 0.97 | 0.86 | 0.94 |
| Kodachrome 64 | 0.85 | 0.96 | 0.83 |

Negatives stay a little stronger than the tables because they are printed on paper, which has more contrast: the tables keep
shadows lighter. Hues also differ: skin and red are 5 to 12 degrees yellower on most films, skin on Superia Reala 25, and
Velvia's skin is yellower where the table's is redder. They follow from the datasheets, so they were left alone.
