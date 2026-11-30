#!/bin/sh
set -eu

severity=error
failure_status=1
if [ "${1:-}" = "--warn" ]; then
    severity=warning
    failure_status=0
    shift
fi

fail() {
    printf '%s: AdaFace IR18: %s\n' "$severity" "$1" >&2
    exit "$failure_status"
}

verify_sha256() {
    file=$1
    shift
    [ -s "$file" ] || fail "arquivo ausente ou vazio em $file"
    checksum=$(/usr/bin/shasum -a 256 < "$file") || fail "não foi possível ler $file"
    actual=${checksum%% *}
    for expected in "$@"; do
        [ "$actual" != "$expected" ] || return 0
    done
    fail "SHA-256 inesperado em $file. Confira a revisão do pacote no README."
}

weights_sha256=d3c15561082e8142d23438256a2d0628de4922b57030e900c7ff27712b5e4ba3

case $# in
    0)
        root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
        package="$root/AlbertEinstein/AdaFace_IR18.mlpackage"
        [ -d "$package" ] || fail "coloque AdaFace_IR18.mlpackage na pasta AlbertEinstein para analisar fotos reais. Veja o README."
        verify_sha256 "$package/Manifest.json" 2a0e961a5caff025299fb74f6e765e82eedcdf710101d06b435db8a7047577c2
        # The upstream metadata correction changed the model specification and kept the weights.
        verify_sha256 "$package/Data/com.apple.CoreML/model.mlmodel" \
            83ffeea742060a050fd504ef28ef95d32b4232ae6e80a0c409eaa420544cc558 \
            bf8b73855e215e902707894324e6239a1c452f760477f498f4532dbd75d88da0
        verify_sha256 "$package/Data/com.apple.CoreML/weights/weight.bin" "$weights_sha256"
        ;;
    1)
        package="$1/AdaFace_IR18.mlmodelc"
        [ -s "$package/coremldata.bin" ] || fail "modelo compilado ausente em $1"
        verify_sha256 "$package/weights/weight.bin" "$weights_sha256"
        ;;
    *)
        fail "uso: tools/validate-adaface.sh [--warn] [caminho/AlbertEinstein.app]"
        ;;
esac

printf 'AdaFace IR18 verificado em %s\n' "$package"
