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
