# Rede de Memórias · Albert Einstein

Protótipo iOS do Challenge 4. A floresta reúne árvores e redes de fotos. Cada rede comporta até 60 fotos. Toque nos retratos e escolha **Ver rede** para abrir as polaroids. O foco individual mostra as fotos ao redor do retrato. No foco coletivo, a foto que reúne mais pessoas da seleção fica no centro. No AirPlay, a rede do iPhone serve de controle para a TV.

## Rodar no Xcode

1. Abra `AlbertEinstein.xcodeproj` com um Xcode que inclua o SDK do iOS 27.
2. Selecione o esquema **AlbertEinstein** e um aparelho ou simulador com iOS 26 ou posterior. O esquema **Fusão no iPhone** usa um armazenamento separado para desenvolvimento.
3. Para usar um aparelho, selecione sua equipe em **Signing & Capabilities**. Escolha um Bundle Identifier próprio se o atual estiver reservado.

Para experimentar a interface com dados fictícios no simulador, adicione os argumentos `-demoAlbumNaming YES` e `-demoAlbumCrowd YES` em **Edit Scheme → Run → Arguments**. Deixe de fora `-demoAlbumCrowd YES` para ver a revisão de rostos com pendências. As imagens neste modo usam placeholders.

## AdaFace para fotos reais

Obtenha a revisão autorizada do modelo e coloque a pasta completa `AdaFace_IR18.mlpackage` dentro de `AlbertEinstein`. O repositório ignora tanto o pacote quanto a versão compilada. A validação aceita o pacote da build 2 e a revisão com os metadados corrigidos, que mantém os mesmos pesos. [Ficha do modelo Core ML](https://huggingface.co/mlboydaisuke/AdaFace-IR18-CoreML/tree/03059828ec05353a302c34b98a33b3abdba9703c)

```sh
./tools/validate-adaface.sh
```

O script confere o SHA-256 do manifesto, da especificação e dos pesos. Os esquemas compartilhados executam a checagem antes da build e registram um aviso no log se o pacote faltar ou divergir. A interface com dados fictícios pode ser testada mesmo assim.

## Archive para iPhone e iPad

Depois de configurar a assinatura, use os mesmos ajustes de dispositivo da build 2. A validação precisa passar para empacotar o reconhecimento facial.

```sh
./tools/validate-adaface.sh &&
xcodebuild -project AlbertEinstein.xcodeproj -scheme AlbertEinstein \
  -destination 'generic/platform=iOS' -archivePath .build/AlbertEinstein.xcarchive \
  TARGETED_DEVICE_FAMILY=1,2 CURRENT_PROJECT_VERSION=2 \
  'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad=UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight' \
  archive &&
./tools/validate-adaface.sh .build/AlbertEinstein.xcarchive/Products/Applications/AlbertEinstein.app
```

## Testar a lógica

```sh
cd RedeKit
swift test
```
