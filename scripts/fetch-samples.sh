#!/bin/bash
# Downloads the iPhone photos that some tests and the benchmark use into Samples/, which git ignores.
# Each is checked against its SHA-256. See docs/samples.md for where they come from.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Samples

fetch() { # name, SHA-256, URL
    if [ -f "Samples/$1" ] && echo "$2  Samples/$1" | shasum -a 256 -c --status; then
        echo "$1: already here"
        return
    fi
    curl --fail --location --silent --show-error --max-time 300 --output "Samples/$1.part" "$3"
    if ! echo "$2  Samples/$1.part" | shasum -a 256 -c --status; then
        rm -f "Samples/$1.part"
        echo "$1: not the file it should be, so it was thrown away" >&2
        exit 1
    fi
    mv "Samples/$1.part" "Samples/$1"
    echo "$1: downloaded"
}

fetch iphone12pro-proraw.dng e91e77a4533ed7cce551d83330676ea5c47dd5e55fb38adda7819366afdbdfc2 \
    https://raw.pixls.us/getfile.php/4264/nice/iphone12pro-proraw.dng
fetch iphonexs-bayer.dng 50bc64ee8cfbbfb6c0531e29ab428ff985506a16fe2d1d2e74656f21b54505f6 \
    https://raw.pixls.us/getfile.php/3372/nice/iphonexs-bayer.dng
fetch apple-hdr.heic c690fa4ecc6ae71ee9a926de869a95835a5d41e764ccbc200647e2fb9d0800cc \
    https://media.githubusercontent.com/media/johncf/apple-hdr-heic/master/tests/data/hdr-sample.heic
