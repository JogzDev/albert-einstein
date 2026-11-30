# Nós · Rede de Memórias

Protótipo iOS do Challenge 4. A floresta reúne árvores e redes de até 60 fotos. Toque nos retratos e escolha **Ver rede** para abrir as polaroids. No AirPlay, a rede do iPhone serve de controle para a TV.

## Rodar no Xcode

1. Clone o repositório e faça checkout da `main`.
2. Para analisar fotos reais, descompacte o ZIP do AdaFace distribuído pela equipe. Coloque a pasta `AdaFace_IR18.mlpackage` em `AlbertEinstein/`, ao lado de `FaceAnalyzer.swift`. O `.gitignore` mantém o pacote local.
3. Abra `AlbertEinstein.xcodeproj` no Xcode com o SDK do iOS 27. Use o esquema **AlbertEinstein** e um iPhone, iPad ou simulador com iOS ou iPadOS 26 ou posterior. O AirPlay no app requer a versão 27 ou posterior.
4. Para usar um aparelho, selecione sua equipe em **Signing & Capabilities**. Se o Bundle Identifier estiver reservado, configure um identificador da sua equipe.

As árvores, redes, fotos e nomes são armazenados no aparelho. O app pede acesso às fotos e, se habilitada em Ajustes, à localização.

## Conferir o AdaFace

Antes da compilação, rode na raiz do clone para conferir o pacote e a revisão dos pesos.

```sh
./tools/validate-adaface.sh
```

Depois da compilação, abra **Product → Show Build Folder in Finder**. Localize `AlbertEinstein.app` em `Products`, na subpasta da configuração e do destino usados. No Finder, escolha **Mostrar Conteúdo do Pacote** e procure `AdaFace_IR18.mlmodelc`. Também dá para arrastar o `.app` do Finder para o Terminal como argumento do verificador.

```sh
./tools/validate-adaface.sh "/caminho/para/AlbertEinstein.app"
```

A build do TestFlight já inclui o modelo compilado. [Ficha do modelo Core ML](https://huggingface.co/mlboydaisuke/AdaFace-IR18-CoreML)

## Experimentar com dados fictícios

Para experimentar a interface com dados fictícios no simulador, adicione os argumentos `-demoAlbumNaming YES` e `-demoAlbumCrowd YES` em **Edit Scheme → Run → Arguments**. Deixe de fora `-demoAlbumCrowd YES` para ver a revisão de rostos com pendências. As imagens neste modo usam placeholders.

## Testar a lógica

```sh
cd RedeKit
swift test
```
