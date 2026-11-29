# Rede de Memórias · Albert Einstein

Protótipo iOS do Challenge 4. A floresta reúne árvores e redes de fotos. Cada rede comporta até 60 fotos. Toque nos retratos e escolha **Ver rede** para abrir as polaroids. O foco individual mostra as fotos ao redor do retrato. No foco coletivo, a foto que reúne mais pessoas da seleção fica no centro. No AirPlay, a rede do iPhone serve de controle para a TV.

## Rodar no Xcode

1. Baixe o branch **`codex/rede-elo`**.
2. Para a análise de fotos reais, coloque o modelo em `AlbertEinstein/AdaFace_IR18.mlpackage` (ele não vai pelo Git; veja abaixo).
3. Abra `AlbertEinstein.xcodeproj` com um Xcode que inclua o SDK do iOS 27.
4. Selecione o esquema **Fusão no iPhone** e um aparelho ou simulador com iOS 26 ou posterior. Numa instalação nova, o esquema `AlbertEinstein` abre a versão anterior do app.
5. Para usar um aparelho, selecione sua equipe em **Signing & Capabilities**. Escolha um Bundle Identifier próprio se o atual estiver reservado.

O que esperar:

- A floresta começa vazia: árvores, redes, fotos e nomes ficam em cada aparelho e não vão pelo Git.
- O app pede acesso às fotos e ao microfone (o sopro move a rede) e, se a opção for ligada em Ajustes, à localização.
- A rede e a floresta do Elo só existem na configuração **Debug**. Pelo botão Run o app compila sem otimização e roda mais lento.

Para experimentar a interface com dados fictícios no simulador, adicione os argumentos `-demoAlbumNaming YES` e `-demoAlbumCrowd YES` em **Edit Scheme → Run → Arguments**. Deixe de fora `-demoAlbumCrowd YES` para ver a revisão de rostos com pendências. As imagens neste modo usam placeholders.

A análise de fotos reais usa o pacote opcional `AlbertEinstein/AdaFace_IR18.mlpackage`. Consulte os termos dos pesos antes de obtê-lo para uso local. [Ficha do modelo Core ML](https://huggingface.co/mlboydaisuke/AdaFace-IR18-CoreML)

## Testar a lógica

```sh
cd RedeKit
swift test
```
